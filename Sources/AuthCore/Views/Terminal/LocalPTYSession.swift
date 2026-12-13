import Darwin
import Foundation

// MARK: - PTY process

/// A login shell (or any program) running on a pseudo-terminal created with `forkpty`.
///
/// Output is delivered on a private serial queue through `onOutput`; `onExit` fires once, after the
/// child has been reaped. All public methods are thread-safe.
final class LocalPTYSession: @unchecked Sendable {
    enum SpawnError: Error, CustomStringConvertible {
        case forkFailed(Int32)
        var description: String {
            switch self {
            case .forkFailed(let e): return "forkpty failed: \(String(cString: strerror(e)))"
            }
        }
    }

    let pid: pid_t
    private let masterFD: Int32
    private let readQueue = DispatchQueue(label: "auth.terminal.pty.read", qos: .userInitiated)
    private let writeQueue = DispatchQueue(label: "auth.terminal.pty.write", qos: .userInitiated)
    private let lock = NSLock()
    private var readSource: DispatchSourceRead?
    private var closed = false
    private var reaped = false
    private var exitStatus: Int32?
    private var readBuffer = [UInt8](repeating: 0, count: 65_536)

    /// Called on the PTY read queue with raw output bytes.
    var onOutput: (@Sendable (Data) -> Void)?
    /// Called once with the shell's wait status (on an arbitrary queue).
    var onExit: (@Sendable (Int32) -> Void)?

    init(executable: String, arguments: [String], environment: [String: String],
         workingDirectory: String, cols: Int, rows: Int) throws {
        // Everything the child needs is allocated before fork: after fork only async-signal-safe calls.
        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        let cExe = strdup(executable)
        let cDir = strdup(workingDirectory)
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
            free(cExe); free(cDir)
        }
        var ws = winsize(ws_row: UInt16(clamping: max(rows, 2)), ws_col: UInt16(clamping: max(cols, 10)),
                         ws_xpixel: 0, ws_ypixel: 0)
        var master: Int32 = -1
        let child = argv.withUnsafeBufferPointer { argvBuf in
            envp.withUnsafeBufferPointer { envBuf in
                Self.spawn(master: &master, ws: &ws, exe: cExe, dir: cDir,
                           argv: argvBuf.baseAddress!, envp: envBuf.baseAddress!)
            }
        }
        if child < 0 { throw SpawnError.forkFailed(errno) }
        pid = child
        masterFD = master
        let flags = fcntl(master, F_GETFL)
        _ = fcntl(master, F_SETFL, flags | O_NONBLOCK)
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
    }

    private static func spawn(master: inout Int32, ws: inout winsize, exe: UnsafeMutablePointer<CChar>?,
                              dir: UnsafeMutablePointer<CChar>?,
                              argv: UnsafePointer<UnsafeMutablePointer<CChar>?>,
                              envp: UnsafePointer<UnsafeMutablePointer<CChar>?>) -> pid_t {
        let pid = forkpty(&master, nil, nil, &ws)
        if pid == 0 {
            // Child: fresh session (forkpty called setsid + made the pty our controlling tty).
            var empty = sigset_t()
            empty = 0
            sigprocmask(SIG_SETMASK, &empty, nil)
            signal(SIGPIPE, SIG_DFL)
            signal(SIGINT, SIG_DFL)
            signal(SIGQUIT, SIG_DFL)
            signal(SIGCHLD, SIG_DFL)
            if let dir { _ = chdir(dir) }
            execve(exe, argv, envp)
            _exit(127)
        }
        return pid
    }

    /// Begin delivering output. Call once, after setting `onOutput` / `onExit`.
    func start() {
        let source = DispatchSource.makeReadSource(fileDescriptor: masterFD, queue: readQueue)
        source.setEventHandler { [weak self] in self?.drain() }
        let fd = masterFD
        source.setCancelHandler { close(fd) }
        lock.lock(); readSource = source; lock.unlock()
        source.resume()
    }

    private func drain() {
        var collected = Data()
        while true {
            let n = readBuffer.withUnsafeMutableBytes { read(masterFD, $0.baseAddress, $0.count) }
            if n > 0 {
                collected.append(readBuffer, count: n)
                if collected.count > 1_048_576 { break }
                continue
            }
            if n < 0 && (errno == EAGAIN || errno == EINTR) { break }
            // EOF / EIO: the slave side is gone — the shell exited.
            if !collected.isEmpty { onOutput?(collected) }
            collected.removeAll()
            handleEOF()
            return
        }
        if !collected.isEmpty { onOutput?(collected) }
    }

    private func handleEOF() {
        lock.lock()
        let source = readSource
        readSource = nil
        lock.unlock()
        source?.cancel()
        DispatchQueue.global(qos: .utility).async { [self] in
            reap(blocking: true)
        }
    }

    /// Reap the child; returns true once it has been reaped (by this call or an earlier one).
    @discardableResult
    private func reap(blocking: Bool) -> Bool {
        lock.lock()
        if reaped { lock.unlock(); return true }
        lock.unlock()
        var status: Int32 = 0
        var r: pid_t
        repeat { r = waitpid(pid, &status, blocking ? 0 : WNOHANG) } while r < 0 && errno == EINTR
        guard r == pid || (r < 0 && errno == ECHILD) else { return false }
        lock.lock()
        let first = !reaped
        reaped = true
        exitStatus = status
        lock.unlock()
        if first { onExit?(status) }
        return true
    }

    var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return !reaped && !closed
    }

    /// Send bytes to the shell (keystrokes, paste).
    func write(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        writeQueue.async { [self] in
            lock.lock()
            let isClosed = closed || readSource == nil
            lock.unlock()
            if isClosed { return }
            var offset = 0
            var spins = 0
            while offset < bytes.count {
                let n = bytes.withUnsafeBytes { raw in
                    Darwin.write(masterFD, raw.baseAddress! + offset, raw.count - offset)
                }
                if n > 0 { offset += n; spins = 0; continue }
                if n < 0 && (errno == EAGAIN || errno == EINTR) {
                    spins += 1
                    if spins > 2000 { return } // ~2s of a wedged reader: drop the rest
                    usleep(1000)
                    continue
                }
                return
            }
        }
    }

    func write(_ string: String) { write(Array(string.utf8)) }

    /// Tell the kernel (and so the foreground job, via SIGWINCH) the new size.
    func resize(cols: Int, rows: Int) {
        lock.lock(); defer { lock.unlock() }
        guard !closed, readSource != nil else { return }
        var ws = winsize(ws_row: UInt16(clamping: max(rows, 2)), ws_col: UInt16(clamping: max(cols, 10)),
                         ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(masterFD, TIOCSWINSZ, &ws)
    }

    /// Hang up the shell and everything it started: SIGHUP → SIGTERM → SIGKILL on the process group and
    /// every descendant, then reap. With `wait`, returns only after the tree is gone (≤ ~1.5 s).
    func terminate(wait: Bool) {
        lock.lock()
        if closed { lock.unlock(); return }
        closed = true
        let source = readSource
        readSource = nil
        lock.unlock()

        let root = pid
        let work: @Sendable () -> Void = { [self] in
            var tree = [root] + ProcessTree.descendants(of: root)
            func signalAll(_ sig: Int32) {
                kill(-root, sig) // the shell's process group (it is a session leader)
                for p in tree where ProcessTree.isAlive(p) { kill(p, sig) }
            }
            func waitGone(_ seconds: Double) -> Bool {
                let deadline = Date().addingTimeInterval(seconds)
                repeat {
                    reap(blocking: false)
                    tree = tree.filter { ProcessTree.isAlive($0) }
                    if tree.isEmpty { return true }
                    usleep(20_000)
                    tree += ProcessTree.descendants(of: root).filter { !tree.contains($0) }
                } while Date() < deadline
                return false
            }
            signalAll(SIGHUP)
            signalAll(SIGCONT)
            if !waitGone(0.5) {
                signalAll(SIGTERM)
                if !waitGone(0.5) {
                    signalAll(SIGKILL)
                    _ = waitGone(0.5)
                }
            }
            reap(blocking: false)
            source?.cancel() // closes the master fd
        }
        if wait { work() } else { DispatchQueue.global(qos: .utility).async(execute: work) }
    }

    deinit {
        lock.lock()
        let source = readSource
        let wasClosed = closed
        lock.unlock()
        if !wasClosed {
            kill(-pid, SIGHUP)
            kill(pid, SIGHUP)
        }
        source?.cancel()
    }
}

// MARK: - Terminal screen model (VT100 / xterm subset)

enum TermColor: Hashable, Sendable {
    case `default`
    case indexed(UInt8)
    case rgb(UInt8, UInt8, UInt8)
}

struct TermStyle: Hashable, Sendable {
    var fg: TermColor = .default
    var bg: TermColor = .default
    var bold = false
    var dim = false
    var italic = false
    var underline = false
    var inverse = false
    var strikethrough = false

    static let plain = TermStyle()
}

struct TermCell: Equatable, Sendable {
    /// One grapheme (base scalar plus any combining marks). Empty for the right half of a wide glyph.
    var text: String
    var style: TermStyle

    static let blank = TermCell(text: " ", style: .plain)
    var isBlank: Bool { (text == " " || text.isEmpty) && style.bg == .default && !style.inverse && !style.underline }
}

/// A screen + scrollback model fed with raw PTY bytes. Not thread-safe: callers serialise access.
///
/// Handles what zsh, git, ls, less, top and most CLIs emit: UTF-8 (incl. wide glyphs and combining
/// marks), C0 controls, deferred autowrap, CSI cursor/erase/insert/delete/scroll-region sequences,
/// SGR (16 / 256 / truecolor, bold, dim, italic, underline, inverse), DEC private modes (cursor
/// visibility, application cursor keys, bracketed paste, alternate screen), DSR/DA replies, and
/// OSC (window title; everything else ignored).
final class TerminalScreen {
    static let defaultScrollback = 5000

    private(set) var cols: Int
    private(set) var rows: Int
    let scrollbackLimit: Int

    /// Scrollback followed by the `rows` screen lines (screen line r is `lines[lines.count - rows + r]`).
    private(set) var lines: [[TermCell]]
    /// Cursor position on the screen (0-based).
    private(set) var cursorRow = 0
    private(set) var cursorCol = 0
    private(set) var cursorVisible = true
    private(set) var applicationCursorKeys = false
    private(set) var bracketedPaste = false
    private(set) var usingAlternateScreen = false
    private(set) var title: String?
    /// Bumped whenever previously frozen (scrollback) lines change or are removed: renderers rebuild.
    private(set) var generation = 0

    private var style = TermStyle()
    private var wrapPending = false
    private var scrollTop = 0
    private var scrollBottom: Int
    private var saved: (row: Int, col: Int, style: TermStyle)?
    private var mainScreen: (lines: [[TermCell]], row: Int, col: Int, style: TermStyle)?
    private var reply: [UInt8] = []

    // Parser state
    private enum State { case ground, escape, escapeIntermediate, csi, osc, oscEscape, charset }
    private var state = State.ground
    private var params: [Int] = []
    private var currentParam: Int?
    private var subParamColon = false
    private var privateMarker: UInt8 = 0
    private var intermediates: [UInt8] = []
    private var oscBuffer: [UInt8] = []
    private var utf8Pending: [UInt8] = []
    private var utf8Needed = 0

    init(cols: Int = 80, rows: Int = 24, scrollback: Int = TerminalScreen.defaultScrollback) {
        self.cols = max(cols, 2)
        self.rows = max(rows, 1)
        self.scrollbackLimit = max(scrollback, 0)
        self.scrollBottom = max(rows, 1) - 1
        self.lines = Array(repeating: [], count: max(rows, 1))
    }

    /// Lines that have scrolled off the top of the screen (immutable unless `generation` changes).
    var frozenLineCount: Int { lines.count - rows }

    /// Bytes the terminal must send back to the program (cursor position reports, device attributes).
    func takeReply() -> [UInt8] {
        defer { reply.removeAll() }
        return reply
    }

    /// Screen line `r` (0-based from the top of the visible screen).
    func screenLine(_ r: Int) -> [TermCell] { lines[lines.count - rows + r] }

    /// Visible screen contents as plain text (trailing blanks trimmed) — used by tests.
    var screenText: String {
        (0..<rows).map { Self.plainText(screenLine($0)) }.joined(separator: "\n")
    }

    /// Scrollback + screen as plain text, trailing empty lines dropped.
    var allText: String {
        var out = lines.map { Self.plainText($0) }
        while let last = out.last, last.isEmpty { out.removeLast() }
        return out.joined(separator: "\n")
    }

    static func plainText(_ line: [TermCell]) -> String {
        var end = line.count
        while end > 0, line[end - 1].text == " " || line[end - 1].text.isEmpty { end -= 1 }
        return line[0..<end].map(\.text).joined()
    }

    // MARK: Public operations

    func resize(cols newCols: Int, rows newRows: Int) {
        let c = max(newCols, 2), r = max(newRows, 1)
        guard c != cols || r != rows else { return }
        if r > rows {
            // Grow: pull lines back from scrollback when available (like Terminal.app), else add blanks.
            let extra = r - rows
            let fromScrollback = min(extra, frozenLineCount)
            if fromScrollback < extra {
                lines.append(contentsOf: Array(repeating: [], count: extra - fromScrollback))
            }
            cursorRow += fromScrollback
            if fromScrollback > 0 { generation &+= 1 }
        } else if r < rows {
            // Shrink: drop blank lines below the cursor first, then push the top into scrollback.
            var toRemove = rows - r
            while toRemove > 0, lines.count > 0, cursorRow < rows - 1,
                  Self.plainText(lines[lines.count - 1]).isEmpty {
                lines.removeLast()
                rows -= 1
                toRemove -= 1
            }
            if toRemove > 0 { cursorRow = max(0, cursorRow - toRemove) }
        }
        rows = r
        cols = c
        while lines.count < rows { lines.append([]) }
        cursorRow = min(max(cursorRow, 0), rows - 1)
        cursorCol = min(cursorCol, cols - 1)
        scrollTop = 0
        scrollBottom = rows - 1
        wrapPending = false
        trimScrollback()
    }

    /// Erase scrollback and screen; cursor home.
    func clearAll() {
        lines = Array(repeating: [], count: rows)
        cursorRow = 0
        cursorCol = 0
        wrapPending = false
        generation &+= 1
    }

    /// Full reset (RIS).
    func reset() {
        style = TermStyle()
        cursorVisible = true
        applicationCursorKeys = false
        bracketedPaste = false
        usingAlternateScreen = false
        mainScreen = nil
        saved = nil
        scrollTop = 0
        scrollBottom = rows - 1
        clearAll()
    }

    func feed(_ data: Data) { data.withUnsafeBytes { feed(bytes: $0.bindMemory(to: UInt8.self)) } }
    func feed(_ string: String) { feed(Data(string.utf8)) }

    func feed(bytes: UnsafeBufferPointer<UInt8>) {
        for b in bytes { step(b) }
    }

    // MARK: Byte state machine

    private func step(_ b: UInt8) {
        // Finish a multi-byte UTF-8 sequence first.
        if utf8Needed > 0 {
            if b & 0xC0 == 0x80 {
                utf8Pending.append(b)
                utf8Needed -= 1
                if utf8Needed == 0 {
                    let s = String(decoding: utf8Pending, as: UTF8.self)
                    utf8Pending.removeAll()
                    for scalar in s.unicodeScalars { put(scalar) }
                }
                return
            }
            // Malformed: emit a replacement and reprocess this byte.
            utf8Pending.removeAll()
            utf8Needed = 0
            put("\u{FFFD}")
        }

        switch state {
        case .ground:
            ground(b)
        case .escape:
            escape(b)
        case .escapeIntermediate:
            if b >= 0x30 && b <= 0x7E { state = .ground } // e.g. ESC # 8, ESC % G
        case .charset:
            state = .ground // ESC ( B, ESC ) 0 … — one designator byte, ignored
        case .csi:
            csi(b)
        case .osc:
            if b == 0x07 { finishOSC(); state = .ground }
            else if b == 0x1B { state = .oscEscape }
            else if oscBuffer.count < 4096 { oscBuffer.append(b) }
        case .oscEscape:
            if b == 0x5C { finishOSC(); state = .ground } // ST = ESC \
            else { finishOSC(); state = .escape; escape(b) }
        }
    }

    private func ground(_ b: UInt8) {
        switch b {
        case 0x1B: state = .escape; intermediates.removeAll()
        case 0x0D: cursorCol = 0; wrapPending = false
        case 0x0A, 0x0B, 0x0C: lineFeed()
        case 0x08:
            wrapPending = false
            if cursorCol > 0 { cursorCol -= 1 }
        case 0x09:
            wrapPending = false
            cursorCol = min(cols - 1, (cursorCol / 8 + 1) * 8)
        case 0x07, 0x00, 0x0E, 0x0F, 0x7F: break
        case 0x01...0x1F: break
        case 0x20...0x7E: put(Unicode.Scalar(b))
        case 0xC2...0xDF: utf8Pending = [b]; utf8Needed = 1
        case 0xE0...0xEF: utf8Pending = [b]; utf8Needed = 2
        case 0xF0...0xF4: utf8Pending = [b]; utf8Needed = 3
        default: put("\u{FFFD}")
        }
    }

    private func escape(_ b: UInt8) {
        state = .ground
        switch b {
        case 0x5B: // [
            state = .csi
            params.removeAll(); currentParam = nil; privateMarker = 0; intermediates.removeAll(); subParamColon = false
        case 0x5D: state = .osc; oscBuffer.removeAll() // ]
        case 0x28, 0x29, 0x2A, 0x2B: state = .charset // ( ) * +
        case 0x23, 0x25, 0x20: state = .escapeIntermediate // # % SP
        case 0x37: saveCursor() // 7
        case 0x38: restoreCursor() // 8
        case 0x44: lineFeed() // D  IND
        case 0x45: cursorCol = 0; lineFeed() // E  NEL
        case 0x4D: reverseIndex() // M  RI
        case 0x63: reset() // c  RIS
        case 0x50, 0x58, 0x5E, 0x5F: state = .osc; oscBuffer.removeAll() // DCS/SOS/PM/APC: swallow to ST
        case 0x1B: state = .escape
        default: break // = > \ and friends
        }
    }

    private func csi(_ b: UInt8) {
        switch b {
        case 0x30...0x39:
            currentParam = (currentParam ?? 0) &* 10 &+ Int(b - 0x30)
            if currentParam! > 65_535 { currentParam = 65_535 }
        case 0x3B: // ;
            params.append(currentParam ?? -1); currentParam = nil
        case 0x3A: // : (SGR sub-parameters) — flatten, SGR handles both forms
            params.append(currentParam ?? -1); currentParam = nil; subParamColon = true
        case 0x3C...0x3F: // < = > ?
            if params.isEmpty && currentParam == nil { privateMarker = b }
        case 0x20...0x2F:
            intermediates.append(b)
        case 0x40...0x7E:
            if currentParam != nil || !params.isEmpty { params.append(currentParam ?? -1) }
            currentParam = nil
            state = .ground
            dispatchCSI(b)
        case 0x1B:
            state = .escape // aborted sequence
        case 0x18, 0x1A:
            state = .ground
        default:
            if b < 0x20 { ground(b) } // C0 controls execute inside CSI
        }
    }

    private func p(_ i: Int, _ def: Int) -> Int {
        guard i < params.count, params[i] >= 0 else { return def }
        return params[i] == 0 && def > 0 ? def : params[i]
    }

    private func dispatchCSI(_ final: UInt8) {
        if privateMarker == 0x3F { privateMode(final); return } // ?
        if privateMarker != 0 || !intermediates.isEmpty {
            if final == 0x63 && privateMarker == 0x3E { reply += Array("\u{1B}[>0;0;0c".utf8) } // secondary DA
            return
        }
        switch final {
        case 0x41: moveCursor(row: cursorRow - p(0, 1), col: cursorCol, clampToRegion: true) // A
        case 0x42, 0x65: moveCursor(row: cursorRow + p(0, 1), col: cursorCol, clampToRegion: true) // B e
        case 0x43, 0x61: moveCursor(row: cursorRow, col: cursorCol + p(0, 1)) // C a
        case 0x44: moveCursor(row: cursorRow, col: cursorCol - p(0, 1)) // D
        case 0x45: moveCursor(row: cursorRow + p(0, 1), col: 0, clampToRegion: true) // E
        case 0x46: moveCursor(row: cursorRow - p(0, 1), col: 0, clampToRegion: true) // F
        case 0x47, 0x60: moveCursor(row: cursorRow, col: p(0, 1) - 1) // G `
        case 0x48, 0x66: moveCursor(row: p(0, 1) - 1, col: p(1, 1) - 1) // H f
        case 0x64: moveCursor(row: p(0, 1) - 1, col: cursorCol) // d
        case 0x4A: eraseDisplay(p(0, 0)) // J
        case 0x4B: eraseLine(p(0, 0)) // K
        case 0x50: deleteChars(p(0, 1)) // P
        case 0x40: insertBlanks(p(0, 1)) // @
        case 0x58: eraseChars(p(0, 1)) // X
        case 0x4C: insertLines(p(0, 1)) // L
        case 0x4D: deleteLines(p(0, 1)) // M
        case 0x53: for _ in 0..<min(p(0, 1), rows) { scrollUp(top: scrollTop, bottom: scrollBottom) } // S
        case 0x54: for _ in 0..<min(p(0, 1), rows) { scrollDown(top: scrollTop, bottom: scrollBottom) } // T
        case 0x72: // r  DECSTBM
            let top = p(0, 1) - 1, bottom = p(1, rows) - 1
            if top < bottom && bottom < rows {
                scrollTop = max(0, top); scrollBottom = bottom
            } else {
                scrollTop = 0; scrollBottom = rows - 1
            }
            moveCursor(row: 0, col: 0)
        case 0x6D: sgr() // m
        case 0x73: saveCursor() // s
        case 0x75: restoreCursor() // u
        case 0x6E: // n  DSR
            if p(0, 0) == 6 { reply += Array("\u{1B}[\(cursorRow + 1);\(cursorCol + 1)R".utf8) }
            else if p(0, 0) == 5 { reply += Array("\u{1B}[0n".utf8) }
        case 0x63: // c  primary DA
            if p(0, 0) == 0 { reply += Array("\u{1B}[?1;2c".utf8) }
        case 0x62: // b  REP
            if let last = lastPrinted { for _ in 0..<min(p(0, 1), cols * rows) { put(last) } }
        default:
            break // h/l (ANSI modes), t (window ops), q … ignored
        }
    }

    private func privateMode(_ final: UInt8) {
        guard final == 0x68 || final == 0x6C else { return } // h / l
        let on = final == 0x68
        for mode in params where mode >= 0 {
            switch mode {
            case 1: applicationCursorKeys = on
            case 25: cursorVisible = on
            case 2004: bracketedPaste = on
            case 47, 1047, 1049:
                if on { enterAlternateScreen(saveCursor: mode == 1049) } else { leaveAlternateScreen(restoreCursor: mode == 1049) }
            default: break // 7 (autowrap) is always on; 12, 1000-1006 (mouse) unsupported
            }
        }
    }

    private func finishOSC() {
        // "0;title" or "2;title" sets the window title; other OSCs (7 cwd, 8 links, 52 clipboard…) ignored.
        let s = String(decoding: oscBuffer, as: UTF8.self)
        oscBuffer.removeAll()
        if let semi = s.firstIndex(of: ";") {
            let code = s[s.startIndex..<semi]
            if code == "0" || code == "2" { title = String(s[s.index(after: semi)...]) }
        }
    }

    // MARK: SGR

    private func sgr() {
        if params.isEmpty { style = TermStyle(); return }
        var i = 0
        while i < params.count {
            let code = params[i] < 0 ? 0 : params[i]
            switch code {
            case 0: style = TermStyle()
            case 1: style.bold = true
            case 2: style.dim = true
            case 3: style.italic = true
            case 4, 21: style.underline = true
            case 7: style.inverse = true
            case 9: style.strikethrough = true
            case 22: style.bold = false; style.dim = false
            case 23: style.italic = false
            case 24: style.underline = false
            case 27: style.inverse = false
            case 29: style.strikethrough = false
            case 30...37: style.fg = .indexed(UInt8(code - 30))
            case 39: style.fg = .default
            case 40...47: style.bg = .indexed(UInt8(code - 40))
            case 49: style.bg = .default
            case 90...97: style.fg = .indexed(UInt8(code - 90 + 8))
            case 100...107: style.bg = .indexed(UInt8(code - 100 + 8))
            case 38, 48:
                let (color, used) = extendedColor(from: i + 1)
                if let color { if code == 38 { style.fg = color } else { style.bg = color } }
                i += used
            default: break
            }
            i += 1
        }
    }

    /// Parses `5;n` or `2;r;g;b` (also the colon form `2::r:g:b`, which carries an empty colour-space id).
    private func extendedColor(from start: Int) -> (TermColor?, Int) {
        guard start < params.count else { return (nil, 0) }
        func v(_ k: Int) -> Int? { k < params.count ? params[k] : nil }
        switch params[start] {
        case 5:
            guard let n = v(start + 1), n >= 0 else { return (nil, 1) }
            return (.indexed(UInt8(clamping: n)), 2)
        case 2:
            var k = start + 1
            // Colon form may include a colour-space id: 38:2:<id>:r:g:b — skip an empty/extra slot.
            if subParamColon, params.count - k >= 4 { k += 1 }
            guard let r = v(k), let g = v(k + 1), let b = v(k + 2) else { return (nil, params.count - start) }
            return (.rgb(UInt8(clamping: max(r, 0)), UInt8(clamping: max(g, 0)), UInt8(clamping: max(b, 0))), k + 2 - start + 1)
        default:
            return (nil, 1)
        }
    }

    // MARK: Printing

    private var lastPrinted: Unicode.Scalar?

    private func index(ofScreenRow r: Int) -> Int { lines.count - rows + r }

    private func put(_ scalar: Unicode.Scalar) {
        let width = Self.displayWidth(scalar)
        if width == 0 {
            appendCombining(scalar)
            return
        }
        lastPrinted = scalar
        if wrapPending {
            wrapPending = false
            cursorCol = 0
            lineFeed()
        }
        if width == 2 && cursorCol == cols - 1 {
            // A wide glyph never splits across lines.
            setCell(row: cursorRow, col: cursorCol, TermCell(text: " ", style: style))
            cursorCol = 0
            lineFeed()
        }
        setCell(row: cursorRow, col: cursorCol, TermCell(text: String(Character(scalar)), style: style))
        if width == 2 { setCell(row: cursorRow, col: cursorCol + 1, TermCell(text: "", style: style)) }
        let next = cursorCol + width
        if next >= cols {
            cursorCol = cols - 1
            wrapPending = true
        } else {
            cursorCol = next
        }
    }

    private func appendCombining(_ scalar: Unicode.Scalar) {
        // Attach to the cell just written (before the cursor, or at it when a wrap is pending).
        var col = wrapPending ? cursorCol : cursorCol - 1
        let li = index(ofScreenRow: cursorRow)
        guard col >= 0, col < lines[li].count else { return }
        if lines[li][col].text.isEmpty, col > 0 { col -= 1 }
        lines[li][col].text.unicodeScalars.append(scalar)
    }

    private func setCell(row: Int, col: Int, _ cell: TermCell) {
        guard row >= 0, row < rows, col >= 0, col < cols else { return }
        let li = index(ofScreenRow: row)
        if lines[li].count <= col {
            lines[li].reserveCapacity(col + 1)
            while lines[li].count <= col {
                lines[li].append(.blank)
            }
        }
        lines[li][col] = cell
    }

    static func displayWidth(_ s: Unicode.Scalar) -> Int {
        let v = s.value
        if v < 0x300 { return 1 }
        // Combining marks, zero-width joiners, variation selectors.
        if (0x0300...0x036F).contains(v) || (0x1AB0...0x1AFF).contains(v) || (0x1DC0...0x1DFF).contains(v)
            || (0x20D0...0x20FF).contains(v) || (0xFE20...0xFE2F).contains(v) || (0xFE00...0xFE0F).contains(v)
            || v == 0x200B || v == 0x200C || v == 0x200D || v == 0x2060 || (0xE0100...0xE01EF).contains(v) {
            return 0
        }
        if s.properties.generalCategory == .nonspacingMark || s.properties.generalCategory == .enclosingMark { return 0 }
        // East Asian wide / fullwidth and emoji presentation.
        if (0x1100...0x115F).contains(v) || (0x2E80...0x303E).contains(v) || (0x3041...0x33FF).contains(v)
            || (0x3400...0x4DBF).contains(v) || (0x4E00...0x9FFF).contains(v) || (0xA000...0xA4CF).contains(v)
            || (0xAC00...0xD7A3).contains(v) || (0xF900...0xFAFF).contains(v) || (0xFE30...0xFE4F).contains(v)
            || (0xFF00...0xFF60).contains(v) || (0xFFE0...0xFFE6).contains(v) || (0x1F300...0x1F64F).contains(v)
            || (0x1F900...0x1F9FF).contains(v) || (0x1FA70...0x1FAFF).contains(v) || (0x20000...0x3FFFD).contains(v)
            || (0x1F680...0x1F6FF).contains(v) {
            return 2
        }
        return 1
    }

    // MARK: Cursor & scrolling

    private func moveCursor(row: Int, col: Int, clampToRegion: Bool = false) {
        wrapPending = false
        var r = row
        if clampToRegion, cursorRow >= scrollTop, cursorRow <= scrollBottom {
            r = min(max(r, scrollTop), scrollBottom)
        }
        cursorRow = min(max(r, 0), rows - 1)
        cursorCol = min(max(col, 0), cols - 1)
    }

    private func saveCursor() { saved = (cursorRow, cursorCol, style) }

    private func restoreCursor() {
        guard let s = saved else { moveCursor(row: 0, col: 0); return }
        moveCursor(row: s.row, col: s.col)
        style = s.style
    }

    private func lineFeed() {
        wrapPending = false
        if cursorRow == scrollBottom {
            scrollUp(top: scrollTop, bottom: scrollBottom)
        } else if cursorRow < rows - 1 {
            cursorRow += 1
        }
    }

    private func reverseIndex() {
        wrapPending = false
        if cursorRow == scrollTop {
            scrollDown(top: scrollTop, bottom: scrollBottom)
        } else if cursorRow > 0 {
            cursorRow -= 1
        }
    }

    private func blankLine() -> [TermCell] {
        guard style.bg != .default else { return [] }
        var row: [TermCell] = []
        row.reserveCapacity(cols)
        let fill = TermCell(text: " ", style: TermStyle(bg: style.bg))
        for _ in 0..<cols { row.append(fill) }
        return row
    }

    private func scrollUp(top: Int, bottom: Int) {
        if top == 0 && bottom == rows - 1 && !usingAlternateScreen {
            // Full-screen scroll: the top line becomes scrollback.
            lines.append(blankLine())
            trimScrollback()
        } else {
            let t = index(ofScreenRow: top), b = index(ofScreenRow: bottom)
            lines.remove(at: t)
            lines.insert(blankLine(), at: b)
        }
    }

    private func scrollDown(top: Int, bottom: Int) {
        let t = index(ofScreenRow: top), b = index(ofScreenRow: bottom)
        lines.remove(at: b)
        lines.insert(blankLine(), at: t)
    }

    private func trimScrollback() {
        let excess = frozenLineCount - scrollbackLimit
        // Trim in chunks so renderers rebuild rarely.
        if excess > 0 {
            let drop = min(frozenLineCount, excess + max(scrollbackLimit / 5, 1))
            lines.removeFirst(drop)
            generation &+= 1
        }
    }

    private func insertLines(_ n: Int) {
        guard cursorRow >= scrollTop, cursorRow <= scrollBottom else { return }
        for _ in 0..<min(n, scrollBottom - cursorRow + 1) { scrollDown(top: cursorRow, bottom: scrollBottom) }
        cursorCol = 0
        wrapPending = false
    }

    private func deleteLines(_ n: Int) {
        guard cursorRow >= scrollTop, cursorRow <= scrollBottom else { return }
        for _ in 0..<min(n, scrollBottom - cursorRow + 1) {
            let t = index(ofScreenRow: cursorRow), b = index(ofScreenRow: scrollBottom)
            lines.remove(at: t)
            lines.insert(blankLine(), at: b)
        }
        cursorCol = 0
        wrapPending = false
    }

    // MARK: Erasing

    private var eraseCell: TermCell { TermCell(text: " ", style: TermStyle(bg: style.bg)) }

    private func eraseLine(_ mode: Int) {
        let li = index(ofScreenRow: cursorRow)
        switch mode {
        case 0: truncateOrFill(li, from: cursorCol, to: cols)
        case 1: truncateOrFill(li, from: 0, to: cursorCol + 1)
        default: lines[li] = blankLine()
        }
        wrapPending = false
    }

    /// Erase [from, to) on a line: with a default background, trailing erases simply truncate.
    private func truncateOrFill(_ li: Int, from: Int, to: Int) {
        if style.bg == .default && to >= lines[li].count {
            if from < lines[li].count { lines[li].removeSubrange(from...) }
            return
        }
        if lines[li].count < to {
            lines[li].append(contentsOf: Array(repeating: TermCell.blank, count: to - lines[li].count))
        }
        for c in from..<to { lines[li][c] = eraseCell }
    }

    private func eraseDisplay(_ mode: Int) {
        switch mode {
        case 0:
            eraseLine(0)
            if cursorRow + 1 < rows { for r in (cursorRow + 1)..<rows { lines[index(ofScreenRow: r)] = blankLine() } }
        case 1:
            eraseLine(1)
            for r in 0..<cursorRow { lines[index(ofScreenRow: r)] = blankLine() }
        case 2:
            for r in 0..<rows { lines[index(ofScreenRow: r)] = blankLine() }
        case 3:
            // Erase scrollback (clear / ⌘K in most terminals).
            if frozenLineCount > 0 {
                lines.removeFirst(frozenLineCount)
                generation &+= 1
            }
        default: break
        }
        wrapPending = false
    }

    private func deleteChars(_ n: Int) {
        let li = index(ofScreenRow: cursorRow)
        guard cursorCol < lines[li].count else { return }
        let end = min(lines[li].count, cursorCol + n)
        lines[li].removeSubrange(cursorCol..<end)
        if style.bg != .default {
            lines[li].append(contentsOf: Array(repeating: eraseCell, count: max(0, cols - lines[li].count)))
        }
        wrapPending = false
    }

    private func insertBlanks(_ n: Int) {
        let li = index(ofScreenRow: cursorRow)
        guard cursorCol < lines[li].count else { return }
        lines[li].insert(contentsOf: Array(repeating: eraseCell, count: min(n, cols)), at: cursorCol)
        if lines[li].count > cols { lines[li].removeSubrange(cols...) }
        wrapPending = false
    }

    private func eraseChars(_ n: Int) {
        let li = index(ofScreenRow: cursorRow)
        let end = min(cols, cursorCol + n)
        if lines[li].count < end {
            lines[li].reserveCapacity(end)
            while lines[li].count < end { lines[li].append(.blank) }
        }
        let cell = eraseCell
        for c in cursorCol..<end { lines[li][c] = cell }
        wrapPending = false
    }

    // MARK: Alternate screen

    private func enterAlternateScreen(saveCursor: Bool) {
        guard !usingAlternateScreen else { return }
        mainScreen = (lines, cursorRow, cursorCol, style)
        lines = Array(repeating: [], count: rows)
        usingAlternateScreen = true
        if !saveCursor { /* keep position */ } else { cursorRow = min(cursorRow, rows - 1) }
        scrollTop = 0
        scrollBottom = rows - 1
        wrapPending = false
        generation &+= 1
    }

    private func leaveAlternateScreen(restoreCursor: Bool) {
        guard usingAlternateScreen, let main = mainScreen else { return }
        lines = main.lines
        // The main screen may have been sized differently.
        while lines.count < rows { lines.append([]) }
        if restoreCursor {
            cursorRow = min(main.row, rows - 1)
            cursorCol = min(main.col, cols - 1)
            style = main.style
        }
        mainScreen = nil
        usingAlternateScreen = false
        scrollTop = 0
        scrollBottom = rows - 1
        wrapPending = false
        generation &+= 1
    }
}
