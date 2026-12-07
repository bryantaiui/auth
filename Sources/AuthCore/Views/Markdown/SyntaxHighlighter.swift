import Foundation
import SwiftUI

/// Pure-Swift, single-pass syntax highlighter for fenced code blocks.
/// Comments and strings are consumed first, so keywords inside them are never mis-colored.
/// Safe on partial (streaming) input: unterminated strings/comments simply run to the end.
enum SyntaxHighlighter {
    enum Kind: String, Equatable, Sendable {
        case plain, keyword, type, string, number, function, comment, attribute, added, removed
    }

    struct Token: Equatable, Sendable {
        var kind: Kind
        var text: String
    }

    // MARK: Languages

    struct Spec: Sendable {
        var keywords: Set<String> = []
        var types: Set<String> = []
        var literals: Set<String> = ["true", "false"]
        var lineComments: [String] = []
        var blockComment: (open: String, close: String)? = nil
        var quotes: Set<Character> = ["\"", "'"]
        var multilineQuotes: Set<Character> = []
        var tripleQuotes = false
        var pascalCaseTypes = true
        var caseInsensitive = false
        var atAttributes = false        // @MainActor, @decorator
        var hashDirectives = false      // #available, #include, #if
        var dollarVariables = false     // $HOME, ${x}
        var keysBeforeColon = false     // JSON / YAML / CSS property names
        var identifierChars: Set<Character> = ["_"]
    }

    /// Canonical id for a fence info string (`py` → `python`, `tsx` → `typescript`, …).
    static func normalize(_ language: String?) -> String? {
        guard let raw = language?.lowercased().trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        let l = raw.split(whereSeparator: { $0 == "{" || $0 == "," || $0 == ":" }).first.map(String.init) ?? raw
        switch l {
        case "swift": return "swift"
        case "python", "py", "python3": return "python"
        case "javascript", "js", "jsx", "mjs", "cjs", "node": return "javascript"
        case "typescript", "ts", "tsx": return "typescript"
        case "json", "jsonc", "json5": return "json"
        case "bash", "sh", "zsh", "shell", "console", "shellsession", "fish": return "bash"
        case "html", "xml", "svg", "plist", "xhtml", "vue": return "html"
        case "css", "scss", "less": return "css"
        case "sql", "postgresql", "mysql", "sqlite": return "sql"
        case "rust", "rs": return "rust"
        case "go", "golang": return "go"
        case "c", "cpp", "c++", "cc", "h", "hpp", "objc", "objective-c", "objectivec", "m", "mm": return "c"
        case "yaml", "yml": return "yaml"
        case "diff", "patch": return "diff"
        default: return l
        }
    }

    static func displayName(_ language: String?) -> String {
        guard let n = normalize(language) else { return "Code" }
        let raw = language?.lowercased() ?? n
        switch n {
        case "swift": return "Swift"
        case "python": return "Python"
        case "javascript": return raw == "jsx" ? "JSX" : "JavaScript"
        case "typescript": return raw == "tsx" ? "TSX" : "TypeScript"
        case "json": return "JSON"
        case "bash": return raw == "zsh" ? "Zsh" : (raw == "sh" ? "Shell" : "Bash")
        case "html": return raw == "xml" ? "XML" : (raw == "svg" ? "SVG" : "HTML")
        case "css": return raw == "scss" ? "SCSS" : "CSS"
        case "sql": return "SQL"
        case "rust": return "Rust"
        case "go": return "Go"
        case "c": return ["cpp", "c++", "cc", "hpp"].contains(raw) ? "C++" : (["objc", "objective-c", "objectivec", "m", "mm"].contains(raw) ? "Objective-C" : "C")
        case "yaml": return "YAML"
        case "diff": return "Diff"
        default: return n.prefix(1).uppercased() + n.dropFirst()
        }
    }

    private static let cLikeTypes: Set<String> = ["int", "char", "float", "double", "void", "long", "short", "unsigned", "signed", "bool", "size_t", "uint8_t", "int32_t", "int64_t", "uint32_t", "uint64_t", "auto"]

    static func spec(for id: String?) -> Spec? {
        switch id {
        case "swift":
            return Spec(
                keywords: ["func", "let", "var", "if", "else", "guard", "return", "for", "in", "while", "repeat", "switch", "case", "default", "break", "continue", "fallthrough", "struct", "class", "enum", "protocol", "extension", "import", "init", "deinit", "self", "Self", "super", "static", "private", "fileprivate", "public", "internal", "open", "final", "override", "mutating", "nonmutating", "inout", "throws", "throw", "rethrows", "try", "catch", "do", "defer", "where", "as", "is", "some", "any", "async", "await", "actor", "nonisolated", "isolated", "typealias", "associatedtype", "subscript", "operator", "convenience", "required", "lazy", "weak", "unowned", "get", "set", "willSet", "didSet", "indirect", "consuming", "borrowing", "sending"],
                types: ["String", "Int", "Double", "Float", "Bool", "Character", "Array", "Dictionary", "Set", "Optional", "Result", "Void", "Never", "Any", "AnyObject", "UUID", "Date", "Data", "URL", "CGFloat", "CGPoint", "CGSize", "CGRect", "View", "Text", "Color", "Error", "Task"],
                literals: ["true", "false", "nil"],
                lineComments: ["//"], blockComment: ("/*", "*/"), quotes: ["\""], tripleQuotes: true,
                atAttributes: true, hashDirectives: true)
        case "python":
            return Spec(
                keywords: ["def", "class", "return", "if", "elif", "else", "for", "while", "in", "not", "and", "or", "is", "import", "from", "as", "with", "try", "except", "finally", "raise", "pass", "break", "continue", "lambda", "yield", "global", "nonlocal", "assert", "del", "async", "await", "match", "case", "self", "cls"],
                types: ["int", "str", "float", "bool", "list", "dict", "set", "tuple", "bytes", "object", "type", "Exception", "ValueError", "TypeError", "KeyError", "Optional", "List", "Dict", "Any"],
                literals: ["True", "False", "None"],
                lineComments: ["#"], quotes: ["\"", "'"], tripleQuotes: true, atAttributes: true)
        case "javascript", "typescript":
            var keywords: Set<String> = ["function", "return", "if", "else", "for", "while", "do", "switch", "case", "default", "break", "continue", "const", "let", "var", "new", "delete", "typeof", "instanceof", "in", "of", "class", "extends", "super", "this", "import", "export", "from", "as", "async", "await", "yield", "try", "catch", "finally", "throw", "static", "get", "set", "void"]
            if id == "typescript" {
                keywords.formUnion(["interface", "type", "enum", "implements", "public", "private", "protected", "readonly", "declare", "namespace", "abstract", "keyof", "satisfies", "infer", "is"])
            }
            return Spec(
                keywords: keywords,
                types: ["string", "number", "boolean", "any", "unknown", "never", "object", "Promise", "Array", "Map", "Set", "Record", "Partial", "Date", "Error", "JSON", "Math", "console"],
                literals: ["true", "false", "null", "undefined", "NaN", "Infinity"],
                lineComments: ["//"], blockComment: ("/*", "*/"), quotes: ["\"", "'", "`"], multilineQuotes: ["`"],
                atAttributes: true, identifierChars: ["_", "$"])
        case "json":
            return Spec(literals: ["true", "false", "null"], lineComments: ["//"], blockComment: ("/*", "*/"),
                        quotes: ["\""], pascalCaseTypes: false, keysBeforeColon: true)
        case "bash":
            return Spec(
                keywords: ["if", "then", "else", "elif", "fi", "for", "while", "until", "do", "done", "case", "esac", "in", "function", "return", "local", "export", "readonly", "declare", "source", "alias", "unset", "set", "shift", "exit", "break", "continue", "select", "time"],
                types: ["echo", "cd", "ls", "cat", "grep", "sed", "awk", "git", "npm", "brew", "swift", "make", "curl", "mkdir", "rm", "cp", "mv", "sudo", "printf", "test", "chmod", "python3", "node", "open"],
                literals: ["true", "false"],
                lineComments: ["#"], quotes: ["\"", "'"], multilineQuotes: ["\"", "'"], pascalCaseTypes: false,
                dollarVariables: true, identifierChars: ["_", "-"])
        case "css":
            return Spec(
                keywords: ["important", "media", "import", "keyframes", "from", "to", "supports", "font-face", "root"],
                literals: [], blockComment: ("/*", "*/"), quotes: ["\"", "'"], pascalCaseTypes: false,
                atAttributes: true, keysBeforeColon: true, identifierChars: ["_", "-"])
        case "sql":
            return Spec(
                keywords: ["select", "from", "where", "and", "or", "not", "insert", "into", "values", "update", "set", "delete", "create", "table", "drop", "alter", "add", "index", "on", "join", "left", "right", "inner", "outer", "full", "cross", "group", "by", "order", "having", "limit", "offset", "as", "distinct", "union", "all", "case", "when", "then", "else", "end", "is", "null", "in", "exists", "between", "like", "primary", "key", "foreign", "references", "default", "unique", "with", "returning", "asc", "desc", "begin", "commit", "rollback", "view", "if"],
                types: ["int", "integer", "bigint", "smallint", "text", "varchar", "char", "boolean", "bool", "date", "timestamp", "timestamptz", "real", "float", "double", "numeric", "decimal", "serial", "uuid", "json", "jsonb", "blob"],
                literals: ["true", "false", "null"],
                lineComments: ["--"], blockComment: ("/*", "*/"), quotes: ["'", "\""], pascalCaseTypes: false, caseInsensitive: true)
        case "rust":
            return Spec(
                keywords: ["fn", "let", "mut", "const", "static", "if", "else", "match", "loop", "while", "for", "in", "return", "break", "continue", "struct", "enum", "trait", "impl", "pub", "crate", "mod", "use", "self", "Self", "super", "where", "as", "ref", "move", "async", "await", "dyn", "unsafe", "extern", "type"],
                types: ["i8", "i16", "i32", "i64", "i128", "isize", "u8", "u16", "u32", "u64", "u128", "usize", "f32", "f64", "bool", "char", "str", "String", "Vec", "Option", "Result", "Box", "Rc", "Arc", "HashMap"],
                literals: ["true", "false", "None", "Some", "Ok", "Err"],
                lineComments: ["//"], blockComment: ("/*", "*/"), quotes: ["\""], hashDirectives: true)
        case "go":
            return Spec(
                keywords: ["func", "package", "import", "var", "const", "type", "struct", "interface", "map", "chan", "if", "else", "for", "range", "switch", "case", "default", "return", "break", "continue", "go", "defer", "select", "fallthrough", "goto"],
                types: ["int", "int8", "int16", "int32", "int64", "uint", "uint8", "uint16", "uint32", "uint64", "float32", "float64", "string", "bool", "byte", "rune", "error", "any"],
                literals: ["true", "false", "nil", "iota"],
                lineComments: ["//"], blockComment: ("/*", "*/"), quotes: ["\"", "'", "`"], multilineQuotes: ["`"])
        case "c":
            return Spec(
                keywords: ["if", "else", "for", "while", "do", "switch", "case", "default", "break", "continue", "return", "struct", "union", "enum", "typedef", "static", "const", "extern", "volatile", "inline", "sizeof", "goto", "class", "public", "private", "protected", "virtual", "override", "template", "typename", "namespace", "using", "new", "delete", "this", "nullptr", "try", "catch", "throw", "constexpr", "@interface", "@implementation", "@end", "@property", "self", "super"],
                types: cLikeTypes.union(["NSString", "NSArray", "NSDictionary", "id", "BOOL", "std", "string", "vector"]),
                literals: ["true", "false", "NULL", "nullptr", "nil", "YES", "NO"],
                lineComments: ["//"], blockComment: ("/*", "*/"), quotes: ["\"", "'"], atAttributes: true, hashDirectives: true)
        case "yaml":
            return Spec(literals: ["true", "false", "null", "yes", "no", "on", "off", "~"],
                        lineComments: ["#"], quotes: ["\"", "'"], pascalCaseTypes: false, keysBeforeColon: true,
                        identifierChars: ["_", "-", "."])
        default:
            return nil
        }
    }

    // MARK: Public API

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [String: AttributedString] = [:]

    /// Colored `AttributedString` for a code block (cached by language + code).
    static func highlight(_ code: String, language: String?, size: CGFloat = 12.5) -> AttributedString {
        let key = "\(normalize(language) ?? "")\u{1}\(size)\u{1}\(code)"
        cacheLock.lock()
        if let hit = cache[key] { cacheLock.unlock(); return hit }
        cacheLock.unlock()

        var out = AttributedString()
        for token in tokenize(code, language: language) {
            var piece = AttributedString(token.text)
            piece.foregroundColor = color(token.kind)
            switch token.kind {
            case .keyword: piece.font = .system(size: size, weight: .medium, design: .monospaced)
            case .comment: piece.font = .system(size: size, design: .monospaced).italic()
            default: break
            }
            out.append(piece)
        }

        cacheLock.lock()
        if cache.count > 256 { cache.removeAll(keepingCapacity: true) }
        cache[key] = out
        cacheLock.unlock()
        return out
    }

    static func color(_ k: Kind) -> Color {
        switch k {
        case .plain: return Theme.codePlain
        case .keyword: return Theme.codeKeyword
        case .type: return Theme.codeType
        case .string, .added: return Theme.codeString
        case .number: return Theme.codeNumber
        case .function: return Theme.codeFunction
        case .comment: return Theme.codeComment
        case .attribute: return Theme.codeAttribute
        case .removed: return Theme.codeRemoved
        }
    }

    /// Tokens with adjacent runs of the same kind merged. Unknown languages yield one plain token.
    static func tokenize(_ code: String, language: String?) -> [Token] {
        let id = normalize(language)
        var raw: [Token]
        switch id {
        case "diff": raw = tokenizeDiff(code)
        case "html": raw = tokenizeMarkup(code)
        default:
            if let spec = spec(for: id) { raw = tokenizeGeneric(code, spec) } else { raw = [Token(kind: .plain, text: code)] }
        }
        var merged: [Token] = []
        for t in raw where !t.text.isEmpty {
            if let last = merged.last, last.kind == t.kind { merged[merged.count - 1].text += t.text } else { merged.append(t) }
        }
        return merged
    }

    // MARK: Generic tokenizer

    private static func tokenizeGeneric(_ code: String, _ spec: Spec) -> [Token] {
        let c = Array(code)
        let n = c.count
        var out: [Token] = []
        var i = 0
        var plain = ""
        let keywords = spec.caseInsensitive ? Set(spec.keywords.map { $0.lowercased() }) : spec.keywords
        let types = spec.caseInsensitive ? Set(spec.types.map { $0.lowercased() }) : spec.types
        let literals = spec.caseInsensitive ? Set(spec.literals.map { $0.lowercased() }) : spec.literals

        func flush() { if !plain.isEmpty { out.append(Token(kind: .plain, text: plain)); plain = "" } }
        func emit(_ k: Kind, _ from: Int, _ to: Int) { flush(); out.append(Token(kind: k, text: String(c[from..<to]))) }
        func matches(_ s: String, at idx: Int) -> Bool {
            var j = idx
            for ch in s { guard j < n, c[j] == ch else { return false }; j += 1 }
            return true
        }
        func isIdentStart(_ ch: Character) -> Bool { ch.isLetter || spec.identifierChars.contains(ch) && ch != "-" && ch != "." }
        func isIdent(_ ch: Character) -> Bool { ch.isLetter || ch.isNumber || spec.identifierChars.contains(ch) }
        func nextNonSpace(_ idx: Int) -> Character? {
            var j = idx
            while j < n, c[j] == " " || c[j] == "\t" { j += 1 }
            return j < n ? c[j] : nil
        }
        while i < n {
            let ch = c[i]

            // Block comments
            if let bc = spec.blockComment, matches(bc.open, at: i) {
                var j = i + bc.open.count
                while j < n, !matches(bc.close, at: j) { j += 1 }
                j = min(n, j + (j < n ? bc.close.count : 0))
                emit(.comment, i, j); i = j; continue
            }
            // Line comments (`#` only counts at a word boundary, so `a#b` in shell stays plain)
            if let lc = spec.lineComments.first(where: { matches($0, at: i) }),
               lc != "#" || i == 0 || c[i - 1] == " " || c[i - 1] == "\t" || c[i - 1] == "\n" {
                var j = i
                while j < n, c[j] != "\n" { j += 1 }
                emit(.comment, i, j); i = j; continue
            }
            // Triple-quoted strings
            if spec.tripleQuotes, ch == "\"" || ch == "'", matches(String(repeating: ch, count: 3), at: i), spec.quotes.contains(ch) {
                let delim = String(repeating: ch, count: 3)
                var j = i + 3
                while j < n, !matches(delim, at: j) { j += (c[j] == "\\" ? 2 : 1) }
                j = min(n, j + (j < n ? 3 : 0))
                emit(.string, i, j); i = j; continue
            }
            // Strings
            if spec.quotes.contains(ch) {
                let multiline = spec.multilineQuotes.contains(ch)
                var j = i + 1
                while j < n, c[j] != ch {
                    if c[j] == "\\" { j += 2; continue }
                    if c[j] == "\n" && !multiline { break }
                    j += 1
                }
                j = min(n, j + (j < n && c[j] == ch ? 1 : 0))
                let isKey = spec.keysBeforeColon && nextNonSpace(j) == ":"
                emit(isKey ? .attribute : .string, i, j); i = j; continue
            }
            // @Attributes / decorators
            if spec.atAttributes, ch == "@", i + 1 < n, c[i + 1].isLetter {
                var j = i + 1
                while j < n, isIdent(c[j]) || c[j] == "." { j += 1 }
                let word = String(c[i..<j])
                emit(spec.keywords.contains(word) ? .keyword : .attribute, i, j); i = j; continue
            }
            // #directives
            if spec.hashDirectives, ch == "#", i + 1 < n, c[i + 1].isLetter {
                var j = i + 1
                while j < n, isIdent(c[j]) { j += 1 }
                emit(.attribute, i, j); i = j; continue
            }
            // $VARIABLES
            if spec.dollarVariables, ch == "$", i + 1 < n {
                var j = i + 1
                if c[j] == "{" {
                    while j < n, c[j] != "}", c[j] != "\n" { j += 1 }
                    j = min(n, j + 1)
                } else if c[j] == "(" {
                    j += 1
                } else {
                    while j < n, c[j].isLetter || c[j].isNumber || c[j] == "_" || c[j] == "@" || c[j] == "?" || c[j] == "#" { j += 1 }
                }
                if j > i + 1 { emit(.attribute, i, j); i = j; continue }
            }
            // CSS hex colors
            if spec.keysBeforeColon, spec.atAttributes, ch == "#", i + 1 < n, c[i + 1].isHexDigit {
                var j = i + 1
                while j < n, c[j].isHexDigit { j += 1 }
                emit(.number, i, j); i = j; continue
            }
            // Numbers
            let prevIsIdent = i > 0 && isIdent(c[i - 1])
            if !prevIsIdent, ch.isNumber || (ch == "." && i + 1 < n && c[i + 1].isNumber && !(i > 0 && c[i - 1] == ".")) {
                var j = i + 1
                if ch == "0", j < n, "xXbBoO".contains(c[j]) { j += 1 }
                while j < n {
                    let d = c[j]
                    if d.isHexDigit || d == "_" || d == "." && j + 1 < n && c[j + 1].isNumber { j += 1; continue }
                    if (d == "e" || d == "E"), j + 1 < n, c[j + 1].isNumber || c[j + 1] == "-" || c[j + 1] == "+" { j += 2; continue }
                    break
                }
                // CSS units / Rust suffixes (px, em, %, u32)
                while j < n, c[j].isLetter || c[j] == "%" { j += 1 }
                emit(.number, i, j); i = j; continue
            }
            // Identifiers & words
            if isIdentStart(ch) {
                var j = i + 1
                while j < n, isIdent(c[j]) { j += 1 }
                // Trailing `-`/`.` are punctuation, not part of the word.
                while j > i + 1, c[j - 1] == "-" || c[j - 1] == "." { j -= 1 }
                let word = String(c[i..<j])
                let key = spec.caseInsensitive ? word.lowercased() : word
                let next = nextNonSpace(j)
                let kind: Kind
                if spec.keysBeforeColon, next == ":" {
                    kind = keywords.contains(key) && spec.atAttributes ? .keyword : .attribute
                } else if keywords.contains(key) {
                    kind = .keyword
                } else if literals.contains(key) {
                    kind = .number
                } else if types.contains(key) {
                    kind = .type
                } else if next == "(" {
                    kind = .function
                } else if spec.pascalCaseTypes, let f = word.first, f.isUppercase, word.count > 1 {
                    kind = .type
                } else {
                    kind = .plain
                }
                if kind == .plain { flush(); plain += word } else { emit(kind, i, j) }
                i = j; continue
            }
            plain.append(ch)
            i += 1
        }
        flush()
        return out
    }

    // MARK: Diff

    private static func tokenizeDiff(_ code: String) -> [Token] {
        var out: [Token] = []
        let lines = code.components(separatedBy: "\n")
        for (idx, line) in lines.enumerated() {
            let text = idx < lines.count - 1 ? line + "\n" : line
            let kind: Kind
            if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff ") || line.hasPrefix("index ") {
                kind = .comment
            } else if line.hasPrefix("@@") {
                kind = .attribute
            } else if line.hasPrefix("+") {
                kind = .added
            } else if line.hasPrefix("-") {
                kind = .removed
            } else {
                kind = .plain
            }
            out.append(Token(kind: kind, text: text))
        }
        return out
    }

    // MARK: HTML / XML

    private static func tokenizeMarkup(_ code: String) -> [Token] {
        let c = Array(code)
        let n = c.count
        var out: [Token] = []
        var plain = ""
        var i = 0
        func flush() { if !plain.isEmpty { out.append(Token(kind: .plain, text: plain)); plain = "" } }
        func emit(_ k: Kind, _ a: Int, _ b: Int) { flush(); out.append(Token(kind: k, text: String(c[a..<b]))) }
        func matches(_ s: String, _ idx: Int) -> Bool {
            var j = idx
            for ch in s { guard j < n, c[j] == ch else { return false }; j += 1 }
            return true
        }
        while i < n {
            if matches("<!--", i) {
                var j = i + 4
                while j < n, !matches("-->", j) { j += 1 }
                j = min(n, j + 3)
                emit(.comment, i, j); i = j; continue
            }
            if c[i] == "<", i + 1 < n, c[i + 1].isLetter || c[i + 1] == "/" || c[i + 1] == "!" || c[i + 1] == "?" {
                var j = i + 1
                if c[j] == "/" || c[j] == "!" || c[j] == "?" { j += 1 }
                while j < n, c[j].isLetter || c[j].isNumber || c[j] == "-" || c[j] == ":" || c[j] == "_" { j += 1 }
                emit(.keyword, i, j); i = j
                // Attributes until `>`
                while i < n, c[i] != ">" {
                    if c[i] == "\"" || c[i] == "'" {
                        let q = c[i]
                        var k = i + 1
                        while k < n, c[k] != q { k += 1 }
                        k = min(n, k + 1)
                        emit(.string, i, k); i = k; continue
                    }
                    if c[i].isLetter {
                        var k = i
                        while k < n, c[k].isLetter || c[k].isNumber || c[k] == "-" || c[k] == ":" || c[k] == "_" { k += 1 }
                        emit(.attribute, i, k); i = k; continue
                    }
                    if c[i] == "/" || c[i] == "?" { emit(.keyword, i, i + 1); i += 1; continue }
                    plain.append(c[i]); i += 1
                }
                if i < n { emit(.keyword, i, i + 1); i += 1 }
                continue
            }
            if c[i] == "&" {
                var j = i + 1
                while j < n, j - i < 10, c[j].isLetter || c[j].isNumber || c[j] == "#" { j += 1 }
                if j < n, c[j] == ";" { emit(.number, i, j + 1); i = j + 1; continue }
            }
            plain.append(c[i]); i += 1
        }
        flush()
        return out
    }
}
