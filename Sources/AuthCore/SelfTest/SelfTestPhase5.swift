import Foundation

extension SelfTestRunner {
    static func runPhase5(_ t: Context) {
        t.begin("Phase 5 — Markdown parsing")
        let sample = """
        # Title

        Intro with **bold**, *italic*, ~~strike~~ and `inline code`.

        ## Steps
        1. First
        2. Second
           - nested a
           - nested b
             1. deep
        3. Third

        - [ ] todo
        - [x] done

        > A quote
        > continues **here**

        | Name | Count | Note |
        |:-----|------:|:----:|
        | a | 1 | x \\| y |
        | b | 22 |

        ```swift
        let x = 1
        print(x)
        ```

        ---
        Final paragraph
        line two
        """
        let blocks = MarkdownParser.parse(sample)
        t.check(blocks.first == .heading(level: 1, text: "Title"), "H1 heading")
        t.check(blocks.contains(.heading(level: 2, text: "Steps")), "H2 heading")
        if case .paragraph(let p)? = blocks.dropFirst().first {
            t.check(p.contains("`inline code`") && p.contains("**bold**"), "paragraph keeps inline syntax for the inline renderer")
        } else { t.check(false, "intro paragraph") }

        let lists = blocks.compactMap { b -> (Bool, [MDListItem])? in if case .list(let o, _, let items) = b { return (o, items) }; return nil }
        t.check(lists.count == 2, "two lists (ordered + task list)")
        if let (ordered, items) = lists.first {
            t.check(ordered && items.count == 3, "ordered list with 3 items")
            if items.count == 3, case .list(false, _, let nested)? = items[1].blocks.last {
                t.check(nested.count == 2, "nested bullet list under item 2")
                if case .list(true, _, let deep)? = nested[1].blocks.last { t.check(deep.count == 1, "third-level nested ordered list") }
                else { t.check(false, "third-level list") }
            } else { t.check(false, "nested list under item 2") }
        }
        if let (_, tasks) = lists.last { t.check(tasks.map(\.checked) == [false, true], "task list checkboxes") }

        let quote = blocks.first { if case .quote = $0 { return true }; return false }
        if case .quote(let inner)? = quote, case .paragraph(let q)? = inner.first {
            t.check(q.contains("A quote") && q.contains("continues"), "blockquote with continuation")
        } else { t.check(false, "blockquote") }

        let table = blocks.first { if case .table = $0 { return true }; return false }
        if case .table(let h, let a, let rows)? = table {
            t.check(h == ["Name", "Count", "Note"] && a == [.left, .right, .center], "table header + alignments")
            t.check(rows.count == 2 && rows[0][2] == "x | y" && rows[1].count == 3, "table rows, escaped pipes, padded short rows")
        } else { t.check(false, "table") }

        t.check(blocks.contains(.code(language: "swift", code: "let x = 1\nprint(x)", closed: true)), "fenced code with language tag")
        t.check(blocks.contains(.rule), "horizontal rule")
        t.check(blocks.last == .paragraph("Final paragraph\nline two"), "multi-line trailing paragraph")

        t.begin("Phase 5 — streaming safety")
        let partial = "Here:\n```python\ndef f():\n    return 1"
        let pb = MarkdownParser.parse(partial)
        t.check(pb.last == .code(language: "python", code: "def f():\n    return 1", closed: false), "unclosed fence renders as a live code block")
        var crashed = false
        var lastFenceState: Bool? = nil
        let chars = Array(sample)
        for n in stride(from: 0, through: chars.count, by: 3) {
            let blocksN = MarkdownParser.parse(String(chars[0..<n]))
            if blocksN.isEmpty && n > 2 { crashed = true }
            if case .code(_, _, let closed)? = blocksN.last { lastFenceState = closed }
            _ = MarkdownParser.plainPreview(String(chars[0..<n]), tail: true)
        }
        t.check(!crashed, "every streamed prefix parses (\(chars.count / 3) prefixes)")
        t.check(lastFenceState != nil, "partial prefixes produce live code blocks mid-stream")
        let weird = ["```", "|", "| a |\n|", "1.", "- ", ">", "#", "####### x", "[x]", "```\n```\n```", "* * *", "\t- tab"]
        t.check(weird.allSatisfy { _ = MarkdownParser.parse($0); return true }, "degenerate inputs never crash")

        t.begin("Phase 5 — inline rendering & previews")
        let inline = InlineMarkdown.render("Use `swift build` and **bold** [link](https://example.com)", size: 15)
        let hasCode = inline.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true && $0.backgroundColor != nil }
        let hasLink = inline.runs.contains { $0.link != nil }
        t.check(hasCode, "inline code runs get a pill background")
        t.check(hasLink, "links are preserved as links")
        t.check(String(inline.characters).contains("swift build") && !String(inline.characters).contains("**"), "inline markers consumed")
        let preview = MarkdownParser.plainPreview("## Head\n\n- **Bold** item with [a link](https://x.y)\n```\ncode\n```")
        t.check(preview == "Head Bold item with a link code", "card preview strips Markdown (\(preview))")
        let tail = MarkdownParser.plainPreview(String(repeating: "word ", count: 400), limit: 50, tail: true)
        t.check(tail.hasPrefix("…") && tail.count <= 51, "streaming preview shows the tail")

        runPhaseBRichText(t)
        runPhaseDTerminal(t)
    }

    // MARK: Phase B — syntax highlighting, inline pills, file chips, math, callouts

    static func runPhaseBRichText(_ t: Context) {
        typealias K = SyntaxHighlighter.Kind
        func kinds(_ code: String, _ lang: String) -> [String: K] {
            var out: [String: K] = [:]
            for tok in SyntaxHighlighter.tokenize(code, language: lang) {
                let key = tok.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if out[key] == nil { out[key] = tok.kind }
            }
            return out
        }

        t.begin("Phase B — syntax highlighter")
        let swift = kinds("""
        @MainActor func greet(_ name: String) -> Int {
            // say hi let return
            let s = "let x = return"
            return 0xFF + 42
        }
        """, "swift")
        t.check(swift["@MainActor"] == .attribute, "Swift: @MainActor → attribute")
        t.check(swift["func"] == .keyword && swift["let"] == .keyword && swift["return"] == .keyword, "Swift: keywords")
        t.check(swift["greet"] == .function, "Swift: function name before ( → function")
        t.check(swift["String"] == .type && swift["Int"] == .type, "Swift: types")
        t.check(swift["// say hi let return"] == .comment, "Swift: keywords inside comments stay comment-colored")
        t.check(swift["\"let x = return\""] == .string, "Swift: keywords inside strings stay string-colored")
        t.check(swift["0xFF"] == .number && swift["42"] == .number, "Swift: hex + decimal numbers")

        let py = kinds("@dataclass\ndef area(r: float) -> float:\n    \"\"\"Docstring with def\"\"\"\n    return 3.14 * r ** 2  # pi r squared\nx = None", "py")
        t.check(py["@dataclass"] == .attribute && py["def"] == .keyword && py["area"] == .function, "Python: decorator, def, function")
        t.check(py["\"\"\"Docstring with def\"\"\""] == .string, "Python: triple-quoted docstring")
        t.check(py["# pi r squared"] == .comment && py["None"] == .number && py["3.14"] == .number, "Python: # comment, None literal, float")

        let js = kinds("const total = items.map((x) => x * 2); // done\nconsole.log(`sum ${total}`, null)", "jsx")
        t.check(js["const"] == .keyword && js["map"] == .function && js["// done"] == .comment, "JavaScript: keyword, method call, comment")
        t.check(js["`sum ${total}`"] == .string && js["null"] == .number, "JavaScript: template literal + null")

        let json = kinds(#"{"name": "auth", "count": 3, "ok": true, "none": null}"#, "json")
        t.check(json["\"name\""] == .attribute && json["\"auth\""] == .string, "JSON: keys vs string values")
        t.check(json["3"] == .number && json["true"] == .number && json["null"] == .number, "JSON: numbers + literals")

        let bash = kinds("export PATH=\"$HOME/bin:$PATH\"\nif [ -f ~/.zshrc ]; then echo ${USER} # hi\nfi", "zsh")
        t.check(bash["export"] == .keyword && bash["if"] == .keyword && bash["fi"] == .keyword, "Bash: keywords")
        t.check(bash["# hi"] == .comment && bash["${USER}"] == .attribute, "Bash: comment + ${VAR}")

        let diff = SyntaxHighlighter.tokenize("--- a/x\n+++ b/x\n@@ -1 +1 @@\n-old\n+new\n same", language: "diff").map(\.kind)
        t.check(diff == [.comment, .attribute, .removed, .added, .plain], "Diff: headers, hunk, removed/added lines")

        let partial = "def f():\n    s = \"unterminated\n    /* not closed"
        let ptoks = SyntaxHighlighter.tokenize(partial, language: "python")
        t.check(ptoks.map(\.text).joined() == partial, "unclosed streaming fence: tokens reassemble the exact source")
        var streamedOK = true
        let source = "@MainActor\nfunc f() { let s = \"a\\\"b\" /* c */ return 1 }"
        for n in 0...source.count {
            let prefix = String(source.prefix(n))
            if SyntaxHighlighter.tokenize(prefix, language: "swift").map(\.text).joined() != prefix { streamedOK = false }
            _ = SyntaxHighlighter.highlight(prefix, language: "swift")
        }
        t.check(streamedOK, "every streamed prefix tokenizes losslessly (\(source.count + 1) prefixes)")
        t.check(SyntaxHighlighter.tokenize("anything", language: "brainfuck") == [.init(kind: .plain, text: "anything")], "unknown language → plain")
        t.check(SyntaxHighlighter.normalize("TSX") == "typescript" && SyntaxHighlighter.normalize("yml") == "yaml"
                && SyntaxHighlighter.displayName("py") == "Python" && SyntaxHighlighter.displayName("zsh") == "Zsh", "language aliases + display names")
        let colored = SyntaxHighlighter.highlight("let x = 1", language: "swift")
        t.check(colored.runs.count >= 3 && colored.runs.allSatisfy { $0.foregroundColor != nil }, "highlight() colors every run")

        t.begin("Phase B — inline code pills, math, file chips")
        let pill = InlineMarkdown.render("Edit `AntigravityIcon` now", size: 15)
        let pillRun = pill.runs.first { $0.inlinePresentationIntent?.contains(.code) == true }
        t.check(pillRun?.backgroundColor != nil && pillRun?.foregroundColor != nil, "inline code → tinted pill (fill + warm text)")
        if let r = pillRun {
            let txt = String(pill[r.range].characters)
            t.check(txt.hasPrefix("\u{2009}") && txt.hasSuffix("\u{2009}") && txt.contains("AntigravityIcon"), "pill has thin-space padding")
        }

        func plain(_ s: String) -> String { String(InlineMarkdown.render(s, size: 15).characters) }
        t.check(plain("Binary search is $O(\\log n)$ fast") == "Binary search is O(log n) fast", "$O(\\log n)$ → O(log n)")
        t.check(InlineMath.convert("a \\le b \\ge c \\neq d \\approx e \\times f \\to g \\rightarrow h") == "a ≤ b ≥ c ≠ d ≈ e × f → g → h",
                "relations & arrows → Unicode")
        t.check(InlineMath.convert("\\alpha + \\beta = \\omega") == "α + β = ω", "Greek letters")
        t.check(InlineMath.convert("x^2 + x_i + 2^n + a_{0}") == "x² + xᵢ + 2ⁿ + a₀", "superscripts & subscripts")
        t.check(InlineMath.convert("\\frac{n}{2}") == "n/2" && InlineMath.convert("\\sqrt{x+1}") == "√(x+1)", "\\frac and \\sqrt")
        t.check(plain("It costs $5 and $10 total") == "It costs $5 and $10 total", "currency amounts are not treated as math")
        t.check(plain("Use `$HOME` and `$x$` literally") .contains("$x$"), "dollars inside code spans are untouched")
        let mathAttr = InlineMarkdown.render("Area: $\\pi r^2$", size: 15)
        t.check(String(mathAttr.characters) == "Area: π r²" && !String(mathAttr.characters).contains("\u{E000}"), "math sentinels removed after styling")
        t.check(mathAttr.runs.contains { String(mathAttr[$0.range].characters) == "π r²" && $0.font != nil }, "math span styled (serif italic)")

        let ws = t.tempDirectory("chips")
        defer { try? FileManager.default.removeItem(at: ws) }
        let srcDir = ws.appendingPathComponent("Sources/App", isDirectory: true)
        try? FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        let themeFile = srcDir.appendingPathComponent("Theme.swift")
        try? "let x = 1".write(to: themeFile, atomically: true, encoding: .utf8)
        let wsPath = ws.path
        _ = WorkspaceFileIndex.shared.indexSync(for: wsPath)
        t.check(FileChipResolver.resolve("Sources/App/Theme.swift", workspace: wsPath)?.lastPathComponent == "Theme.swift", "relative path resolves inside the workspace")
        t.check(FileChipResolver.resolve("Theme.swift", workspace: wsPath) != nil, "bare file name found by the workspace index")
        t.check(FileChipResolver.resolve("Theme.swift:42", workspace: wsPath) != nil, "`file:line` resolves")
        t.check(FileChipResolver.resolve("Missing.swift", workspace: wsPath) == nil, "non-existent file → no chip")
        t.check(FileChipResolver.resolve("notes.unknownext", workspace: wsPath) == nil, "unknown extension → no chip")
        t.check(FileChipResolver.resolve("https://example.com/a.swift", workspace: wsPath) == nil, "web URLs are not file chips")
        t.check(FileChipResolver.resolve("file:///tmp/anything.swift", workspace: nil)?.isFileURL == true, "file:// links are always chips")
        let chipText = InlineMarkdown.render("Open `Theme.swift` or [the theme](Sources/App/Theme.swift), see Theme.swift:7.", size: 15, workspace: wsPath)
        let chips = chipText.runs.filter { $0.link?.isFileURL == true }
        t.check(chips.count == 3, "code span, relative link and bare `name:line` become file chips (\(chips.count))")
        t.check(chips.allSatisfy { $0.foregroundColor != nil }, "file chips are tinted")
        t.check(String(chipText.characters).contains("Theme.swift:7"), "chip keeps the :line suffix in its label")
        let noWs = InlineMarkdown.render("Open `Theme.swift`", size: 15, workspace: nil)
        t.check(!noWs.runs.contains { $0.link != nil }, "without a workspace, bare names stay code pills")

        t.begin("Phase B — callouts")
        let callouts = MarkdownParser.parse("> [!NOTE]\n> Remember **this**.\n\n> [!WARNING] Careful\n> Data loss.\n\n> plain quote")
        if callouts.count == 3, case .callout(.note, let noteBody) = callouts[0], case .callout(.warning, let warnBody) = callouts[1], case .quote = callouts[2] {
            t.check(noteBody == [.paragraph("Remember **this**.")], "[!NOTE] → note callout with nested Markdown")
            t.check(warnBody.first == .paragraph("**Careful**") && warnBody.count == 2, "[!WARNING] with inline title")
            t.check(true, "plain blockquote stays a quote")
        } else {
            t.check(false, "callouts parsed: \(callouts)")
        }
        let allKinds = CalloutKind.allCases.allSatisfy { k in
            if case .callout(let parsed, _)? = MarkdownParser.parse("> [!\(k.rawValue.uppercased())]\n> x").first { return parsed == k }
            return false
        }
        t.check(allKinds, "NOTE / TIP / IMPORTANT / WARNING / CAUTION all recognized")
        t.check(MarkdownParser.plainPreview("> [!TIP]\n> Use tidy") == "Tip: Use tidy", "card preview reads callouts naturally")
    }
}
