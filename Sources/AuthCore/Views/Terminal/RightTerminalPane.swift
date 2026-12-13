import AppKit
import Darwin
import SwiftUI

// MARK: - Colours

enum TerminalPalette {
    static let foreground = Theme.dynamicNS(dark: 0xD9DAE0, light: 0x24252B)
    static let background = Theme.dynamicNS(dark: 0x101114, light: 0xFBFAF6)
    static let headerBackground = Theme.dynamicNS(dark: 0x16171B, light: 0xF1EFE8)
    static let selection = Theme.dynamicNS(dark: 0x3A4A78, light: 0xC9D5F5)

    /// xterm-style 16 colours tuned per appearance.
    static let ansi: [NSColor] = [
        Theme.dynamicNS(dark: 0x2A2C33, light: 0x24252B), // black
        Theme.dynamicNS(dark: 0xF07178, light: 0xC0392B), // red
        Theme.dynamicNS(dark: 0x9BD37C, light: 0x2E8B3D), // green
        Theme.dynamicNS(dark: 0xE8C26E, light: 0x9A6B00), // yellow
        Theme.dynamicNS(dark: 0x7AA2F7, light: 0x2F5FC4), // blue
        Theme.dynamicNS(dark: 0xC79BF2, light: 0x8A3FB8), // magenta
        Theme.dynamicNS(dark: 0x74C7D6, light: 0x16808F), // cyan
        Theme.dynamicNS(dark: 0xC9CBD3, light: 0x6B6D75), // white
        Theme.dynamicNS(dark: 0x6B6E79, light: 0x8A8C94), // bright black
        Theme.dynamicNS(dark: 0xFF8A92, light: 0xE0443A), // bright red
        Theme.dynamicNS(dark: 0xB5E890, light: 0x3DA14F), // bright green
        Theme.dynamicNS(dark: 0xFFD98A, light: 0xB98200), // bright yellow
        Theme.dynamicNS(dark: 0x9DBBFF, light: 0x4677DC), // bright blue
        Theme.dynamicNS(dark: 0xDDB5FF, light: 0xA555D0), // bright magenta
        Theme.dynamicNS(dark: 0x99E2EE, light: 0x1F99A8), // bright cyan
        Theme.dynamicNS(dark: 0xF4F5F8, light: 0x3A3B42), // bright white
    ]

    static func color(_ c: TermColor, isForeground: Bool) -> NSColor {
        switch c {
        case .default: return isForeground ? foreground : background
        case .indexed(let n): return indexed(Int(n))
        case .rgb(let r, let g, let b):
            return NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
        }
    }

    private static var cube: [Int: NSColor] = [:]

    static func indexed(_ n: Int) -> NSColor {
        if n < 16 { return ansi[max(n, 0)] }
        if let c = cube[n] { return c }
        let color: NSColor
        if n < 232 {
            let i = n - 16
            let steps: [CGFloat] = [0, 95, 135, 175, 215, 255]
            color = NSColor(srgbRed: steps[i / 36] / 255, green: steps[(i / 6) % 6] / 255, blue: steps[i % 6] / 255, alpha: 1)
        } else {
            let v = CGFloat(8 + (n - 232) * 10) / 255
            color = NSColor(srgbRed: v, green: v, blue: v, alpha: 1)
        }
        cube[n] = color
        return color
    }
}

// MARK: - Engine (thread-safe screen + PTY)

struct TerminalScreenSnapshot: Sendable {
    let generation: Int
    let frozenLineCount: Int
    let rows: Int
    let cursorRow: Int
    let cursorCol: Int
    let cursorVisible: Bool
    let title: String?
    let frozenStartIndex: Int
    let frozenSlice: [[TermCell]]
    let screenLines: [[TermCell]]
}

/// Owns the screen model and the PTY. Output is parsed on the PTY queue under a lock; the main thread
/// is notified (coalesced to ~60 fps) to render.
final class TerminalEngine: @unchecked Sendable {
    let lock = NSLock()
    let screen: TerminalScreen
    private(set) var pty: LocalPTYSession?
    private var renderScheduled = false
    var onNeedsRender: (@MainActor () -> Void)?
    var onExit: (@MainActor (Int32) -> Void)?

    init(cols: Int, rows: Int) {
        screen = TerminalScreen(cols: cols, rows: rows)
    }

    func attach(_ session: LocalPTYSession) {
        lock.lock(); pty = session; lock.unlock()
        session.onOutput = { [weak self] data in self?.receive(data) }
        session.onExit = { [weak self] status in
            guard let self else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.onExit?(status) } }
            self.scheduleRender()
        }
        session.start()
    }

    func detach() -> LocalPTYSession? {
        lock.lock(); defer { lock.unlock() }
        let p = pty
        pty = nil
        return p
    }

    func receive(_ data: Data) {
        lock.lock()
        screen.feed(data)
        let reply = screen.takeReply()
        let session = pty
        lock.unlock()
        if !reply.isEmpty { session?.write(reply) }
        scheduleRender()
    }

    func scheduleRender() {
        lock.lock()
        if renderScheduled { lock.unlock(); return }
        renderScheduled = true
        lock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in
            guard let self else { return }
            self.lock.lock(); self.renderScheduled = false; self.lock.unlock()
            MainActor.assumeIsolated { self.onNeedsRender?() }
        }
    }

    func snapshot(renderedGeneration: Int, renderedFrozen: Int) -> TerminalScreenSnapshot {
        lock.lock()
        defer { lock.unlock() }
        let fullRebuild = (screen.generation != renderedGeneration) || (screen.frozenLineCount < renderedFrozen)
        let startIdx = fullRebuild ? 0 : renderedFrozen
        let frozenCount = screen.frozenLineCount
        let frozenSlice: [[TermCell]] = frozenCount > startIdx ? Array(screen.lines[startIdx..<frozenCount]) : []
        var activeRows: [[TermCell]] = []
        activeRows.reserveCapacity(screen.rows)
        for r in 0..<screen.rows {
            activeRows.append(screen.screenLine(r))
        }
        return TerminalScreenSnapshot(
            generation: screen.generation,
            frozenLineCount: frozenCount,
            rows: screen.rows,
            cursorRow: screen.cursorRow,
            cursorCol: screen.cursorCol,
            cursorVisible: screen.cursorVisible,
            title: screen.title,
            frozenStartIndex: startIdx,
            frozenSlice: frozenSlice,
            screenLines: activeRows
        )
    }

    func withScreen<T>(_ body: (TerminalScreen) -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body(screen)
    }
}

// MARK: - Renderer (screen → NSTextStorage, incremental)

/// Appends newly-frozen scrollback lines and replaces only the live screen region on each update;
/// rebuilds fully when the screen's `generation` changes (trim, clear, alternate screen).
@MainActor
final class TerminalRenderer {
    private struct AttrCacheKey: Hashable {
        let style: TermStyle
        let cursor: Bool
    }

    let storage = NSTextStorage()
    var font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private lazy var boldFont = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
    private lazy var italicFont = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
    private(set) var renderedGeneration = -1
    private(set) var renderedFrozen = 0
    private var frozenLength = 0 // UTF-16 length of the frozen prefix in `storage`
    private var attrCache: [AttrCacheKey: [NSAttributedString.Key: Any]] = [:]
    var cursorEnabled = true

    @discardableResult
    func render(_ screen: TerminalScreen, cursorShown: Bool) -> Bool {
        let fullRebuild = (screen.generation != renderedGeneration) || (screen.frozenLineCount < renderedFrozen)
        let startIdx = fullRebuild ? 0 : renderedFrozen
        let frozenSlice: [[TermCell]] = screen.frozenLineCount > startIdx ? Array(screen.lines[startIdx..<screen.frozenLineCount]) : []
        var activeRows: [[TermCell]] = []
        activeRows.reserveCapacity(screen.rows)
        for r in 0..<screen.rows { activeRows.append(screen.screenLine(r)) }
        return render(TerminalScreenSnapshot(
            generation: screen.generation,
            frozenLineCount: screen.frozenLineCount,
            rows: screen.rows,
            cursorRow: screen.cursorRow,
            cursorCol: screen.cursorCol,
            cursorVisible: screen.cursorVisible,
            title: screen.title,
            frozenStartIndex: startIdx,
            frozenSlice: frozenSlice,
            screenLines: activeRows
        ), cursorShown: cursorShown)
    }

    /// Renders from a lock-free snapshot (all NSAttributedString building happens outside `engine.lock`).
    @discardableResult
    func render(_ snap: TerminalScreenSnapshot, cursorShown: Bool) -> Bool {
        storage.beginEditing()
        defer { storage.endEditing() }
        var changed = false
        if snap.generation != renderedGeneration || snap.frozenLineCount < renderedFrozen {
            storage.setAttributedString(NSAttributedString())
            renderedGeneration = snap.generation
            renderedFrozen = 0
            frozenLength = 0
            changed = true
        }
        // 1. Freeze lines that scrolled off since the last render.
        if snap.frozenLineCount > renderedFrozen, !snap.frozenSlice.isEmpty {
            let chunk = NSMutableAttributedString()
            for line in snap.frozenSlice {
                chunk.append(attributed(line, cursorCol: nil))
                chunk.append(newline)
            }
            // Replace the old live region with the new frozen lines (live is re-rendered below).
            storage.replaceCharacters(in: NSRange(location: frozenLength, length: storage.length - frozenLength), with: chunk)
            frozenLength += chunk.length
            renderedFrozen = snap.frozenLineCount
            changed = true
        }
        // 2. Live screen: trailing blank rows below the cursor are omitted.
        var lastRow = max(0, snap.rows - 1)
        while lastRow > snap.cursorRow, lastRow < snap.screenLines.count,
              !snap.screenLines[lastRow].contains(where: { !$0.isBlank }) {
            lastRow -= 1
        }
        let live = NSMutableAttributedString()
        for r in 0...min(lastRow, max(0, snap.screenLines.count - 1)) {
            let showCursor = cursorShown && cursorEnabled && snap.cursorVisible && r == snap.cursorRow
            live.append(attributed(snap.screenLines[r], cursorCol: showCursor ? snap.cursorCol : nil))
            if r < lastRow { live.append(newline) }
        }
        let liveRange = NSRange(location: frozenLength, length: storage.length - frozenLength)
        if storage.attributedSubstring(from: liveRange).isEqual(to: live) { return changed }
        storage.replaceCharacters(in: liveRange, with: live)
        return true
    }

    func reset() {
        storage.setAttributedString(NSAttributedString())
        renderedGeneration = -1
        renderedFrozen = 0
        frozenLength = 0
        attrCache.removeAll(keepingCapacity: true)
    }

    private lazy var newline = NSAttributedString(string: "\n", attributes: [.font: font, .foregroundColor: TerminalPalette.foreground])

    private func attributes(for style: TermStyle, cursor: Bool) -> [NSAttributedString.Key: Any] {
        let key = AttrCacheKey(style: style, cursor: cursor)
        if let cached = attrCache[key] { return cached }
        var fg = TerminalPalette.color(style.fg, isForeground: true)
        var bg: NSColor? = style.bg == .default ? nil : TerminalPalette.color(style.bg, isForeground: false)
        if case .indexed(let n) = style.fg, style.bold, n < 8 { fg = TerminalPalette.indexed(Int(n) + 8) }
        if style.inverse != cursor { // inverse XOR cursor
            let newBg = fg
            fg = bg ?? TerminalPalette.background
            bg = newBg
        }
        if style.dim { fg = fg.withAlphaComponent(0.6) }
        var attrs: [NSAttributedString.Key: Any] = [
            .font: style.bold ? boldFont : (style.italic ? italicFont : font),
            .foregroundColor: fg,
        ]
        if let bg { attrs[.backgroundColor] = bg }
        if style.underline { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if style.strikethrough { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if attrCache.count > 512 { attrCache.removeAll(keepingCapacity: true) }
        attrCache[key] = attrs
        return attrs
    }

    func attributed(_ line: [TermCell], cursorCol: Int?) -> NSAttributedString {
        var cells = line
        // Trim trailing blanks (but keep the cursor cell reachable).
        var end = cells.count
        while end > 0, cells[end - 1].isBlank { end -= 1 }
        if let c = cursorCol, c >= end {
            if cells.count <= c { cells.append(contentsOf: Array(repeating: .blank, count: c - cells.count + 1)) }
            end = c + 1
        }
        let out = NSMutableAttributedString()
        var i = 0
        while i < end {
            let isCursor = i == cursorCol
            let style = cells[i].style
            var text = ""
            var j = i
            while j < end, cells[j].style == style, (j == cursorCol) == isCursor {
                text += cells[j].text
                j += 1
                if isCursor { break }
            }
            out.append(NSAttributedString(string: text, attributes: attributes(for: style, cursor: isCursor)))
            i = j
        }
        return out
    }
}

// MARK: - Session model (main actor)

@MainActor
final class TerminalSessionModel: ObservableObject {
    weak var session: WindowSession?

    @Published private(set) var isRunning = false
    @Published private(set) var exitStatus: Int32?
    @Published private(set) var currentDirectory: String = NSHomeDirectory()
    @Published private(set) var shellTitle: String = "zsh"
    @Published var focusToken = 0

    let renderer = TerminalRenderer()
    private var engine = TerminalEngine(cols: 80, rows: 24)
    private(set) var cols = 80
    private(set) var rows = 24
    private var lastCwdCheck = Date.distantPast
    private var startedOnce = false
    private var ownedCodexThread: String?
    private var hasFocus = false
    private var isViewMounted = true
    private var needsDeferredRender = false
    /// Set by the text view: called after the storage changes so it can keep the scroll pinned.
    var didRender: (() -> Void)?

    init(session: WindowSession?) {
        self.session = session
        wire(engine)
    }

    private func wire(_ e: TerminalEngine) {
        e.onNeedsRender = { [weak self] in self?.renderNow() }
        e.onExit = { [weak self, weak e] status in
            guard let self, let e, e === self.engine else { return }
            self.isRunning = false
            self.exitStatus = status
            self.releaseCodexThread()
            _ = e.detach()
            e.receive(Data("\r\n\u{1B}[2m[Process completed — press Return to start a new shell]\u{1B}[0m\r\n".utf8))
        }
    }

    var hasStarted: Bool { startedOnce }
    var applicationCursorKeys: Bool { engine.withScreen { $0.applicationCursorKeys } }
    var bracketedPaste: Bool { engine.withScreen { $0.bracketedPaste } }

    /// Default directory for new shells: the active canvas's attached folder, else home.
    var preferredDirectory: String {
        if let w = session?.activeCanvas?.workspacePath, FileManager.default.fileExists(atPath: w) { return w }
        return NSHomeDirectory()
    }

    nonisolated static func shellEnvironment() -> [String: String] {
        var env = BinaryResolver.agentEnvironment()
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Auth"
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        if env["LC_CTYPE"] == nil { env["LC_CTYPE"] = env["LANG"] }
        env.removeValue(forKey: "TERM_SESSION_ID")
        env.removeValue(forKey: "ITERM_SESSION_ID")
        env.removeValue(forKey: "INSIDE_EMACS")
        return env
    }

    func startIfNeeded() {
        guard !isRunning else { return }
        start(in: startedOnce ? currentDirectory : preferredDirectory)
    }

    @discardableResult
    private func start(in directory: String, executable: String? = nil, arguments: [String] = ["-l"],
                       environment: [String: String] = TerminalSessionModel.shellEnvironment()) -> Bool {
        let fresh = TerminalEngine(cols: cols, rows: rows)
        wire(fresh)
        engine = fresh
        renderer.reset()
        let shell = FileManager.default.isExecutableFile(atPath: "/bin/zsh") ? "/bin/zsh" : "/bin/sh"
        do {
            let session = try LocalPTYSession(executable: executable ?? shell, arguments: arguments,
                                               environment: environment,
                                               workingDirectory: directory, cols: cols, rows: rows)
            startedOnce = true
            isRunning = true
            exitStatus = nil
            currentDirectory = directory
            fresh.attach(session)
        } catch {
            fresh.receive(Data("\u{1B}[31mCould not start a shell: \(error)\u{1B}[0m\r\n".utf8))
            isRunning = false
        }
        renderNow()
        return isRunning
    }

    func resumeCodex(threadId: String, directory: String, executable: String, home: URL) -> Bool {
        guard !isRunning else { return false }
        var env = Self.shellEnvironment()
        env["CODEX_HOME"] = home.path
        env["CODEX_SQLITE_HOME"] = home.path
        ownedCodexThread = threadId
        let success = start(in: directory, executable: executable,
                            arguments: ["--sandbox", "read-only", "--ask-for-approval", "never", "resume", threadId],
                            environment: env)
        if !success { releaseCodexThread() }
        return success
    }

    private func releaseCodexThread() {
        if let ownedCodexThread { session?.controller.terminalCodexThreads.remove(ownedCodexThread) }
        ownedCodexThread = nil
    }

    func restart() {
        let dir = isRunning ? currentDirectory : (startedOnce ? currentDirectory : preferredDirectory)
        guard ownedCodexThread == nil else { return }
        engine.detach()?.terminate(wait: false)
        isRunning = false
        start(in: dir)
    }

    /// Erase scrollback and screen, then ask the shell to redraw its prompt (Ctrl-L).
    func clear() {
        engine.withScreen { $0.clearAll() }
        renderer.reset()
        renderNow()
        if isRunning { send([0x0C]) }
    }

    /// Clear the current input line and `cd` into the active canvas's folder.
    func cdToWorkspace() {
        guard let path = session?.activeCanvas?.workspacePath else {
            session?.controller.showToast("This canvas has no attached folder", icon: "folder.badge.questionmark", isError: true)
            return
        }
        if !isRunning { start(in: path); return }
        send("\u{15}cd -- \(WorkspaceController.shellQuote(path))\r")
    }

    func openInTerminalApp() {
        refreshCurrentDirectory(force: true)
        let url = URL(fileURLWithPath: currentDirectory, isDirectory: true)
        let terminalApp = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([url], withApplicationAt: terminalApp, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error {
                Task { @MainActor [weak self] in
                    self?.session?.controller.showToast("Couldn't open Terminal: \(error.localizedDescription)", icon: "exclamationmark.triangle.fill", isError: true)
                }
            }
        }
    }

    /// Stop the shell and its whole process tree (used on quit).
    func terminate(wait: Bool = true) {
        engine.detach()?.terminate(wait: wait || ownedCodexThread != nil)
        releaseCodexThread()
        isRunning = false
    }

    func send(_ bytes: [UInt8]) {
        guard isRunning else { return }
        engine.pty?.write(bytes)
    }

    func send(_ string: String) { send(Array(string.utf8)) }

    func paste(_ text: String) {
        var t = text.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
        if bracketedPaste {
            t = t.replacingOccurrences(of: "\u{1B}[201~", with: "")
            t = "\u{1B}[200~" + t + "\u{1B}[201~"
        }
        send(t)
    }

    func resize(cols newCols: Int, rows newRows: Int) {
        let c = max(newCols, 20), r = max(newRows, 4)
        guard c != cols || r != rows else { return }
        cols = c
        rows = r
        engine.withScreen { $0.resize(cols: c, rows: r) }
        engine.pty?.resize(cols: c, rows: r)
        renderNow()
    }

    func setFocused(_ focused: Bool) {
        guard hasFocus != focused else { return }
        hasFocus = focused
        renderNow()
    }

    func setViewMounted(_ mounted: Bool) {
        guard isViewMounted != mounted else { return }
        isViewMounted = mounted
        if mounted, needsDeferredRender {
            needsDeferredRender = false
            renderNow()
        }
    }

    func renderNow() {
        guard isViewMounted else {
            needsDeferredRender = true
            return
        }
        let snap = engine.snapshot(renderedGeneration: renderer.renderedGeneration, renderedFrozen: renderer.renderedFrozen)
        let changed = renderer.render(snap, cursorShown: isRunning)
        if let t = snap.title, !t.isEmpty, t != shellTitle { shellTitle = t }
        refreshCurrentDirectory(force: false)
        if changed { didRender?() }
    }

    private func refreshCurrentDirectory(force: Bool) {
        guard force || Date().timeIntervalSince(lastCwdCheck) > 0.5, let pid = engine.pty?.pid else { return }
        lastCwdCheck = Date()
        if let dir = Self.workingDirectory(of: pid), dir != currentDirectory { currentDirectory = dir }
    }

    /// The live working directory of a process (macOS `proc_pidinfo`).
    nonisolated static func workingDirectory(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafePointer(to: &info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return path.isEmpty ? nil : path
    }

    var displayDirectory: String {
        let home = NSHomeDirectory()
        if currentDirectory == home { return "~" }
        if currentDirectory.hasPrefix(home + "/") { return "~" + currentDirectory.dropFirst(home.count) }
        return currentDirectory
    }
}

// MARK: - Text view

/// Read-only, selectable NSTextView that forwards keystrokes to the PTY.
final class TerminalTextView: NSTextView {
    weak var model: TerminalSessionModel?

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { MainActor.assumeIsolated { model?.setFocused(true) } }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { MainActor.assumeIsolated { model?.setFocused(false) } }
        return ok
    }

    override func keyDown(with event: NSEvent) {
        guard let model else { return }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods.contains(.command) { super.keyDown(with: event); return }
        if !model.isRunning {
            if event.keyCode == 36 || event.keyCode == 76 { model.restart() }
            return
        }
        if let bytes = Self.bytes(for: event, applicationCursor: model.applicationCursorKeys) {
            model.send(bytes)
            scrollToEndOfDocument(nil)
        }
    }

    /// Key → bytes mapping (xterm conventions).
    static func bytes(for event: NSEvent, applicationCursor: Bool) -> [UInt8]? {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let option = mods.contains(.option)
        let control = mods.contains(.control)
        let shift = mods.contains(.shift)
        let esc: UInt8 = 0x1B
        func csi(_ s: String) -> [UInt8] { [esc] + Array("[\(s)".utf8) }
        func cursor(_ c: Character) -> [UInt8] {
            if control || option || shift {
                let m = 1 + (shift ? 1 : 0) + (option ? 2 : 0) + (control ? 4 : 0)
                if option && !control && !shift {
                    // ⌥← / ⌥→ jump words in zsh/bash/readline.
                    if c == "D" { return [esc, UInt8(ascii: "b")] }
                    if c == "C" { return [esc, UInt8(ascii: "f")] }
                }
                return csi("1;\(m)\(c)")
            }
            return applicationCursor ? [esc, UInt8(ascii: "O"), UInt8(ascii: String(c).unicodeScalars.first!)]
                                     : csi(String(c))
        }
        switch event.keyCode {
        case 36, 76: return [0x0D]
        case 51: return option ? [esc, 0x7F] : (control ? [0x08] : [0x7F])
        case 117: return csi("3~")
        case 48: return shift ? csi("Z") : [0x09]
        case 53: return [esc]
        case 123: return cursor("D")
        case 124: return cursor("C")
        case 125: return cursor("B")
        case 126: return cursor("A")
        case 115: return csi("H")
        case 119: return csi("F")
        case 116: return csi("5~")
        case 121: return csi("6~")
        case 122: return [esc] + Array("OP".utf8) // F1
        case 120: return [esc] + Array("OQ".utf8)
        case 99: return [esc] + Array("OR".utf8)
        case 118: return [esc] + Array("OS".utf8)
        default: break
        }
        if control, let raw = event.charactersIgnoringModifiers?.lowercased().unicodeScalars.first {
            switch raw {
            case "a"..."z": return [UInt8(raw.value - 0x60)]
            case "@", " ", "2": return [0x00]
            case "[", "3": return [0x1B]
            case "\\", "4": return [0x1C]
            case "]", "5": return [0x1D]
            case "^", "6": return [0x1E]
            case "_", "-", "/", "7": return [0x1F]
            case "8": return [0x7F]
            default: break
            }
        }
        guard let chars = event.characters, !chars.isEmpty else { return nil }
        // Ignore private-use function-key characters we did not map.
        if let s = chars.unicodeScalars.first, (0xF700...0xF8FF).contains(s.value) { return nil }
        return Array(chars.utf8)
    }

    override func paste(_ sender: Any?) {
        guard let model, let text = NSPasteboard.general.string(forType: .string) else { return }
        model.paste(text)
        scrollToEndOfDocument(nil)
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)) {
            return MainActor.assumeIsolated { model?.isRunning ?? false } && NSPasteboard.general.string(forType: .string) != nil
        }
        return super.validateUserInterfaceItem(item)
    }

    // Drag a file onto the terminal → its quoted path (like Terminal.app).
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL], !urls.isEmpty else {
            return super.performDragOperation(sender)
        }
        let text = urls.map { WorkspaceController.shellQuote($0.path) }.joined(separator: " ") + " "
        MainActor.assumeIsolated { model?.send(text) }
        return true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "")
        return menu
    }
}

/// Hosts the shared `NSTextStorage` in a fresh TextKit 1 stack so scrollback survives hide/show.
struct TerminalViewRepresentable: NSViewRepresentable {
    @ObservedObject var model: TerminalSessionModel

    final class Coordinator: NSObject {
        var lastFocusToken: Int?
        weak var textView: TerminalTextView?
        weak var scrollView: NSScrollView?
        var frameObserver: NSObjectProtocol?
        var resizeWork: DispatchWorkItem?

        deinit { if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) } }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let storage = model.renderer.storage
        for lm in storage.layoutManagers { storage.removeLayoutManager(lm) }
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = true
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 100_000, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = false
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)

        let tv = TerminalTextView(frame: .zero, textContainer: container)
        tv.model = model
        tv.isEditable = false
        tv.isSelectable = true
        tv.isRichText = true
        tv.drawsBackground = true
        tv.backgroundColor = TerminalPalette.background
        tv.selectedTextAttributes = [.backgroundColor: TerminalPalette.selection]
        tv.textContainerInset = NSSize(width: 10, height: 8)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.usesFindBar = true
        tv.isAutomaticLinkDetectionEnabled = false
        tv.registerForDraggedTypes([.fileURL])
        tv.setAccessibilityLabel("Terminal")

        let scroll = NSScrollView()
        scroll.drawsBackground = true
        scroll.backgroundColor = TerminalPalette.background
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = tv
        scroll.contentView.postsFrameChangedNotifications = true

        let coordinator = context.coordinator
        coordinator.textView = tv
        coordinator.scrollView = scroll
        coordinator.lastFocusToken = model.focusToken
        coordinator.frameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: scroll.contentView, queue: .main
        ) { [weak coordinator] _ in
            MainActor.assumeIsolated { coordinator.map { Self.scheduleResize($0, model: model) } }
        }
        model.didRender = { [weak coordinator] in
            guard let coordinator, let tv = coordinator.textView, let scroll = coordinator.scrollView else { return }
            Self.pinToBottomIfNeeded(tv, scroll)
        }
        DispatchQueue.main.async {
            model.setViewMounted(true)
            Self.applyResize(coordinator, model: model)
            Self.scrollToBottom(tv)
            if model.focusToken > 0 { tv.window?.makeFirstResponder(tv) }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = context.coordinator.textView else { return }
        if context.coordinator.lastFocusToken != model.focusToken {
            context.coordinator.lastFocusToken = model.focusToken
            DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        if let tv = coordinator.textView, let model = tv.model {
            MainActor.assumeIsolated {
                model.didRender = nil
                model.setFocused(false)
                model.setViewMounted(false)
            }
        }
    }

    @MainActor
    private static func scheduleResize(_ c: Coordinator, model: TerminalSessionModel) {
        c.resizeWork?.cancel()
        let work = DispatchWorkItem { [weak c] in
            guard let c else { return }
            MainActor.assumeIsolated { applyResize(c, model: model) }
        }
        c.resizeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    @MainActor
    private static func applyResize(_ c: Coordinator, model: TerminalSessionModel) {
        guard let tv = c.textView, let scroll = c.scrollView else { return }
        let font = model.renderer.font
        let charWidth = max(("M" as NSString).size(withAttributes: [.font: font]).width, 1)
        let lineHeight = max(tv.layoutManager?.defaultLineHeight(for: font) ?? 15, 1)
        let size = scroll.contentView.bounds.size
        let usableW = size.width - tv.textContainerInset.width * 2 - 4
        let usableH = size.height - tv.textContainerInset.height * 2
        guard usableW > 40, usableH > 20 else { return }
        model.resize(cols: Int(usableW / charWidth), rows: Int(usableH / lineHeight))
        pinToBottomIfNeeded(tv, scroll, force: true)
    }

    @MainActor
    private static func pinToBottomIfNeeded(_ tv: NSTextView, _ scroll: NSScrollView, force: Bool = false) {
        let clip = scroll.contentView
        let docHeight = tv.frame.height
        let atBottom = clip.bounds.maxY >= docHeight - 40
        if atBottom || force { scrollToBottom(tv) }
    }

    @MainActor
    private static func scrollToBottom(_ tv: NSTextView) {
        tv.scrollToEndOfDocument(nil)
    }
}

// MARK: - Pane

/// Terminal tool content inside the right auxiliary pane (width/header owned by `RightAuxiliaryPane`).
struct RightTerminalPane: View {
    @EnvironmentObject var session: WindowSession
    @ObservedObject var model: TerminalSessionModel

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Rectangle().fill(Theme.divider).frame(height: 1)
            ZStack(alignment: .bottom) {
                TerminalViewRepresentable(model: model)
                if !model.isRunning && model.hasStarted {
                    Button {
                        model.restart()
                    } label: {
                        Label("Restart Shell", systemImage: "arrow.clockwise")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .padding(.bottom, 14)
                }
            }
        }
        .background(Color(nsColor: TerminalPalette.background))
        .onAppear {
            session.markTerminalCreated()
            model.startIfNeeded()
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Circle().fill(model.isRunning ? Theme.success : Theme.textTertiary).frame(width: 6, height: 6)
                Image(systemName: "folder").font(.system(size: 10.5))
                Text(model.displayDirectory)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(Theme.subtleFill))
            .help(model.currentDirectory)
            Spacer(minLength: 4)
            headerButton("arrow.down.right.and.arrow.up.left.circle", help: "cd to Canvas Folder") { model.cdToWorkspace() }
                .disabled(session.activeCanvas?.workspacePath == nil)
            headerButton("eraser", help: "Clear") { model.clear() }
            headerButton("arrow.clockwise", help: "Restart Shell") { model.restart() }
            headerButton("arrow.up.forward.app", help: "Open in Terminal.app") { model.openInTerminalApp() }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(Color(nsColor: TerminalPalette.headerBackground))
    }

    private func headerButton(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
        TerminalHeaderButton(icon: icon, action: action).help(help)
    }
}

private struct TerminalHeaderButton: View {
    let icon: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isEnabled ? (hovering ? Theme.textPrimary : Theme.textSecondary) : Theme.textTertiary)
                .frame(width: 24, height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(hovering && isEnabled ? Theme.popoverHover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
