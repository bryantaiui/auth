import Foundation

enum MDAlign: Equatable { case left, center, right }

struct MDListItem: Equatable {
    var blocks: [MDBlock]
    var checked: Bool?
}

/// GitHub-style admonitions: `> [!NOTE]`, `> [!TIP]`, `> [!IMPORTANT]`, `> [!WARNING]`, `> [!CAUTION]`.
enum CalloutKind: String, Equatable, CaseIterable, Sendable {
    case note, tip, important, warning, caution

    var label: String { rawValue.uppercased() }
    var icon: String {
        switch self {
        case .note: return "info.circle.fill"
        case .tip: return "lightbulb.fill"
        case .important: return "exclamationmark.bubble.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .caution: return "exclamationmark.octagon.fill"
        }
    }

    /// `[!NOTE] optional title` → (.note, "optional title")
    static func parseMarker(_ line: String) -> (CalloutKind, String)? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("[!"), let close = t.firstIndex(of: "]") else { return nil }
        let name = t[t.index(t.startIndex, offsetBy: 2)..<close].lowercased()
        guard let kind = CalloutKind(rawValue: name) else { return nil }
        return (kind, String(t[t.index(after: close)...]).trimmingCharacters(in: .whitespaces))
    }
}

indirect enum MDBlock: Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case mathBlock(String)
    case code(language: String?, code: String, closed: Bool)
    case quote([MDBlock])
    case callout(kind: CalloutKind, blocks: [MDBlock])
    case list(ordered: Bool, start: Int, items: [MDListItem])
    case table(header: [String], alignments: [MDAlign], rows: [[String]])
    case rule
}

/// Pure-Swift block-level Markdown parser (CommonMark-ish, tuned for LLM output).
/// Inline syntax is left in the text and rendered later via `AttributedString(markdown:)`.
/// Safe on partial streaming input: an unclosed fence becomes a live code block (`closed: false`).
enum MarkdownParser {
    static func parse(_ text: String) -> [MDBlock] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        return parseLines(lines.map(expandTabs))
    }

    static func expandTabs(_ s: String) -> String {
        guard s.contains("\t") else { return s }
        var out = ""
        var col = 0
        for ch in s {
            if ch == "\t" {
                let n = 4 - (col % 4)
                out += String(repeating: " ", count: n); col += n
            } else {
                out.append(ch); col += 1
            }
        }
        return out
    }

    static func indent(_ s: String) -> Int { s.prefix { $0 == " " }.count }
    static func isBlank(_ s: String) -> Bool { s.allSatisfy { $0 == " " } }

    // MARK: Block starts

    static func fence(_ line: String) -> (char: Character, count: Int, info: String)? {
        guard indent(line) <= 3 else { return nil }
        let t = line.drop { $0 == " " }
        guard let c = t.first, c == "`" || c == "~" else { return nil }
        let run = t.prefix { $0 == c }.count
        guard run >= 3 else { return nil }
        let info = t.dropFirst(run).trimmingCharacters(in: .whitespaces)
        if c == "`" && info.contains("`") { return nil }
        return (c, run, info)
    }

    static func heading(_ line: String) -> (Int, String)? {
        guard indent(line) <= 3 else { return nil }
        let t = line.drop { $0 == " " }
        let hashes = t.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let rest = t.dropFirst(hashes)
        guard rest.isEmpty || rest.first == " " else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        // Strip optional closing #'s
        while text.hasSuffix("#") { text.removeLast() }
        return (hashes, text.trimmingCharacters(in: .whitespaces))
    }

    static func isRule(_ line: String) -> Bool {
        guard indent(line) <= 3 else { return false }
        let t = line.filter { $0 != " " }
        guard t.count >= 3, let c = t.first, c == "-" || c == "*" || c == "_" else { return false }
        return t.allSatisfy { $0 == c }
    }

    static func listMarker(_ line: String) -> (indent: Int, ordered: Bool, start: Int, contentColumn: Int, content: String)? {
        let ind = indent(line)
        let t = Array(line.dropFirst(ind))
        guard !t.isEmpty else { return nil }
        var markerLen = 0
        var ordered = false
        var start = 1
        if t[0] == "-" || t[0] == "*" || t[0] == "+" {
            markerLen = 1
        } else {
            let digits = t.prefix { $0.isASCII && $0.isNumber }
            guard (1...9).contains(digits.count), digits.count < t.count, t[digits.count] == "." || t[digits.count] == ")" else { return nil }
            markerLen = digits.count + 1
            ordered = true
            start = Int(String(digits)) ?? 1
        }
        if markerLen == t.count { return (ind, ordered, start, ind + markerLen + 1, "") } // bare marker
        guard t[markerLen] == " " else { return nil }
        let spaces = min(4, t.dropFirst(markerLen).prefix { $0 == " " }.count)
        let col = ind + markerLen + spaces
        return (ind, ordered, start, col, String(t.dropFirst(markerLen + spaces)))
    }

    static func isQuote(_ line: String) -> Bool {
        indent(line) <= 3 && line.drop { $0 == " " }.first == ">"
    }

    static func splitRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") && !s.hasSuffix("\\|") { s.removeLast() }
        var cells: [String] = []
        var cur = ""
        var prev: Character = " "
        var inCode = false
        for ch in s {
            if ch == "`" { inCode.toggle() }
            if ch == "|" && prev != "\\" && !inCode {
                cells.append(cur.trimmingCharacters(in: .whitespaces)); cur = ""
            } else {
                cur.append(ch)
            }
            prev = ch
        }
        cells.append(cur.trimmingCharacters(in: .whitespaces))
        return cells.map { $0.replacingOccurrences(of: "\\|", with: "|") }
    }

    static func delimiterAlignments(_ line: String) -> [MDAlign]? {
        guard line.contains("-") else { return nil }
        let cells = splitRow(line)
        var aligns: [MDAlign] = []
        for c in cells {
            let t = c.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty, t.allSatisfy({ $0 == "-" || $0 == ":" }), t.contains("-") else { return nil }
            let l = t.hasPrefix(":"), r = t.hasSuffix(":")
            aligns.append(l && r ? .center : (r ? .right : .left))
        }
        return aligns
    }

    static func startsBlock(_ line: String) -> Bool {
        fence(line) != nil || heading(line) != nil || isRule(line) || isQuote(line)
            || listMarker(line) != nil || mathFenceStart(line) != nil
    }

    /// Detects `$$`, `\[`, or standalone `\begin{env}` math block starts.
    static func mathFenceStart(_ line: String) -> String? {
        guard indent(line) <= 3 else { return nil }
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("$$") { return "$$" }
        if t.hasPrefix("\\[") { return "\\[" }
        let envs = ["aligned", "align*", "align", "equation*", "equation", "cases", "pmatrix", "bmatrix", "vmatrix", "gathered"]
        for env in envs {
            if t.hasPrefix("\\begin{\(env)}") { return "\\end{\(env)}" }
        }
        return nil
    }

    // MARK: Block parsing

    static func parseLines(_ lines: [String]) -> [MDBlock] {
        var blocks: [MDBlock] = []
        var para: [String] = []
        var i = 0

        func flushPara() {
            if !para.isEmpty {
                blocks.append(.paragraph(para.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")))
                para.removeAll()
            }
        }

        while i < lines.count {
            let line = lines[i]
            if isBlank(line) { flushPara(); i += 1; continue }

            if let f = fence(line) {
                flushPara()
                var code: [String] = []
                var closed = false
                let fenceIndent = indent(line)
                i += 1
                while i < lines.count {
                    let l = lines[i]
                    if let close = fence(l), close.char == f.char, close.count >= f.count, close.info.isEmpty {
                        closed = true; i += 1; break
                    }
                    code.append(String(l.dropFirst(min(fenceIndent, indent(l)))))
                    i += 1
                }
                let lang = f.info.split(separator: " ").first.map(String.init)
                blocks.append(.code(language: lang?.isEmpty == false ? lang : nil, code: code.joined(separator: "\n"), closed: closed))
                continue
            }

            if let opener = mathFenceStart(line) {
                flushPara()
                let t = line.trimmingCharacters(in: .whitespaces)
                if opener == "$$" {
                    let afterOpen = String(t.dropFirst(2))
                    if let closeRange = afterOpen.range(of: "$$"), afterOpen[closeRange.upperBound...].trimmingCharacters(in: .whitespaces).isEmpty {
                        blocks.append(.mathBlock(String(afterOpen[..<closeRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)))
                        i += 1
                        continue
                    }
                    var body: [String] = []
                    if !afterOpen.trimmingCharacters(in: .whitespaces).isEmpty { body.append(afterOpen) }
                    i += 1
                    while i < lines.count {
                        let lt = lines[i].trimmingCharacters(in: .whitespaces)
                        if lt == "$$" { i += 1; break }
                        if lt.hasSuffix("$$") {
                            let part = String(lt.dropLast(2))
                            if !part.isEmpty { body.append(part) }
                            i += 1
                            break
                        }
                        body.append(lines[i])
                        i += 1
                    }
                    let tex = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !tex.isEmpty { blocks.append(.mathBlock(tex)) }
                    continue
                } else if opener == "\\[" {
                    let afterOpen = String(t.dropFirst(2))
                    if let closeRange = afterOpen.range(of: "\\]"), afterOpen[closeRange.upperBound...].trimmingCharacters(in: .whitespaces).isEmpty {
                        blocks.append(.mathBlock(String(afterOpen[..<closeRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)))
                        i += 1
                        continue
                    }
                    var body: [String] = []
                    if !afterOpen.trimmingCharacters(in: .whitespaces).isEmpty { body.append(afterOpen) }
                    i += 1
                    while i < lines.count {
                        let lt = lines[i].trimmingCharacters(in: .whitespaces)
                        if lt == "\\]" { i += 1; break }
                        if lt.hasSuffix("\\]") {
                            let part = String(lt.dropLast(2))
                            if !part.isEmpty { body.append(part) }
                            i += 1
                            break
                        }
                        body.append(lines[i])
                        i += 1
                    }
                    let tex = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !tex.isEmpty { blocks.append(.mathBlock(tex)) }
                    continue
                } else {
                    // \begin{env} ... \end{env}
                    let endToken = opener
                    if t.contains(endToken) {
                        blocks.append(.mathBlock(t))
                        i += 1
                        continue
                    }
                    var body: [String] = [t]
                    i += 1
                    while i < lines.count {
                        let lt = lines[i].trimmingCharacters(in: .whitespaces)
                        body.append(lt)
                        i += 1
                        if lt.contains(endToken) { break }
                    }
                    blocks.append(.mathBlock(body.joined(separator: "\n")))
                    continue
                }
            }

            if let (level, text) = heading(line) { flushPara(); blocks.append(.heading(level: level, text: text)); i += 1; continue }

            // Setext headings (only directly under a paragraph line).
            if !para.isEmpty, indent(line) <= 3 {
                let t = line.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty, t.allSatisfy({ $0 == "=" }) {
                    let text = para.joined(separator: " "); para.removeAll()
                    blocks.append(.heading(level: 1, text: text)); i += 1; continue
                }
                if t.count >= 2, t.allSatisfy({ $0 == "-" }) {
                    let text = para.joined(separator: " "); para.removeAll()
                    blocks.append(.heading(level: 2, text: text)); i += 1; continue
                }
            }

            if isRule(line) { flushPara(); blocks.append(.rule); i += 1; continue }

            if isQuote(line) {
                flushPara()
                var inner: [String] = []
                while i < lines.count, !isBlank(lines[i]) {
                    let l = lines[i]
                    if isQuote(l) {
                        var rest = l.drop { $0 == " " }.dropFirst()
                        if rest.first == " " { rest = rest.dropFirst() }
                        inner.append(String(rest))
                    } else if !startsBlock(l), !inner.isEmpty {
                        inner.append(l) // lazy continuation
                    } else { break }
                    i += 1
                }
                if let first = inner.first, let (kind, title) = CalloutKind.parseMarker(first) {
                    var body = Array(inner.dropFirst())
                    if !title.isEmpty { body.insert(contentsOf: ["**\(title)**", ""], at: 0) }
                    blocks.append(.callout(kind: kind, blocks: parseLines(body)))
                } else {
                    blocks.append(.quote(parseLines(inner)))
                }
                continue
            }

            if line.contains("|"), i + 1 < lines.count, let aligns = delimiterAlignments(lines[i + 1]) {
                let header = splitRow(line)
                if header.count == aligns.count || header.count > 1 {
                    flushPara()
                    var rows: [[String]] = []
                    i += 2
                    while i < lines.count, !isBlank(lines[i]), lines[i].contains("|") {
                        var row = splitRow(lines[i])
                        if row.count < header.count { row += Array(repeating: "", count: header.count - row.count) }
                        rows.append(Array(row.prefix(header.count)))
                        i += 1
                    }
                    var a = aligns
                    if a.count < header.count { a += Array(repeating: .left, count: header.count - a.count) }
                    blocks.append(.table(header: header, alignments: Array(a.prefix(header.count)), rows: rows))
                    continue
                }
            }

            if let m = listMarker(line), para.isEmpty || (!m.content.isEmpty && (!m.ordered || m.start == 1)) {
                flushPara()
                let (block, next) = parseList(lines, from: i, first: m)
                blocks.append(block)
                i = next
                continue
            }

            para.append(line)
            i += 1
        }
        flushPara()
        return blocks
    }

    static func parseList(_ lines: [String], from start: Int,
                          first: (indent: Int, ordered: Bool, start: Int, contentColumn: Int, content: String)) -> (MDBlock, Int) {
        var items: [MDListItem] = []
        var current: [String] = []
        var contentColumn = first.contentColumn
        var i = start
        var lastWasBlank = false

        func closeItem() {
            var text = current
            while let l = text.last, isBlank(l) { text.removeLast() }
            var checked: Bool? = nil
            if let firstLine = text.first {
                let lower = firstLine.lowercased()
                if lower.hasPrefix("[ ] ") || lower == "[ ]" { checked = false; text[0] = String(firstLine.dropFirst(min(4, firstLine.count))) }
                else if lower.hasPrefix("[x] ") || lower == "[x]" { checked = true; text[0] = String(firstLine.dropFirst(min(4, firstLine.count))) }
            }
            items.append(MDListItem(blocks: parseLines(text), checked: checked))
            current = []
        }

        // first item
        current.append(first.content)
        i += 1
        while i < lines.count {
            let line = lines[i]
            if isBlank(line) {
                // Continue only if the next non-blank line still belongs to this list.
                var j = i + 1
                while j < lines.count, isBlank(lines[j]) { j += 1 }
                guard j < lines.count else { break }
                let next = lines[j]
                let nextIndent = indent(next)
                if nextIndent > first.indent {
                    current.append(""); i += 1; lastWasBlank = true; continue
                }
                if let m = listMarker(next), m.ordered == first.ordered, m.indent <= first.indent + 1 {
                    current.append(""); i += 1; lastWasBlank = true; continue
                }
                break
            }
            let ind = indent(line)
            if let m = listMarker(line), ind <= first.indent + 1, ind < contentColumn {
                if m.ordered != first.ordered { break } // a different list type starts
                closeItem()
                current.append(m.content)
                contentColumn = m.contentColumn
                i += 1; lastWasBlank = false
                continue
            }
            if ind > first.indent {
                current.append(String(line.dropFirst(min(ind, contentColumn))))
                i += 1; lastWasBlank = false
                continue
            }
            // Lazy paragraph continuation.
            if !lastWasBlank, !startsBlock(line), !(line.contains("|") && i + 1 < lines.count && delimiterAlignments(lines[i + 1]) != nil) {
                current.append(line.trimmingCharacters(in: .whitespaces))
                i += 1
                continue
            }
            break
        }
        closeItem()
        return (.list(ordered: first.ordered, start: first.start, items: items), i)
    }

    // MARK: Plain-text preview (cards)

    /// Stripped, single-spaced preview. `tail` keeps the end (for live streaming).
    static func plainPreview(_ markdown: String, limit: Int = 320, tail: Bool = false) -> String {
        let window = tail ? String(markdown.suffix(limit * 4)) : String(markdown.prefix(limit * 4))
        var out: [String] = []
        var inFence = false
        for raw in window.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") { inFence.toggle(); continue }
            if line.isEmpty || isRule(line) { continue }
            var l = line
            if !inFence {
                while l.hasPrefix("#") || l.hasPrefix(">") { l = String(l.dropFirst()).trimmingCharacters(in: .whitespaces) }
                if let (kind, title) = CalloutKind.parseMarker(l) { l = title.isEmpty ? kind.rawValue.capitalized + ":" : title }
                if let m = listMarker(l) { l = m.content }
                if l.hasPrefix("|") { l = splitRow(l).filter { !$0.allSatisfy { $0 == "-" || $0 == ":" } }.joined(separator: " · ") }
                for token in ["**", "__", "~~", "`"] { l = l.replacingOccurrences(of: token, with: "") }
                l = stripLinks(l)
            }
            if !l.isEmpty { out.append(l) }
        }
        let joined = out.joined(separator: " ")
        if joined.count <= limit { return joined }
        return tail ? "…" + String(joined.suffix(limit)) : String(joined.prefix(limit)) + "…"
    }

    /// `[text](url)` → `text`
    static func stripLinks(_ s: String) -> String {
        guard s.contains("](") else { return s }
        var result = ""
        var rest = Substring(s)
        while let open = rest.firstIndex(of: "[") {
            guard let close = rest[open...].firstIndex(of: "]"),
                  rest.index(after: close) < rest.endIndex, rest[rest.index(after: close)] == "(",
                  let paren = rest[close...].firstIndex(of: ")") else { break }
            result += rest[..<open]
            result += rest[rest.index(after: open)..<close]
            rest = rest[rest.index(after: paren)...]
        }
        return result + rest
    }
}
