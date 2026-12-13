import Foundation

enum ACPError: Error, LocalizedError, Equatable {
    case rpc(code: Int, message: String, data: JSONValue?)
    case processExited(status: Int32?, stderr: [String])
    case timeout(String)
    case launchFailed(String)
    case binaryMissing(AgentProvider)
    case invalidResponse(String)

    var errorDescription: String? {
        switch self {
        case .rpc(_, let message, _): return message
        case .processExited(let status, let stderr):
            let tail = stderr.suffix(3).joined(separator: "\n")
            let code = status.map { " (exit \($0))" } ?? ""
            return "The agent process exited\(code).\(tail.isEmpty ? "" : "\n\(tail)")"
        case .timeout(let what): return "Timed out waiting for \(what)."
        case .launchFailed(let why): return "Could not start the agent: \(why)"
        case .binaryMissing(let p):
            return "\(p.displayName) agent binary not found. Set its path in Settings."
        case .invalidResponse(let why): return "Unexpected agent response: \(why)"
        }
    }

    /// Heuristic: does this error mean the user must sign in?
    var isAuthError: Bool {
        guard case .rpc(let code, let message, let data) = self else { return false }
        if code == -32000 { return true } // ACP auth_required
        if let kind = data?["errorKind"]?.string?.lowercased(), kind.contains("auth") { return true }
        let m = message.lowercased()
        return m.contains("authenticat") || m.contains("not logged in") || m.contains("log in")
            || m.contains("login") || m.contains("sign in") || m.contains("oauth")
    }
}

/// JSON-RPC 2.0 peer over an `ACPTransport`: request/response correlation, notification and
/// incoming-request dispatch. All callbacks and continuation resumptions are delivered on
/// `callbackQueue` (serial, FIFO) so stream chunks are never reordered relative to responses.
final class ACPClient: @unchecked Sendable {
    let provider: AgentProvider
    let transport: ACPTransport
    let callbackQueue: DispatchQueue

    var onNotification: ((String, JSONValue) -> Void)?
    var onIncomingRequest: ((JSONValue, String, JSONValue) -> Void)?
    var onExit: ((Int32) -> Void)?
    var onUndecodableLine: ((String) -> Void)?

    private let lock = NSLock()
    private var nextId = 0
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var timeoutWorks: [Int: DispatchWorkItem] = [:]
    private var exited = false
    private let deltaLock = NSLock()
    private var deltaBatch: (method: String, fields: [String: JSONValue], text: String)?
    private var deltaTimer: UUID?

    init(provider: AgentProvider, transport: ACPTransport, callbackQueue: DispatchQueue = .main) {
        self.provider = provider
        self.transport = transport
        self.callbackQueue = callbackQueue
    }

    var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return !exited && transport.isRunning
    }

    func start() throws {
        transport.onLine = { [weak self] line in self?.handleLine(line) }
        transport.onExit = { [weak self] status in self?.handleExit(status) }
        do {
            try transport.start()
        } catch {
            throw ACPError.launchFailed(error.localizedDescription)
        }
    }

    // MARK: Outgoing

    func request(_ method: String, _ params: JSONValue, timeout: TimeInterval? = nil) async throws -> JSONValue {
        let id = allocateId()
        let message: JSONValue = ["id": .int(id), "method": .string(method), "params": params]
        let line: Data
        do { line = try encodedLine(message) } catch { throw ACPError.invalidResponse("encode \(method): \(error)") }

        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<JSONValue, Error>) in
            lock.lock()
            if exited {
                lock.unlock()
                cont.resume(throwing: ACPError.processExited(status: nil, stderr: transport.stderrTail))
                return
            }
            pending[id] = cont
            if let timeout {
                let work = DispatchWorkItem { [weak self] in
                    self?.fail(id, with: ACPError.timeout(method))
                }
                timeoutWorks[id] = work
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: work)
            }
            lock.unlock()

            transport.send(line) { [weak self] error in
                guard let self, error != nil else { return }
                self.fail(id, with: ACPError.processExited(status: nil, stderr: self.transport.stderrTail))
            }
        }
    }

    private func allocateId() -> Int {
        lock.lock(); defer { lock.unlock() }
        nextId += 1
        return nextId
    }

    func notify(_ method: String, _ params: JSONValue) {
        let message: JSONValue = ["method": .string(method), "params": params]
        if let line = try? encodedLine(message) { transport.send(line) }
    }

    /// Reply to an agent → client request, echoing its exact `id` (Int or String).
    func respond(id: JSONValue, result: JSONValue) {
        let message: JSONValue = ["id": id, "result": result]
        if let line = try? encodedLine(message) { transport.send(line) }
    }

    func respondError(id: JSONValue, code: Int, message: String) {
        let msg: JSONValue = ["id": id, "error": ["code": .int(code), "message": .string(message)]]
        if let line = try? encodedLine(msg) { transport.send(line) }
    }

    func terminate(waitUntilExit: Bool = false) {
        transport.terminate(grace: 1.5, waitUntilExit: waitUntilExit)
    }

    private func encodedLine(_ message: JSONValue) throws -> Data {
        guard provider != .codex, var fields = message.object else { return try message.encodedLine() }
        fields["jsonrpc"] = "2.0"
        return try JSONValue.object(fields).encodedLine()
    }

    // MARK: Incoming

    private func handleLine(_ data: Data) {
        guard let msg = JSONValue.parse(data), msg.object != nil else {
            let text = String(decoding: data.prefix(300), as: UTF8.self)
            callbackQueue.async { [weak self] in self?.onUndecodableLine?(text) }
            return
        }
        let params = msg["params"] ?? .null
        if provider == .codex, msg["id"] == nil, let method = msg["method"]?.string,
           (method == "item/agentMessage/delta" || method == "item/reasoning/summaryTextDelta"),
           var fields = params.object, let delta = fields.removeValue(forKey: "delta")?.string {
            queueCodexDelta(method, fields: fields, text: delta)
            return
        }
        if provider == .codex { flushCodexDelta() }
        if let method = msg["method"]?.string {
            if let id = msg["id"], id != .null {
                callbackQueue.async { [weak self] in self?.onIncomingRequest?(id, method, params) }
            } else {
                callbackQueue.async { [weak self] in self?.onNotification?(method, params) }
            }
            return
        }
        guard let id = msg["id"]?.int else { return }
        if let err = msg["error"], err != .null {
            let e = ACPError.rpc(code: err["code"]?.int ?? -1,
                                 message: err["message"]?.string ?? "Unknown agent error",
                                 data: err["data"])
            fail(id, with: e)
        } else {
            complete(id, with: msg["result"] ?? .null)
        }
    }

    private func queueCodexDelta(_ method: String, fields: [String: JSONValue], text: String) {
        deltaLock.lock()
        defer { deltaLock.unlock() }
        if let current = deltaBatch, current.method == method, current.fields == fields,
           current.text.utf8.count + text.utf8.count <= 32_768 {
            deltaBatch?.text.append(text)
        } else {
            deliverCodexDeltaLocked()
            deltaBatch = (method, fields, text)
        }
        guard deltaTimer == nil else { return }
        let timer = UUID()
        deltaTimer = timer
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.008) { [weak self] in
            self?.flushCodexDelta(timer: timer)
        }
    }

    private func flushCodexDelta(timer: UUID? = nil) {
        deltaLock.lock()
        defer { deltaLock.unlock() }
        if let timer, timer != deltaTimer { return }
        deltaTimer = nil
        deliverCodexDeltaLocked()
    }

    private func deliverCodexDeltaLocked() {
        guard var batch = deltaBatch else { return }
        deltaBatch = nil
        batch.fields["delta"] = .string(batch.text)
        let method = batch.method
        let params = JSONValue.object(batch.fields)
        callbackQueue.async { [weak self] in self?.onNotification?(method, params) }
    }

    private func take(_ id: Int) -> CheckedContinuation<JSONValue, Error>? {
        lock.lock(); defer { lock.unlock() }
        timeoutWorks.removeValue(forKey: id)?.cancel()
        return pending.removeValue(forKey: id)
    }

    private func complete(_ id: Int, with value: JSONValue) {
        guard let cont = take(id) else { return }
        callbackQueue.async { cont.resume(returning: value) }
    }

    private func fail(_ id: Int, with error: Error) {
        guard let cont = take(id) else { return }
        callbackQueue.async { cont.resume(throwing: error) }
    }

    private func handleExit(_ status: Int32) {
        if provider == .codex { flushCodexDelta() }
        lock.lock()
        exited = true
        let all = pending
        let works = timeoutWorks.values
        pending.removeAll()
        timeoutWorks.removeAll()
        lock.unlock()
        for w in works { w.cancel() }
        let tail = transport.stderrTail
        callbackQueue.async { [weak self] in
            for (_, cont) in all { cont.resume(throwing: ACPError.processExited(status: status, stderr: tail)) }
            self?.onExit?(status)
        }
    }
}
