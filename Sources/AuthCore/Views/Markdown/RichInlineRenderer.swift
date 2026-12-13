import AppKit
import Foundation
import SwiftUI

// MARK: - Inline Markdown → styled AttributedString

enum InlineMarkdown {
    /// Private-use sentinels that survive Markdown parsing and mark converted math spans.
    static let mathOpen: Character = "\u{E000}"
    static let mathClose: Character = "\u{E001}"
    static let math2DOpen: Character = "\u{E002}"
    static let math2DClose: Character = "\u{E003}"
    static let thinSpace = "\u{2009}"

    /// Inline Markdown (bold, italic, strikethrough, `code`, links) → styled AttributedString (cached):
    /// Antigravity-style code pills, clickable file chips (`file://` links carry `.link`), clean Unicode math.
    static func render(_ source: String, size: CGFloat, workspace: String? = nil) -> AttributedString {
        let ver = workspace.map { WorkspaceFileIndex.shared.version(for: $0) } ?? 0
        return MarkdownRenderCache.shared.inlineAttributed(source, size: size, workspace: workspace, indexVersion: ver)
    }

    static func renderUncached(_ source: String, size: CGFloat, workspace: String? = nil) -> AttributedString {
        let prepared = InlineMath.markSpans(in: source)
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible)
        let parsed = (try? AttributedString(markdown: prepared, options: options)) ?? AttributedString(prepared)

        var out = AttributedString()
        for run in parsed.runs {
            var piece = AttributedString(parsed[run.range])
            let text = String(piece.characters)
            let isCode = run.inlinePresentationIntent?.contains(.code) == true

            if let link = run.link {
                if let file = FileChipResolver.resolve(link.isFileURL ? link.absoluteString : link.relativeString, workspace: workspace) {
                    out.append(fileChip(display: text, url: file, size: size, mono: isCode))
                } else {
                    piece.foregroundColor = Theme.accent
                    piece.underlineStyle = .single
                    out.append(piece)
                }
                continue
            }
            if isCode {
                if let file = FileChipResolver.resolve(text, workspace: workspace) {
                    out.append(fileChip(display: text, url: file, size: size, mono: true))
                } else {
                    var pill = AttributedString(thinSpace + text + thinSpace, attributes: run.attributes)
                    pill.font = .system(size: size * 0.88, weight: .medium, design: .monospaced)
                    pill.foregroundColor = Theme.inlineCodeText
                    pill.backgroundColor = Theme.inlineCodeFill
                    pill.inlinePresentationIntent = .code
                    out.append(pill)
                }
                continue
            }
            // Plain prose: promote bare paths that resolve to real files into chips.
            if workspace != nil || text.contains("/"), text.contains(".") {
                out.append(chipifyBareFilenames(piece, attributes: run.attributes, size: size, workspace: workspace))
            } else {
                out.append(piece)
            }
        }
        return styleMath(out, size: size)
    }

    /// File chip: crisp blue basename (+ `:line`), `.link` = file URL (clicking opens / ⌥-click reveals).
    static func fileChip(display: String, url: URL, size: CGFloat, mono: Bool) -> AttributedString {
        let raw = display.trimmingCharacters(in: CharacterSet(charactersIn: "`"))
        let (pathPart, line) = FileChipResolver.splitLineSuffix(raw)
        let name = (pathPart as NSString).lastPathComponent.isEmpty ? url.lastPathComponent : (pathPart as NSString).lastPathComponent
        var chip = AttributedString(name + (line.map { ":\($0)" } ?? ""))
        if let line, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.fragment = "L\(line)"
            chip.link = components.url ?? url
        } else {
            chip.link = url
        }
        chip.foregroundColor = Theme.fileChipLink
        chip.font = mono ? .system(size: size * 0.9, weight: .medium, design: .monospaced) : .system(size: size, weight: .medium)
        return chip
    }

    private static let barePathRegex = try! NSRegularExpression(
        pattern: #"(?<![\w/.~-])((?:~|\.{1,2})?/?(?:[\w.@+-]+/)*[\w@+-][\w.@+-]*\.[A-Za-z0-9]{1,6})(:\d+)?(?![\w/])"#)

    private static func chipifyBareFilenames(_ piece: AttributedString, attributes base: AttributeContainer,
                                             size: CGFloat, workspace: String?) -> AttributedString {
        let text = String(piece.characters)
        let ns = text as NSString
        let matches = barePathRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return piece }
        var out = AttributedString()
        var cursor = 0
        for m in matches {
            let candidate = ns.substring(with: m.range)
            guard FileChipResolver.hasKnownExtension(candidate), let url = FileChipResolver.resolve(candidate, workspace: workspace) else { continue }
            if m.range.location > cursor {
                out.append(AttributedString(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)), attributes: base))
            }
            var chip = fileChip(display: candidate, url: url, size: size, mono: false)
            if let weight = base.inlinePresentationIntent, weight.contains(.stronglyEmphasized) {
                chip.font = .system(size: size, weight: .semibold)
            }
            out.append(chip)
            cursor = m.range.location + m.range.length
        }
        if cursor == 0 { return piece }
        if cursor < ns.length {
            out.append(AttributedString(ns.substring(from: cursor), attributes: base))
        }
        return out
    }

    /// Converted math spans: flat expressions get STIX italic styling; complex 2D expressions carry an `auth-math://` token.
    private static func styleMath(_ input: AttributedString, size: CGFloat) -> AttributedString {
        var attr = input
        if attr.characters.contains(mathOpen) {
            var guardCount = 0
            while let open = attr.range(of: String(mathOpen)), guardCount < 200 {
                guardCount += 1
                if let close = attr[open.upperBound...].range(of: String(mathClose)) {
                    attr[open.upperBound..<close.lowerBound].font = Font.custom("STIXTwoText-Italic", size: size * 1.04)
                    attr[open.upperBound..<close.lowerBound].foregroundColor = Theme.mathText
                    attr.removeSubrange(close)
                    if let o = attr.range(of: String(mathOpen)) { attr.removeSubrange(o) }
                } else {
                    attr.removeSubrange(open)
                }
            }
            while let stray = attr.range(of: String(mathClose)) { attr.removeSubrange(stray) }
        }
        if attr.characters.contains(math2DOpen) {
            var guardCount = 0
            while let open = attr.range(of: String(math2DOpen)), guardCount < 200 {
                guardCount += 1
                if let close = attr[open.upperBound...].range(of: String(math2DClose)) {
                    let hex = String(attr[open.upperBound..<close.lowerBound].characters)
                    var token = AttributedString("\u{FFFC}")
                    token.link = URL(string: "auth-math://m\(guardCount)/\(hex)")
                    attr.replaceSubrange(open.lowerBound..<close.upperBound, with: token)
                } else {
                    attr.removeSubrange(open)
                }
            }
            while let stray = attr.range(of: String(math2DClose)) { attr.removeSubrange(stray) }
        }
        return attr
    }
}

// MARK: - SwiftUI Text builder (inline file-type icons & 2D math images)

enum RichInlineText {
    /// `Text` for a rendered inline run list; file chips get icons and 2D inline TeX renders as crisp STIX vector images.
    static func text(_ attr: AttributedString, isDark: Bool = true, fontSize: CGFloat = Theme.bodySize) -> Text {
        let hasSpecialRun = attr.runs.contains { run in
            guard let url = run.link else { return false }
            return url.isFileURL || url.scheme == "auth-math"
        }
        guard hasSpecialRun else { return Text(attr) }

        var result = Text("")
        for run in attr.runs {
            if let url = run.link, url.scheme == "auth-math" {
                let hex = url.lastPathComponent
                let tex = decodeHex(hex)
                if !tex.isEmpty {
                    let rendered = MathTypesetter.render(tex: tex, fontSize: fontSize * 1.04, display: false, isDark: isDark)
                    let baseline = -(rendered.descent - fontSize * 0.22)
                    result = result + Text(Image(nsImage: rendered.image)).baselineOffset(baseline)
                }
            } else if let url = run.link, url.isFileURL {
                let slice = AttributedString(attr[run.range])
                let icon = FileTypeIcon.forExtension(url.pathExtension)
                result = result + Text(Image(systemName: icon.symbol)).foregroundStyle(icon.color) + Text("\u{2009}") + Text(slice)
            } else {
                let slice = AttributedString(attr[run.range])
                result = result + Text(slice)
            }
        }
        return result
    }

    private static func decodeHex(_ hex: String) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var i = hex.startIndex
        while i < hex.endIndex {
            let next = hex.index(i, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
            if next > i, let b = UInt8(hex[i..<next], radix: 16) {
                bytes.append(b)
            }
            i = next
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Opens `file://` chips (⌥-click reveals in Finder); other links use the system handler.
    static let openURL = OpenURLAction { handleOpenURL($0) }

    static func handleOpenURL(_ url: URL) -> OpenURLAction.Result {
        guard url.isFileURL else { return .systemAction }
        if NSEvent.modifierFlags.contains(.option) || !FileManager.default.fileExists(atPath: url.path) {
            let target = FileManager.default.fileExists(atPath: url.path) ? url : url.deletingLastPathComponent()
            NSWorkspace.shared.activateFileViewerSelecting([target])
        } else {
            NSWorkspace.shared.open(url)
        }
        return .handled
    }
}

// MARK: - File chips

enum FileChipResolver {
    static let extensions: Set<String> = [
        "swift", "py", "ts", "tsx", "js", "jsx", "mjs", "cjs", "json", "md", "markdown", "sh", "zsh", "bash", "yml", "yaml",
        "toml", "html", "css", "scss", "rs", "go", "c", "h", "cpp", "hpp", "cc", "m", "mm", "java", "kt", "rb", "php",
        "sql", "txt", "plist", "xml", "lock", "gradle", "vue", "svelte",
    ]

    static func hasKnownExtension(_ s: String) -> Bool {
        let (p, _) = splitLineSuffix(s)
        return extensions.contains((p as NSString).pathExtension.lowercased())
    }

    /// `Theme.swift:42` → ("Theme.swift", 42)
    static func splitLineSuffix(_ s: String) -> (String, Int?) {
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count >= 3, let n = Int(parts[parts.count - 2]), Int(parts.last!) != nil, !s.hasPrefix("file:") {
            return (parts.dropLast(2).joined(separator: ":"), n)
        }
        if parts.count >= 2, let n = Int(parts.last!), !s.hasPrefix("file:") {
            return (parts.dropLast().joined(separator: ":"), n)
        }
        return (s, nil)
    }

    /// Resolves `file://` URLs, absolute paths, workspace-relative paths, and bare file names (searched in the
    /// workspace) to an existing file URL. `file://` links are always chips.
    static func resolve(_ raw: String, workspace: String?) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count < 400 else { return nil }
        if s.lowercased().hasPrefix("file://") {
            guard let url = URL(string: s), url.isFileURL else { return nil }
            return url
        }
        if s.contains("://") || s.contains(" ") || s.contains("\n") { return nil }
        s = splitLineSuffix(s).0
        guard extensions.contains((s as NSString).pathExtension.lowercased()) else { return nil }
        if s.hasPrefix("/") || s.hasPrefix("~") {
            let expanded = (s as NSString).expandingTildeInPath
            let p = URL(fileURLWithPath: expanded).standardizedFileURL.path
            let pResolved = URL(fileURLWithPath: expanded).resolvingSymlinksInPath().path
            if let ws = workspace, !ws.isEmpty {
                let index = WorkspaceFileIndex.shared.index(for: ws)
                let base = (p as NSString).lastPathComponent.lowercased()
                if let candidates = index[base],
                   candidates.contains(p) || candidates.contains(pResolved) {
                    return URL(fileURLWithPath: p)
                }
            }
            return nil
        }
        guard let ws = workspace, !ws.isEmpty else { return nil }
        let rel = (ws as NSString).appendingPathComponent(s.hasPrefix("./") ? String(s.dropFirst(2)) : s)
        let standardized = URL(fileURLWithPath: rel).standardizedFileURL
        // Resolve strictly from non-blocking WorkspaceFileIndex (no synchronous main-thread disk stats).
        let index = WorkspaceFileIndex.shared.index(for: ws)
        let base = (s as NSString).lastPathComponent
        guard let candidates = index[base.lowercased()] else { return nil }
        if candidates.contains(standardized.path) { return standardized }
        if !s.contains("/") { return candidates.first.map { URL(fileURLWithPath: $0) } }
        return candidates.first { $0.hasSuffix("/" + s) }.map { URL(fileURLWithPath: $0) }
    }
}

/// Bounded, cached basename → paths index of a workspace (skips VCS/build/dependency folders).
/// Strictly non-blocking on the main thread: cache misses trigger an async background walk.
final class WorkspaceFileIndex: @unchecked Sendable {
    static let shared = WorkspaceFileIndex()
    private static let ttl: TimeInterval = 120
    private static let maxWorkspaces = 6

    private struct Entry {
        var built: Date
        var lastUsed: Date
        var version: Int
        var map: [String: [String]]
        var sortedPaths: [String]
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var inFlight: Set<String> = []
    private static let skip: Set<String> = [".git", "node_modules", ".build", "build", "DerivedData", "Pods", ".venv", "venv",
                                            "__pycache__", "dist", ".next", "target", ".swiftpm", ".idea", ".vscode"]

    func version(for workspace: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return entries[workspace]?.version ?? 0
    }

    /// Always returns immediately without blocking the caller; refreshes stale/missing indexes in the background.
    func index(for workspace: String) -> [String: [String]] {
        let now = Date()
        lock.lock()
        if var existing = entries[workspace] {
            existing.lastUsed = now
            entries[workspace] = existing
            let isFresh = now.timeIntervalSince(existing.built) < Self.ttl
            let alreadyScanning = inFlight.contains(workspace)
            if !isFresh && !alreadyScanning {
                inFlight.insert(workspace)
                lock.unlock()
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    self?.rebuildInBackground(workspace)
                }
                return existing.map
            }
            lock.unlock()
            return existing.map
        }
        let alreadyScanning = inFlight.contains(workspace)
        if !alreadyScanning {
            inFlight.insert(workspace)
            lock.unlock()
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.rebuildInBackground(workspace)
            }
            return [:]
        }
        lock.unlock()
        return [:]
    }

    /// Non-blocking sorted unique path list for `@` composer autocomplete (returns cached paths & refreshes async).
    func cachedPaths(for workspace: String) -> [String] {
        _ = index(for: workspace)
        lock.lock(); defer { lock.unlock() }
        return entries[workspace]?.sortedPaths ?? []
    }

    /// Synchronous scan helper used by background workers and self-tests.
    func indexSync(for workspace: String) -> [String: [String]] {
        let (map, sortedPaths) = Self.scan(workspace: workspace)
        let now = Date()
        lock.lock()
        let old = entries[workspace]
        let nextVer = (old?.map == map) ? (old?.version ?? 1) : ((old?.version ?? 0) + 1)
        entries[workspace] = Entry(built: now, lastUsed: now, version: nextVer, map: map, sortedPaths: sortedPaths)
        evictIfNeededLocked()
        lock.unlock()
        return map
    }

    private func rebuildInBackground(_ workspace: String) {
        let (map, sortedPaths) = Self.scan(workspace: workspace)
        let now = Date()
        lock.lock()
        let old = entries[workspace]
        let nextVer = (old?.map == map) ? (old?.version ?? 1) : ((old?.version ?? 0) + 1)
        entries[workspace] = Entry(built: now, lastUsed: now, version: nextVer, map: map, sortedPaths: sortedPaths)
        evictIfNeededLocked()
        inFlight.remove(workspace)
        lock.unlock()
    }

    private func evictIfNeededLocked() {
        while entries.count > Self.maxWorkspaces {
            guard let oldestKey = entries.min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key else { break }
            entries.removeValue(forKey: oldestKey)
        }
    }

    private static func scan(workspace: String) -> (map: [String: [String]], sortedPaths: [String]) {
        var map: [String: [String]] = [:]
        var unique = Set<String>()
        let root = URL(fileURLWithPath: workspace)
        if let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                   options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            var count = 0
            for case let url as URL in en {
                count += 1
                if count > 20_000 { break }
                let name = url.lastPathComponent
                if Self.skip.contains(name) { en.skipDescendants(); continue }
                if FileChipResolver.extensions.contains(url.pathExtension.lowercased()) {
                    let path = url.path
                    map[name.lowercased(), default: []].append(path)
                    unique.insert(path)
                }
            }
        }
        for k in map.keys { map[k]!.sort { $0.count < $1.count } } // shallowest match first
        return (map, unique.sorted())
    }
}

/// Colored glyph per file type (shared by file chips and code-block headers).
enum FileTypeIcon {
    struct Icon { let symbol: String; let color: Color }

    static func forExtension(_ ext: String) -> Icon {
        switch ext.lowercased() {
        case "swift": return Icon(symbol: "swift", color: Color(nsColor: NSColor(hex: 0xF05138)))
        case "py": return Icon(symbol: "p.square.fill", color: Color(nsColor: NSColor(hex: 0x4B8BBE)))
        case "js", "jsx", "mjs", "cjs": return Icon(symbol: "j.square.fill", color: Color(nsColor: NSColor(hex: 0xE8C400)))
        case "ts", "tsx": return Icon(symbol: "t.square.fill", color: Color(nsColor: NSColor(hex: 0x3178C6)))
        case "json": return Icon(symbol: "curlybraces", color: Color(nsColor: NSColor(hex: 0x2BB3A3)))
        case "md", "markdown", "txt": return Icon(symbol: "doc.text", color: Theme.textSecondary)
        case "sh", "zsh", "bash": return Icon(symbol: "terminal", color: Color(nsColor: NSColor(hex: 0x4EAA25)))
        case "yml", "yaml", "toml": return Icon(symbol: "list.bullet.indent", color: Color(nsColor: NSColor(hex: 0xCB4B6F)))
        case "html", "xml", "plist", "vue", "svelte": return Icon(symbol: "chevron.left.forwardslash.chevron.right", color: Color(nsColor: NSColor(hex: 0xE34C26)))
        case "css", "scss": return Icon(symbol: "paintbrush", color: Color(nsColor: NSColor(hex: 0x2965F1)))
        case "rs": return Icon(symbol: "gearshape", color: Color(nsColor: NSColor(hex: 0xDEA584)))
        case "go": return Icon(symbol: "g.square.fill", color: Color(nsColor: NSColor(hex: 0x00ADD8)))
        case "c", "h", "cpp", "hpp", "cc", "m", "mm": return Icon(symbol: "c.square.fill", color: Color(nsColor: NSColor(hex: 0x659AD2)))
        case "sql": return Icon(symbol: "cylinder.split.1x2", color: Color(nsColor: NSColor(hex: 0xE38C00)))
        case "diff", "patch": return Icon(symbol: "plusminus", color: Theme.success)
        default: return Icon(symbol: "doc", color: Theme.textTertiary)
        }
    }

    /// Icon for a fenced-code language id.
    static func forLanguage(_ language: String?) -> Icon {
        switch SyntaxHighlighter.normalize(language) {
        case "swift": return forExtension("swift")
        case "python": return forExtension("py")
        case "javascript": return forExtension("js")
        case "typescript": return forExtension("ts")
        case "json": return forExtension("json")
        case "bash": return forExtension("sh")
        case "html": return forExtension("html")
        case "css": return forExtension("css")
        case "sql": return forExtension("sql")
        case "rust": return forExtension("rs")
        case "go": return forExtension("go")
        case "c": return forExtension("c")
        case "yaml": return forExtension("yml")
        case "diff": return forExtension("diff")
        default: return Icon(symbol: "chevron.left.forwardslash.chevron.right", color: Theme.textTertiary)
        }
    }
}

// MARK: - Inline math (LaTeX → typographic Unicode)

enum InlineMath {
    /// Wraps `$…$`, `$$…$$` and `\(…\)` spans (outside code spans) in sentinels, converted to Unicode and
    /// Markdown-escaped. Currency like `$5 and $10` is left alone.
    static func markSpans(in source: String) -> String {
        guard source.contains("$") || source.contains("\\(") else { return source }
        let c = Array(source)
        let n = c.count
        var out = ""
        var i = 0
        var codeRun = 0 // length of the backtick run that opened the current code span

        while i < n {
            let ch = c[i]
            if ch == "`" {
                var j = i
                while j < n, c[j] == "`" { j += 1 }
                let run = j - i
                if codeRun == 0 { codeRun = run } else if run == codeRun { codeRun = 0 }
                out += String(c[i..<j]); i = j; continue
            }
            if codeRun == 0, ch == "\\", i + 1 < n, c[i + 1] == "(" {
                if let close = find("\\)", in: c, from: i + 2), close - (i + 2) <= 300 {
                    out += wrap(String(c[(i + 2)..<close])); i = close + 2; continue
                }
            }
            if codeRun == 0, ch == "$", !(i > 0 && c[i - 1] == "\\") {
                let display = i + 1 < n && c[i + 1] == "$"
                let start = i + (display ? 2 : 1)
                if let close = closingDollar(c, from: start, display: display) {
                    out += wrap(String(c[start..<close])); i = close + (display ? 2 : 1); continue
                }
            }
            out.append(ch); i += 1
        }
        return out
    }

    private static func find(_ s: String, in c: [Character], from: Int) -> Int? {
        let p = Array(s)
        let pCount = p.count
        guard pCount > 0, from <= c.count - pCount else { return nil }
        var i = from
        let limit = c.count - pCount
        while i <= limit {
            if c[i] == "\n" && i + 1 < c.count && c[i + 1] == "\n" { return nil }
            var match = true
            var k = 0
            while k < pCount {
                if c[i + k] != p[k] { match = false; break }
                k += 1
            }
            if match { return i }
            i += 1
        }
        return nil
    }

    private static func closingDollar(_ c: [Character], from start: Int, display: Bool) -> Int? {
        let n = c.count
        guard start < n, c[start] != " ", c[start] != "\n", c[start] != "$" else { return nil }
        var j = start
        while j < n, j - start <= 300 {
            if c[j] == "\n" && !display { return nil }
            if c[j] == "\\" { j += 2; continue }
            if c[j] == "$" {
                if display {
                    if j + 1 < n, c[j + 1] == "$" { return j > start ? j : nil }
                } else {
                    let prevOK = c[j - 1] != " " && c[j - 1] != "\n"
                    let nextOK = j + 1 >= n || !c[j + 1].isNumber
                    if prevOK && nextOK && j > start { return j }
                    if !prevOK { return nil } // "$5 and $10" style currency
                }
            }
            j += 1
        }
        return nil
    }

    private static let hexDigits: [Character] = Array("0123456789abcdef")

    private static func wrap(_ tex: String) -> String {
        if MathSyntaxDetector.needs2DRender(tex) {
            var hex = ""
            hex.reserveCapacity(tex.utf8.count * 2)
            for b in tex.utf8 {
                hex.append(hexDigits[Int(b >> 4)])
                hex.append(hexDigits[Int(b & 0x0f)])
            }
            return String(InlineMarkdown.math2DOpen) + hex + String(InlineMarkdown.math2DClose)
        }
        let converted = convert(tex)
        var escaped = ""
        for ch in converted {
            if "\\*_`[]<>~#|".contains(ch) { escaped.append("\\") }
            escaped.append(ch)
        }
        return String(InlineMarkdown.mathOpen) + escaped + String(InlineMarkdown.mathClose)
    }

    // MARK: Conversion

    static let symbols: [String: String] = [
        "le": "≤", "leq": "≤", "ge": "≥", "geq": "≥", "neq": "≠", "ne": "≠", "approx": "≈", "times": "×", "cdot": "·",
        "div": "÷", "pm": "±", "mp": "∓", "to": "→", "rightarrow": "→", "leftarrow": "←", "gets": "←", "Rightarrow": "⇒",
        "Leftarrow": "⇐", "leftrightarrow": "↔", "Leftrightarrow": "⇔", "implies": "⇒", "iff": "⇔", "mapsto": "↦",
        "infty": "∞", "sum": "∑", "prod": "∏", "int": "∫", "partial": "∂", "nabla": "∇", "in": "∈", "notin": "∉",
        "subset": "⊂", "subseteq": "⊆", "supset": "⊃", "supseteq": "⊇", "cup": "∪", "cap": "∩", "emptyset": "∅",
        "varnothing": "∅", "forall": "∀", "exists": "∃", "neg": "¬", "lnot": "¬", "land": "∧", "wedge": "∧", "lor": "∨",
        "vee": "∨", "oplus": "⊕", "otimes": "⊗", "equiv": "≡", "sim": "∼", "simeq": "≃", "cong": "≅", "propto": "∝",
        "ll": "≪", "gg": "≫", "lfloor": "⌊", "rfloor": "⌋", "lceil": "⌈", "rceil": "⌉", "langle": "⟨", "rangle": "⟩",
        "ldots": "…", "dots": "…", "cdots": "⋯", "vdots": "⋮", "ddots": "⋱", "circ": "∘", "bullet": "•", "star": "⋆",
        "deg": "°", "prime": "′", "angle": "∠", "perp": "⊥", "parallel": "∥", "mid": "|", "vert": "|", "lvert": "|",
        "rvert": "|", "|": "‖", "Vert": "‖", "setminus": "∖", "top": "⊤", "bot": "⊥", "ell": "ℓ", "hbar": "ℏ",
        "Re": "ℜ", "Im": "ℑ", "aleph": "ℵ", "checkmark": "✓",
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "varepsilon": "ε", "zeta": "ζ", "eta": "η",
        "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ", "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ",
        "omicron": "ο", "pi": "π", "varpi": "ϖ", "rho": "ρ", "varrho": "ϱ", "sigma": "σ", "varsigma": "ς", "tau": "τ",
        "upsilon": "υ", "phi": "φ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π", "Sigma": "Σ", "Upsilon": "Υ",
        "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        "quad": " ", "qquad": "  ", ",": " ", ";": " ", ":": " ", "!": "", " ": " ",
        "{": "{", "}": "}", "%": "%", "$": "$", "_": "_", "#": "#", "&": "&",
    ]
    /// Wrappers whose argument is shown as-is (`\text{log}` → `log`).
    static let passthrough: Set<String> = ["text", "mathrm", "mathbf", "mathit", "mathsf", "mathtt", "mathcal", "mathbb",
                                           "operatorname", "textbf", "textit", "boldsymbol", "bm", "mbox", "hat", "bar",
                                           "vec", "tilde", "overline", "underline", "widehat", "dot"]
    static let ignored: Set<String> = ["left", "right", "big", "Big", "bigg", "Bigg", "bigl", "bigr", "Bigl", "Bigr",
                                       "displaystyle", "limits", "nolimits", "textstyle", "scriptstyle"]

    static let superscripts: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "+": "⁺", "-": "⁻", "−": "⁻", "=": "⁼", "(": "⁽", ")": "⁾", "a": "ᵃ", "b": "ᵇ", "c": "ᶜ", "d": "ᵈ", "e": "ᵉ",
        "f": "ᶠ", "g": "ᵍ", "h": "ʰ", "i": "ⁱ", "j": "ʲ", "k": "ᵏ", "l": "ˡ", "m": "ᵐ", "n": "ⁿ", "o": "ᵒ", "p": "ᵖ",
        "r": "ʳ", "s": "ˢ", "t": "ᵗ", "u": "ᵘ", "v": "ᵛ", "w": "ʷ", "x": "ˣ", "y": "ʸ", "z": "ᶻ", "T": "ᵀ", "*": "*",
        "′": "′", " ": " ",
    ]
    static let subscripts: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄", "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "+": "₊", "-": "₋", "−": "₋", "=": "₌", "(": "₍", ")": "₎", "a": "ₐ", "e": "ₑ", "h": "ₕ", "i": "ᵢ", "j": "ⱼ",
        "k": "ₖ", "l": "ₗ", "m": "ₘ", "n": "ₙ", "o": "ₒ", "p": "ₚ", "r": "ᵣ", "s": "ₛ", "t": "ₜ", "u": "ᵤ", "v": "ᵥ",
        "x": "ₓ", " ": " ",
    ]

    /// `O(\log n)` → `O(log n)`, `x^2` → `x²`, `a_i` → `aᵢ`, `\frac{a}{b}` → `a/b`, `\le` → `≤`.
    static func convert(_ tex: String) -> String {
        let c = Array(tex)
        var i = 0
        let result = parseSequence(c, &i, stopAtBrace: false)
        // Collapse runs of spaces.
        var out = ""
        for ch in result {
            if ch == " ", out.last == " " { continue }
            out.append(ch)
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    private static func parseSequence(_ c: [Character], _ i: inout Int, stopAtBrace: Bool) -> String {
        var out = ""
        while i < c.count {
            let ch = c[i]
            if ch == "}" { if stopAtBrace { i += 1; return out }; i += 1; continue }
            if ch == "{" { i += 1; out += parseSequence(c, &i, stopAtBrace: true); continue }
            if ch == "^" || ch == "_" {
                i += 1
                let arg = parseArgument(c, &i)
                out += script(arg, sup: ch == "^")
                continue
            }
            if ch == "\\" { out += parseCommand(c, &i); continue }
            if ch == "~" { out += " "; i += 1; continue }
            out.append(ch)
            i += 1
        }
        return out
    }

    private static func parseCommand(_ c: [Character], _ i: inout Int) -> String {
        i += 1 // backslash
        guard i < c.count else { return "" }
        if !c[i].isLetter {
            let sym = String(c[i]); i += 1
            return symbols[sym] ?? sym
        }
        var name = ""
        while i < c.count, c[i].isLetter { name.append(c[i]); i += 1 }
        if ignored.contains(name) {
            // `\left(` → `(`; `\left.` → nothing
            if i < c.count, c[i] == "." { i += 1 }
            return ""
        }
        if name == "frac" || name == "dfrac" || name == "tfrac" {
            let a = parseArgument(c, &i), b = parseArgument(c, &i)
            return "\(group(a))/\(group(b))"
        }
        if name == "sqrt" {
            var degree = ""
            if i < c.count, c[i] == "[" {
                i += 1
                while i < c.count, c[i] != "]" { degree.append(c[i]); i += 1 }
                i += 1
            }
            let a = parseArgument(c, &i)
            let root = degree == "3" ? "∛" : (degree == "4" ? "∜" : (degree.isEmpty ? "√" : script(degree, sup: true) + "√"))
            return root + group(a)
        }
        if name == "binom" {
            let a = parseArgument(c, &i), b = parseArgument(c, &i)
            return "C(\(a), \(b))"
        }
        if passthrough.contains(name) {
            skipSpaces(c, &i)
            return parseArgument(c, &i)
        }
        if let s = symbols[name] { return s }
        // Unknown command (\log, \sin, \max, \lim …) → its name.
        return name
    }

    private static func parseArgument(_ c: [Character], _ i: inout Int) -> String {
        skipSpaces(c, &i)
        guard i < c.count else { return "" }
        if c[i] == "{" { i += 1; return parseSequence(c, &i, stopAtBrace: true) }
        if c[i] == "\\" { return parseCommand(c, &i) }
        let ch = c[i]; i += 1
        return String(ch)
    }

    private static func skipSpaces(_ c: [Character], _ i: inout Int) {
        while i < c.count, c[i] == " " { i += 1 }
    }

    private static func group(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        let simple = t.count <= 1 || t.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || "²³ⁿ".contains($0) }
        return simple ? t : "(\(t))"
    }

    private static func script(_ s: String, sup: Bool) -> String {
        let map = sup ? superscripts : subscripts
        if !s.isEmpty, s.allSatisfy({ map[$0] != nil }) { return String(s.map { map[$0]! }) }
        return (sup ? "^" : "_") + (s.count == 1 ? s : "(\(s))")
    }
}
