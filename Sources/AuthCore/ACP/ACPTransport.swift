import Darwin
import Foundation

/// One agent child process speaking NDJSON (one JSON-RPC object per `\n`-terminated line) over stdio.
/// `stderr` is kept strictly separate in a bounded ring buffer and is never parsed as JSON-RPC.
final class ACPTransport: @unchecked Sendable {
    let executable: String
    let arguments: [String]
    let environment: [String: String]
    let currentDirectory: URL?

    /// Called on a background queue for every complete, non-blank stdout line.
    var onLine: ((Data) -> Void)?
    /// Called once when the process exits.
    var onExit: ((Int32) -> Void)?
    /// Called when malformed/non-NDJSON stdout exceeds `maxLineBufferBytes`.
    var onBufferOverflow: ((Int) -> Void)?

    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let writeQueue = DispatchQueue(label: "auth.acp.stdin")
    private let lock = NSLock()
    private var lineBuffer = Data()
    private var stderrPartial = Data()
    private var stderrRing: [String] = []
    private var stdinClosed = false
    static let stderrCapacity = 200
    static let maxLineBufferBytes = 16 * 1024 * 1024

    init(executable: String, arguments: [String], environment: [String: String], currentDirectory: URL? = nil) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.currentDirectory = currentDirectory
    }

    var pid: Int32 { process.processIdentifier }
    var isRunning: Bool { process.isRunning }

    var stderrTail: [String] {
        lock.lock(); defer { lock.unlock() }
        return stderrRing
    }

    func start() throws {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                self?.flushStdoutRemainder()
                return
            }
            self?.consumeStdout(data)
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self?.consumeStderr(data)
        }
        process.terminationHandler = { [weak self] p in
            let status = p.terminationStatus
            // Release readability handlers after a brief drain window so background child
            // descendants keeping stdout/stderr open cannot hang pipe teardown.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self else { return }
                self.stdoutPipe.fileHandleForReading.readabilityHandler = nil
                self.stderrPipe.fileHandleForReading.readabilityHandler = nil
                self.flushStdoutRemainder()
            }
            self?.onExit?(status)
        }
        try process.run()
    }

    // MARK: Framing

    private func consumeStdout(_ data: Data) {
        var lines: [Data] = []
        var overflowBytes = 0
        lock.lock()
        lineBuffer.append(data)
        var cursor = lineBuffer.startIndex
        while let nl = lineBuffer[cursor...].firstIndex(of: 0x0A) {
            if let trimmed = Self.trim(lineBuffer[cursor..<nl]) { lines.append(trimmed) }
            cursor = lineBuffer.index(after: nl)
        }
        if cursor > lineBuffer.startIndex {
            if cursor == lineBuffer.endIndex {
                lineBuffer.removeAll(keepingCapacity: lineBuffer.count <= 262_144)
            } else {
                lineBuffer.removeSubrange(lineBuffer.startIndex..<cursor)
            }
        }
        if lineBuffer.count > Self.maxLineBufferBytes {
            overflowBytes = lineBuffer.count
            lineBuffer.removeAll(keepingCapacity: false)
            stderrRing.append("[Auth] stdout line exceeded 16 MB safety limit (\(overflowBytes) bytes dropped)")
            if stderrRing.count > Self.stderrCapacity { stderrRing.removeFirst(stderrRing.count - Self.stderrCapacity) }
        }
        lock.unlock()
        for l in lines { onLine?(l) }
        if overflowBytes > 0 { onBufferOverflow?(overflowBytes) }
    }

    private func flushStdoutRemainder() {
        lock.lock()
        let rest = lineBuffer
        lineBuffer = Data()
        lock.unlock()
        if let trimmed = Self.trim(rest) { onLine?(trimmed) }
    }

    /// Strips whitespace / CR; returns nil for blank lines.
    static func trim(_ line: Data) -> Data? {
        var bytes = line[...]
        while let f = bytes.first, f == 0x20 || f == 0x09 || f == 0x0D { bytes = bytes.dropFirst() }
        while let l = bytes.last, l == 0x20 || l == 0x09 || l == 0x0D { bytes = bytes.dropLast() }
        return bytes.isEmpty ? nil : Data(bytes)
    }

    private func consumeStderr(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        stderrPartial.append(data)
        var cursor = stderrPartial.startIndex
        while let nl = stderrPartial[cursor...].firstIndex(of: 0x0A) {
            let line = String(decoding: stderrPartial[cursor..<nl], as: UTF8.self)
            stderrRing.append(line)
            if stderrRing.count > Self.stderrCapacity { stderrRing.removeFirst(stderrRing.count - Self.stderrCapacity) }
            cursor = stderrPartial.index(after: nl)
        }
        if cursor > stderrPartial.startIndex {
            if cursor == stderrPartial.endIndex {
                stderrPartial.removeAll(keepingCapacity: stderrPartial.count <= 65_536)
            } else {
                stderrPartial.removeSubrange(stderrPartial.startIndex..<cursor)
            }
        }
        if stderrPartial.count > 64 * 1024 { stderrPartial.removeAll(keepingCapacity: false) }
    }

    // MARK: Writing

    /// Serialized stdin writes. Failures (closed pipe) are reported via `completion`.
    func send(_ data: Data, completion: ((Error?) -> Void)? = nil) {
        writeQueue.async { [self] in
            if stdinClosed {
                completion?(ACPError.processExited(status: nil, stderr: []))
                return
            }
            do {
                try stdinPipe.fileHandleForWriting.write(contentsOf: data)
                completion?(nil)
            } catch {
                completion?(error)
            }
        }
    }

    // MARK: Shutdown

    /// SIGTERM the agent and all of its descendants; SIGKILL whatever survives `grace` seconds.
    func terminate(grace: TimeInterval = 1.5, waitUntilExit: Bool = false) {
        let root = pid
        guard root > 0 else { return }
        let tree = [root] + ProcessTree.descendants(of: root)
        writeQueue.sync {
            stdinClosed = true
            try? stdinPipe.fileHandleForWriting.close()
        }
        for p in tree { kill(p, SIGTERM) }

        let killSurvivors: @Sendable () -> Void = {
            for p in tree where ProcessTree.isAlive(p) { kill(p, SIGKILL) }
        }
        if waitUntilExit {
            let deadline = Date().addingTimeInterval(grace)
            while Date() < deadline, tree.contains(where: ProcessTree.isAlive) { usleep(25_000) }
            killSurvivors()
            // SIGKILL delivery is asynchronous: wait (bounded) until the whole tree is gone.
            let reapDeadline = Date().addingTimeInterval(1.0)
            while Date() < reapDeadline, process.isRunning || tree.contains(where: ProcessTree.isAlive) {
                usleep(10_000)
            }
        } else {
            DispatchQueue.global().asyncAfter(deadline: .now() + grace, execute: killSurvivors)
        }
    }
}

enum ProcessTree {
    /// All descendant PIDs (children, grandchildren, …) of `pid`.
    static func descendants(of pid: pid_t) -> [pid_t] {
        var result: [pid_t] = []
        var frontier = [pid]
        var seen: Set<pid_t> = [pid]
        while let next = frontier.popLast() {
            for c in children(of: next) where !seen.contains(c) {
                seen.insert(c)
                result.append(c)
                frontier.append(c)
            }
        }
        return result
    }

    static func children(of pid: pid_t) -> [pid_t] {
        var capacity = 64
        while capacity <= 65_536 {
            var buffer = [pid_t](repeating: 0, count: capacity)
            let n = buffer.withUnsafeMutableBytes { raw in
                proc_listchildpids(pid, raw.baseAddress, Int32(raw.count))
            }
            if n < 0 { return [] }
            let found = buffer.filter { $0 > 0 }
            if found.count < capacity - 1 { return found }
            capacity *= 4
        }
        return []
    }

    static func isAlive(_ pid: pid_t) -> Bool {
        if kill(pid, 0) != 0 { return false }
        // A zombie still answers kill(0); treat it as dead.
        var info = proc_bsdinfo()
        let size = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        if size == Int32(MemoryLayout<proc_bsdinfo>.size) && info.pbi_status == SZOMB { return false }
        return true
    }
}
