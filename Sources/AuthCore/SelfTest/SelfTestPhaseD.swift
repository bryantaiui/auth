import AppKit
import Foundation

extension SelfTestRunner {
    // MARK: Phase D — terminal emulator, PTY, key mapping, command palette

    static func runPhaseDTerminal(_ t: Context) {
        runTerminalScreenTests(t)
        runTerminalRendererTests(t)
        runTerminalKeyTests(t)
        runPTYTests(t)
        runPaletteTests(t)
    }

    private static func screen(_ cols: Int = 40, _ rows: Int = 6, scrollback: Int = 100, _ input: String = "") -> TerminalScreen {
        let s = TerminalScreen(cols: cols, rows: rows, scrollback: scrollback)
        if !input.isEmpty { s.feed(input) }
        return s
    }

    static func runTerminalScreenTests(_ t: Context) {
        t.begin("Phase D — ANSI screen model")
        let esc = "\u{1B}"

        var s = screen(40, 6, "hello\r\nworld")
        t.check(s.screenLine(0).count == 5 && TerminalScreen.plainText(s.screenLine(0)) == "hello"
                && TerminalScreen.plainText(s.screenLine(1)) == "world", "CR LF moves to the next line")
        t.check(s.cursorRow == 1 && s.cursorCol == 5, "cursor follows printed text")

        s = screen(40, 6, "\(esc)[1;31mred\(esc)[0m plain")
        let l0 = s.screenLine(0)
        t.check(l0[0].style.bold && l0[0].style.fg == .indexed(1), "SGR 1;31 → bold red")
        t.check(l0[4].style == .plain, "SGR 0 resets the style")

        s = screen(40, 6, "\(esc)[38;5;208mX\(esc)[48;2;10;20;30mY\(esc)[38:2::1:2:3mZ\(esc)[94mB")
        let l1 = s.screenLine(0)
        t.check(l1[0].style.fg == .indexed(208), "SGR 38;5;n → 256-colour")
        t.check(l1[1].style.bg == .rgb(10, 20, 30), "SGR 48;2;r;g;b → truecolor background")
        t.check(l1[2].style.fg == .rgb(1, 2, 3), "SGR 38:2::r:g:b colon form")
        t.check(l1[3].style.fg == .indexed(12), "SGR 94 → bright blue")

        s = screen(40, 6, "\(esc)[7minv\(esc)[27m\(esc)[2mdim\(esc)[22m\(esc)[4mu\(esc)[24m")
        let l2 = s.screenLine(0)
        t.check(l2[0].style.inverse && !l2[3].style.inverse && l2[3].style.dim && l2[6].style.underline,
                "inverse / dim / underline toggles")

        t.check(TerminalScreen.plainText(screen(40, 6, "abcdef\rXY").screenLine(0)) == "XYcdef", "\\r returns to column 0 and overwrites")
        t.check(TerminalScreen.plainText(screen(40, 6, "abc\u{08}\u{08}Z").screenLine(0)) == "aZc", "backspace moves left")
        t.check(TerminalScreen.plainText(screen(40, 6, "abcdef\r\(esc)[2C\(esc)[K").screenLine(0)) == "ab", "CSI C + CSI K erase to end of line")
        t.check(TerminalScreen.plainText(screen(40, 6, "abcdef\(esc)[3D\(esc)[1K").screenLine(0)) == "    ef", "CSI 1K erases to the cursor")
        s = screen(40, 6, "one\r\ntwo\r\nthree\(esc)[2J")
        t.check(s.screenText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "CSI 2J clears the screen")
        s = screen(40, 6, "one\r\ntwo\r\nthree\(esc)[2;1H\(esc)[J")
        t.check(TerminalScreen.plainText(s.screenLine(0)) == "one" && TerminalScreen.plainText(s.screenLine(1)).isEmpty
                && TerminalScreen.plainText(s.screenLine(2)).isEmpty, "CSI J erases from the cursor down")
        t.check(TerminalScreen.plainText(screen(40, 6, "abcdef\r\(esc)[2P").screenLine(0)) == "cdef", "CSI P deletes characters")
        t.check(TerminalScreen.plainText(screen(40, 6, "abc\r\(esc)[2@").screenLine(0)) == "  abc", "CSI @ inserts blanks")
        t.check(TerminalScreen.plainText(screen(40, 6, "abcdef\r\(esc)[3X").screenLine(0)) == "   def", "CSI X erases characters in place")
        t.check(TerminalScreen.plainText(screen(40, 6, "a\tb").screenLine(0)) == "a       b", "tab stops every 8 columns")

        // Autowrap with deferred wrap (the zsh PROMPT_EOL_MARK trick must not add a line).
        s = screen(10, 4, "0123456789AB")
        t.check(TerminalScreen.plainText(s.screenLine(0)) == "0123456789" && TerminalScreen.plainText(s.screenLine(1)) == "AB",
                "long lines wrap at the right margin")
        s = screen(10, 4, "%" + String(repeating: " ", count: 9) + "\r$ ")
        t.check(s.cursorRow == 0 && TerminalScreen.plainText(s.screenLine(0)) == "$" && s.cursorCol == 2,
                "deferred wrap: filling the last column then CR stays on the same line")

        s = screen(40, 6, "\(esc)[5;3H")
        t.check(s.cursorRow == 4 && s.cursorCol == 2, "CSI H positions the cursor (1-based)")
        s.feed("\(esc)[6n")
        t.check(String(decoding: s.takeReply(), as: UTF8.self) == "\(esc)[5;3R", "DSR 6 reports the cursor position")
        s.feed("\(esc)7\(esc)[1;1H\(esc)8")
        t.check(s.cursorRow == 4 && s.cursorCol == 2, "ESC 7 / ESC 8 save and restore the cursor")

        s = screen(20, 3, scrollback: 100, "1\r\n2\r\n3\r\n4\r\n5")
        t.check(s.frozenLineCount == 2 && s.screenText == "3\n4\n5", "lines scrolled off the top become scrollback")
        s = screen(20, 3, scrollback: 10)
        for i in 0..<100 { s.feed("line \(i)\r\n") }
        t.check(s.frozenLineCount <= 10 && s.frozenLineCount > 0, "scrollback is capped (\(s.frozenLineCount) ≤ 10)")
        t.check(s.allText.hasSuffix("line 99"), "newest output survives scrollback trimming")

        s = screen(20, 5, "top\r\n\(esc)[2;4r\(esc)[4;1Hx\n\ny")
        t.check(s.frozenLineCount == 0 && TerminalScreen.plainText(s.screenLine(0)) == "top", "scroll region (DECSTBM) keeps lines outside the region")

        s = screen(20, 4, "main text\(esc)[?1049halt screen\(esc)[?1049l")
        t.check(s.screenText.contains("main text") && !s.allText.contains("alt screen") && !s.usingAlternateScreen,
                "alternate screen (1049) restores the main screen")
        s = screen(20, 4, "\(esc)[?2004h\(esc)[?1h\(esc)[?25l")
        t.check(s.bracketedPaste && s.applicationCursorKeys && !s.cursorVisible, "DEC private modes 2004 / 1 / 25")
        s.feed("\(esc)]0;my title\u{07}after")
        t.check(s.title == "my title" && TerminalScreen.plainText(s.screenLine(0)) == "after", "OSC title is parsed and not printed")

        s = screen(20, 4, "中a")
        let wide = s.screenLine(0)
        t.check(wide.count == 3 && wide[0].text == "中" && wide[1].text.isEmpty && wide[2].text == "a" && s.cursorCol == 3,
                "wide glyphs take two columns")
        s = screen(20, 4)
        let bytes = Array("é✓".utf8)
        s.feed(Data(bytes[0..<1])); s.feed(Data(bytes[1..<3])); s.feed(Data(bytes[3...]))
        t.check(TerminalScreen.plainText(s.screenLine(0)) == "é✓", "UTF-8 split across reads is reassembled")
        s = screen(20, 4, "e\u{301}x")
        t.check(s.screenLine(0).count == 2 && s.screenLine(0)[0].text == "e\u{301}", "combining marks attach to the previous cell")

        s = screen(20, 4, "a\r\nb\r\nc\r\nd\r\ne")
        s.resize(cols: 30, rows: 6)
        t.check(s.rows == 6 && s.cols == 30 && TerminalScreen.plainText(s.screenLine(s.cursorRow)) == "e", "resize keeps the cursor line")
        s.resize(cols: 12, rows: 2)
        t.check(s.rows == 2 && TerminalScreen.plainText(s.screenLine(s.cursorRow)) == "e" && s.allText.hasPrefix("a"),
                "shrinking pushes lines into scrollback")
        s.clearAll()
        t.check(s.allText.isEmpty && s.cursorRow == 0 && s.cursorCol == 0, "clearAll empties scrollback and screen")
        s = screen(20, 4, "\(esc)[999;999H\(esc)[999A\(esc)[0;0Hok\(esc)[?999h\(esc)[38;5m\(esc)[38;2m")
        t.check(TerminalScreen.plainText(s.screenLine(0)) == "ok", "malformed / out-of-range sequences are clamped safely")
    }

    static func runTerminalRendererTests(_ t: Context) {
        t.begin("Phase D — terminal renderer (incremental NSTextStorage)")
        DispatchQueue.main.sync {
            MainActor.assumeIsolated {
                let s = TerminalScreen(cols: 30, rows: 3, scrollback: 100)
                let r = TerminalRenderer()
                s.feed("\u{1B}[31mred\u{1B}[0m ok\r\n$ ")
                r.render(s, cursorShown: true)
                t.check(r.storage.string == "red ok\n$  ", "live screen renders with a trailing cursor cell")
                let red = r.storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
                t.check(red === TerminalPalette.ansi[1], "SGR colours map to the palette")
                let cursorBg = r.storage.attribute(.backgroundColor, at: r.storage.length - 1, effectiveRange: nil) as? NSColor
                t.check(cursorBg != nil, "cursor drawn as an inverse cell")
                for i in 1...5 { s.feed("\r\nline\(i)") }
                r.render(s, cursorShown: false)
                t.check(r.storage.string == "red ok\n$\nline1\nline2\nline3\nline4\nline5", "scrollback appended incrementally")
                let before = r.storage.string
                t.check(!r.render(s, cursorShown: false) && r.storage.string == before, "no-op render leaves storage untouched")
                s.feed("\u{1B}[3J")
                r.render(s, cursorShown: false)
                t.check(r.storage.string == "line3\nline4\nline5", "erase-scrollback triggers a rebuild")
            }
        }
    }

    static func runTerminalKeyTests(_ t: Context) {
        t.begin("Phase D — key → byte mapping")
        DispatchQueue.main.sync {
            MainActor.assumeIsolated {
                func key(_ code: UInt16, _ chars: String, _ raw: String? = nil, _ mods: NSEvent.ModifierFlags = []) -> NSEvent? {
                    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0,
                                     context: nil, characters: chars, charactersIgnoringModifiers: raw ?? chars,
                                     isARepeat: false, keyCode: code)
                }
                func bytes(_ e: NSEvent?, app: Bool = false) -> [UInt8]? { e.flatMap { TerminalTextView.bytes(for: $0, applicationCursor: app) } }
                t.check(bytes(key(36, "\r")) == [0x0D], "Return → CR")
                t.check(bytes(key(51, "\u{7F}")) == [0x7F], "Backspace → DEL")
                t.check(bytes(key(8, "\u{03}", "c", .control)) == [0x03], "⌃C → ETX (interrupt)")
                t.check(bytes(key(2, "\u{04}", "d", .control)) == [0x04], "⌃D → EOT")
                t.check(bytes(key(126, "\u{F700}")) == Array("\u{1B}[A".utf8), "↑ → ESC [ A")
                t.check(bytes(key(126, "\u{F700}"), app: true) == Array("\u{1B}OA".utf8), "↑ in application-cursor mode → ESC O A")
                t.check(bytes(key(123, "\u{F702}", nil, .option)) == Array("\u{1B}b".utf8), "⌥← → ESC b (word left)")
                t.check(bytes(key(48, "\t")) == [0x09] && bytes(key(48, "\u{19}", "\t", .shift)) == Array("\u{1B}[Z".utf8), "Tab / ⇧Tab")
                t.check(bytes(key(117, "\u{F728}")) == Array("\u{1B}[3~".utf8), "Forward delete → ESC [ 3 ~")
                t.check(bytes(key(0, "å", "a", .option)) == Array("å".utf8), "⌥ letters type composed characters")
                t.check(bytes(key(0, "a")) == [0x61], "printable keys pass through")
            }
        }
    }

    static func runPTYTests(_ t: Context) {
        t.begin("Phase D — PTY shell (forkpty /bin/zsh)")
        let env = TerminalSessionModel.shellEnvironment()
        t.check(env["TERM"] == "xterm-256color" && env["COLORTERM"] == "truecolor" && env["PATH"]?.isEmpty == false,
                "shell environment = agentEnvironment + TERM / COLORTERM")
        t.check(env["CLAUDECODE"] == nil, "nested-session markers are stripped like for agents")

        let engine = TerminalEngine(cols: 80, rows: 24)
        let dir = t.tempDirectory("pty")
        defer { try? FileManager.default.removeItem(at: dir) }
        let session: LocalPTYSession
        do {
            session = try LocalPTYSession(executable: "/bin/zsh", arguments: ["-f"], environment: env,
                                          workingDirectory: dir.path, cols: 80, rows: 24)
        } catch {
            t.check(false, "spawn /bin/zsh -f: \(error)")
            return
        }
        engine.attach(session)
        func waitFor(_ needle: String, _ timeout: Double = 6) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if engine.withScreen({ $0.allText.contains(needle) }) { return true }
                usleep(20_000)
            }
            return false
        }
        session.write("echo auth_pty_$((40+2))\r")
        t.check(waitFor("auth_pty_42"), "shell evaluates input and output reaches the screen")
        session.write("echo term=$TERM\r")
        t.check(waitFor("term=xterm-256color"), "TERM is xterm-256color inside the shell")
        session.write("echo \"cwd=$(basename $PWD)\"\r")
        t.check(waitFor("cwd=" + dir.lastPathComponent), "shell starts in the requested directory")
        let cwd = TerminalSessionModel.workingDirectory(of: session.pid)
        t.check(cwd?.hasSuffix(dir.lastPathComponent) == true, "live cwd readable via proc_pidinfo")

        session.resize(cols: 100, rows: 30)
        engine.withScreen { $0.resize(cols: 100, rows: 30) }
        session.write("stty size\r")
        t.check(waitFor("30 100"), "TIOCSWINSZ resize is visible to the shell (stty size)")

        session.write("sleep 30; echo still_$((6*7))\r")
        usleep(300_000)
        session.write([0x03])
        usleep(300_000) // ISIG flushes pending input when ⌃C arrives; type the next line afterwards
        session.write("echo after_$((6*7))\r")
        t.check(waitFor("after_42", 4) && !engine.withScreen({ $0.allText.contains("still_42") }),
                "⌃C interrupts the foreground job")

        session.write("sleep 300 &\r")
        usleep(400_000)
        let tree = ProcessTree.descendants(of: session.pid)
        t.check(!tree.isEmpty, "background job is a descendant of the shell")
        let start = Date()
        session.terminate(wait: true)
        let elapsed = Date().timeIntervalSince(start)
        t.check(!ProcessTree.isAlive(session.pid), "shell is gone after terminate")
        t.check(tree.allSatisfy { !ProcessTree.isAlive($0) }, "every descendant is gone after terminate")
        t.check(elapsed < 2.5, String(format: "terminate is bounded (%.2fs)", elapsed))
        session.write("echo late\r") // must be a harmless no-op after close
        t.check(!session.isRunning, "session reports not running")

        // Clean exit: status is reported.
        let exitBox = ExitBox()
        if let s2 = try? LocalPTYSession(executable: "/bin/zsh", arguments: ["-f"], environment: env,
                                         workingDirectory: NSHomeDirectory(), cols: 80, rows: 24) {
            s2.onExit = { status in exitBox.set(status) }
            s2.onOutput = { _ in }
            s2.start()
            s2.write("exit 3\r")
            let deadline = Date().addingTimeInterval(5)
            while exitBox.get() == nil && Date() < deadline { usleep(20_000) }
            let status = exitBox.get()
            t.check(status.map { ($0 >> 8) & 0xFF } == 3, "exit status is reaped and reported (exit 3)")
            t.check(!ProcessTree.isAlive(s2.pid), "exited shell is reaped (no zombie)")
            s2.terminate(wait: true)
        } else {
            t.check(false, "spawn second shell")
        }
    }

    private final class ExitBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int32?
        func set(_ v: Int32) { lock.lock(); value = v; lock.unlock() }
        func get() -> Int32? { lock.lock(); defer { lock.unlock() }; return value }
    }

    static func runPaletteTests(_ t: Context) {
        t.begin("Phase D — command palette fuzzy search")
        t.check(FuzzyMatcher.score("xyz", "Toggle Terminal") == nil, "non-subsequence does not match")
        t.check(FuzzyMatcher.score("tt", "Toggle Terminal") != nil, "initials match")
        let term = FuzzyMatcher.score("term", "Show Terminal") ?? -1
        let scattered = FuzzyMatcher.score("term", "Reset Selected Card Width Immediately") ?? -1
        t.check(term > scattered, "contiguous word match outranks a scattered one")
        let prefix = FuzzyMatcher.score("fit", "Fit All") ?? -1
        let inner = FuzzyMatcher.score("fit", "Outfit Settings") ?? -1
        t.check(prefix > inner, "prefix match outranks a mid-word match")
        let wordStart = FuzzyMatcher.score("fa", "Fit All") ?? -1
        let midWord = FuzzyMatcher.score("fa", "Default") ?? -1
        t.check(wordStart > midWord, "word-start initials outrank mid-word letters")
        t.check(FuzzyMatcher.score("", "Anything") == 0, "empty query matches everything")
        t.check(FuzzyMatcher.score("TIDY", "Tidy Tree") != nil, "case-insensitive")

        DispatchQueue.main.sync {
            MainActor.assumeIsolated {
                let model = CommandPaletteModel(controller: nil)
                t.check(model.buildCommands(scope: .all).isEmpty, "palette without a controller is empty (no crash)")
                let cmd = PaletteCommand(id: "x", title: "Reset Selected Card Width", group: .canvas, keywords: "resize default 360") {}
                t.check(FuzzyMatcher.score("resize", command: cmd) != nil, "keywords are searchable")
                t.check((FuzzyMatcher.score("reset", command: cmd) ?? 0) > (FuzzyMatcher.score("resize", command: cmd) ?? 0),
                        "title matches outrank keyword matches")
            }
        }
    }
}
