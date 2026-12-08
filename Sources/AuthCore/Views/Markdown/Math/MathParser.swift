import CoreGraphics
import Foundation

/// Safe, bounded recursive-descent LaTeX math parser.
/// Enforces `maxDepth` and token limits so partial or malformed streaming LLM output never hangs.
enum MathParser {
    static let maxDepth = 24
    static let maxIterations = 3000

    static func parse(_ tex: String) -> MathNode {
        let chars = Array(tex.trimmingCharacters(in: .whitespacesAndNewlines))
        var i = 0
        var steps = 0
        return parseSequence(chars, &i, stopTokens: [], depth: 0, steps: &steps)
    }

    // MARK: Core tables

    private static let bigOps: [String: String] = [
        "sum": "∑", "prod": "∏", "int": "∫", "iint": "∬", "iiint": "∭", "oint": "∮",
        "bigcup": "⋃", "bigcap": "⋂", "bigoplus": "⨁", "bigotimes": "⨂", "bigvee": "⋁", "bigwedge": "⋀"
    ]

    private static let limitWords: Set<String> = [
        "lim", "limsup", "liminf", "max", "min", "sup", "inf", "argmax", "argmin"
    ]

    private static let uprightFunctions: Set<String> = [
        "sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan",
        "sinh", "cosh", "tanh", "coth", "ln", "log", "exp", "det", "dim",
        "gcd", "lcm", "deg", "ker", "arg", "mod", "bmod", "Pr", "Var", "Cov", "rank", "tr"
    ]

    private static let blackboardLetters: [Character: String] = [
        "R": "ℝ", "N": "ℕ", "Z": "ℤ", "Q": "ℚ", "C": "ℂ", "P": "ℙ", "E": "𝔼", "F": "𝔽", "H": "ℍ"
    ]

    private static let accents: [String: MathAccentKind] = [
        "vec": .vec, "overrightarrow": .vec,
        "hat": .hat, "widehat": .hat,
        "bar": .bar, "overline": .overline,
        "underline": .underline,
        "tilde": .tilde, "widetilde": .tilde,
        "dot": .dot, "ddot": .ddot
    ]

    private static let ignoredCommands: Set<String> = [
        "displaystyle", "textstyle", "scriptstyle", "scriptscriptstyle",
        "limits", "nolimits", "big", "Big", "bigg", "Bigg", "bigl", "bigr", "Bigl", "Bigr", "middle"
    ]

    private static let spaceCommands: [String: CGFloat] = [
        ",": 0.16, ":": 0.22, ";": 0.28, "!": -0.10, " ": 0.25,
        "quad": 1.0, "qquad": 2.0, "thinspace": 0.16, "medspace": 0.22, "thickspace": 0.28
    ]

    private static let textWrapperCommands: Set<String> = [
        "text", "textrm", "mathrm", "operatorname", "mbox"
    ]

    private static let boldWrapperCommands: Set<String> = [
        "mathbf", "textbf", "boldsymbol", "bm"
    ]

    // MARK: Recursive Descent

    private static func parseSequence(_ c: [Character], _ i: inout Int, stopTokens: Set<String>,
                                      depth: Int, steps: inout Int) -> MathNode {
        guard depth < maxDepth else { return .empty }
        var items: [MathNode] = []

        while i < c.count && steps < maxIterations {
            steps += 1
            let ch = c[i]
            if ch.isWhitespace || ch == "\n" {
                i += 1
                continue
            }
            if ch == "}" && stopTokens.contains("}") {
                i += 1
                break
            }
            if ch == "}" {
                i += 1
                continue
            }
            if ch == "&" && stopTokens.contains("&") {
                break
            }
            if ch == "\\" && i + 1 < c.count && c[i + 1] == "\\" && stopTokens.contains("\\\\") {
                break
            }
            if ch == "\\" && stopTokens.contains("\\right") && matchKeyword(c, from: i + 1, "right") {
                break
            }
            if ch == "\\" && stopTokens.contains("\\end") && matchKeyword(c, from: i + 1, "end") {
                break
            }

            if ch == "^" || ch == "_" {
                let base = items.popLast() ?? .symbol("", style: .upright)
                items.append(parseScripts(base: base, c, &i, depth: depth + 1, steps: &steps))
                continue
            }

            let atom = parseAtom(c, &i, depth: depth, steps: &steps)
            if i < c.count && (c[i] == "^" || c[i] == "_") {
                items.append(parseScripts(base: atom, c, &i, depth: depth + 1, steps: &steps))
            } else {
                items.append(atom)
            }
        }
        return simplify(items)
    }

    private static func parseScripts(base: MathNode, _ c: [Character], _ i: inout Int,
                                     depth: Int, steps: inout Int) -> MathNode {
        var sup: MathNode?
        var sub: MathNode?
        var explicitLimits: Bool? = nil

        while i < c.count && steps < maxIterations {
            skipSpaces(c, &i)
            if i < c.count, matchCommandName(c, at: i) == "limits" {
                i += "\\limits".count
                explicitLimits = true
                continue
            }
            if i < c.count, matchCommandName(c, at: i) == "nolimits" {
                i += "\\nolimits".count
                explicitLimits = false
                continue
            }
            guard i < c.count, (c[i] == "^" || c[i] == "_") else { break }
            let isSup = c[i] == "^"
            i += 1
            let arg = parseArg(c, &i, depth: depth + 1, steps: &steps)
            if isSup { sup = arg } else { sub = arg }
        }

        let defaultLimits: Bool = {
            if case .symbol(let s, _) = base {
                return s == "∑" || s == "∏" || s == "⋃" || s == "⋂" || s == "⨁" || s == "⨂" || limitWords.contains(s)
            }
            return false
        }()
        return .script(base: base, sup: sup, sub: sub, limitsStyle: explicitLimits ?? defaultLimits)
    }

    private static func parseArg(_ c: [Character], _ i: inout Int, depth: Int, steps: inout Int) -> MathNode {
        skipSpaces(c, &i)
        guard i < c.count, depth < maxDepth else { return .empty }
        if c[i] == "{" {
            i += 1
            return parseSequence(c, &i, stopTokens: ["}"], depth: depth + 1, steps: &steps)
        }
        return parseAtom(c, &i, depth: depth + 1, steps: &steps)
    }

    private static func parseAtom(_ c: [Character], _ i: inout Int, depth: Int, steps: inout Int) -> MathNode {
        skipSpaces(c, &i)
        guard i < c.count, depth < maxDepth else { return .empty }
        let ch = c[i]

        if ch == "{" {
            i += 1
            return parseSequence(c, &i, stopTokens: ["}"], depth: depth + 1, steps: &steps)
        }
        if ch == "\\" {
            return parseCommand(c, &i, depth: depth, steps: &steps)
        }
        if ch == "~" {
            i += 1
            return .space(0.25)
        }
        if ch == "'" {
            var primes = ""
            while i < c.count && c[i] == "'" { primes.append("′"); i += 1 }
            return .symbol(primes, style: .upright)
        }
        if ch.isNumber {
            var num = ""
            while i < c.count && (c[i].isNumber || c[i] == ".") { num.append(c[i]); i += 1 }
            return .symbol(num, style: .upright)
        }
        if ch.isLetter {
            i += 1
            return .symbol(String(ch), style: .italic)
        }
        if ch == "-" {
            i += 1
            return .symbol("−", style: .upright)
        }
        i += 1
        return .symbol(String(ch), style: .upright)
    }

    private static func parseCommand(_ c: [Character], _ i: inout Int, depth: Int, steps: inout Int) -> MathNode {
        i += 1 // '\'
        guard i < c.count else { return .empty }
        if !c[i].isLetter {
            let sym = String(c[i])
            i += 1
            if let sp = spaceCommands[sym] { return .space(sp) }
            if sym == "|" { return .symbol("‖", style: .upright) }
            return .symbol(InlineMath.symbols[sym] ?? sym, style: .upright)
        }

        var name = ""
        while i < c.count && c[i].isLetter { name.append(c[i]); i += 1 }
        if i < c.count && c[i] == "*" && (name == "begin" || name == "end" || name == "operatorname") {
            name.append("*")
            i += 1
        }

        if let sp = spaceCommands[name] { return .space(sp) }
        if ignoredCommands.contains(name) {
            if i < c.count && c[i] == "." { i += 1 }
            return .empty
        }
        if name == "frac" || name == "dfrac" || name == "tfrac" {
            let num = parseArg(c, &i, depth: depth + 1, steps: &steps)
            let den = parseArg(c, &i, depth: depth + 1, steps: &steps)
            return .fraction(num: num, den: den, barThickness: 1)
        }
        if name == "binom" || name == "dbinom" || name == "tbinom" {
            let n = parseArg(c, &i, depth: depth + 1, steps: &steps)
            let k = parseArg(c, &i, depth: depth + 1, steps: &steps)
            return .delimited(left: "(", body: .fraction(num: n, den: k, barThickness: 0), right: ")")
        }
        if name == "sqrt" {
            var index: MathNode? = nil
            skipSpaces(c, &i)
            if i < c.count && c[i] == "[" {
                i += 1
                var degChars: [Character] = []
                while i < c.count && c[i] != "]" { degChars.append(c[i]); i += 1 }
                if i < c.count && c[i] == "]" { i += 1 }
                var j = 0, subSteps = 0
                index = parseSequence(degChars, &j, stopTokens: [], depth: depth + 1, steps: &subSteps)
            }
            let rad = parseArg(c, &i, depth: depth + 1, steps: &steps)
            return .radical(index: index, radicand: rad)
        }
        if name == "left" {
            let leftDelim = parseDelimiterToken(c, &i)
            let body = parseSequence(c, &i, stopTokens: ["\\right"], depth: depth + 1, steps: &steps)
            var rightDelim = ""
            if matchCommandName(c, at: i) == "right" {
                i += "\\right".count
                rightDelim = parseDelimiterToken(c, &i)
            }
            return .delimited(left: leftDelim, body: body, right: rightDelim)
        }
        if name == "right" {
            _ = parseDelimiterToken(c, &i)
            return .empty
        }
        if name == "begin" {
            return parseEnvironment(c, &i, depth: depth + 1, steps: &steps)
        }
        if let acc = accents[name] {
            let body = parseArg(c, &i, depth: depth + 1, steps: &steps)
            return .accent(kind: acc, body: body)
        }
        if name == "overset" || name == "underset" {
            let scriptNode = parseArg(c, &i, depth: depth + 1, steps: &steps)
            let base = parseArg(c, &i, depth: depth + 1, steps: &steps)
            return .script(base: base, sup: name == "overset" ? scriptNode : nil,
                           sub: name == "underset" ? scriptNode : nil, limitsStyle: true)
        }
        if name == "mathbb" {
            let raw = extractRawArg(c, &i)
            let mapped = String(raw.map { blackboardLetters[$0].map(Character.init) ?? $0 })
            return .symbol(mapped, style: .upright)
        }
        if boldWrapperCommands.contains(name) {
            let raw = extractRawArg(c, &i)
            return .symbol(raw, style: .bold)
        }
        if textWrapperCommands.contains(name) || name == "mathcal" || name == "mathsf" || name == "mathtt" {
            let raw = extractRawArg(c, &i)
            return .symbol(raw, style: name == "mathrm" || name == "operatorname" ? .upright : .text)
        }
        if name == "pmod" {
            let arg = parseArg(c, &i, depth: depth + 1, steps: &steps)
            return .row([.space(0.35), .delimited(left: "(", body: .row([.symbol("mod ", style: .upright), arg]), right: ")")])
        }
        if let big = bigOps[name] {
            return .symbol(big, style: .upright)
        }
        if limitWords.contains(name) || uprightFunctions.contains(name) {
            return .symbol(name, style: .upright)
        }
        if let sym = InlineMath.symbols[name] {
            let style: MathFontStyle = sym.unicodeScalars.first.map { CharacterSet.letters.contains($0) && name.first?.isLowercase == true } == true ? .italic : .upright
            return .symbol(sym, style: style)
        }
        return .symbol(name, style: .upright)
    }

    private static func parseEnvironment(_ c: [Character], _ i: inout Int, depth: Int, steps: inout Int) -> MathNode {
        let envRaw = extractRawArg(c, &i)
        let env = envRaw.replacingOccurrences(of: "*", with: "")
        // Optional column alignment spec on `array` (e.g. `\begin{array}{cc}`).
        if env == "array" {
            skipSpaces(c, &i)
            if i < c.count && c[i] == "{" { _ = extractRawArg(c, &i) }
        }
        let kind: MatrixKind = {
            switch env {
            case "pmatrix": return .pmatrix
            case "bmatrix": return .bmatrix
            case "vmatrix": return .vmatrix
            case "Bmatrix": return .Bmatrix
            case "Vmatrix": return .Vmatrix
            case "cases": return .cases
            case "aligned", "align": return .aligned
            case "gathered", "equation", "gather": return .gathered
            default: return .matrix
            }
        }()

        var rows: [[MathNode]] = []
        while i < c.count && steps < maxIterations {
            steps += 1
            if matchCommandName(c, at: i) == "end" {
                i += "\\end".count
                _ = extractRawArg(c, &i)
                break
            }
            var cols: [MathNode] = []
            while i < c.count && steps < maxIterations {
                steps += 1
                let cell = parseSequence(c, &i, stopTokens: ["&", "\\\\", "\\end"], depth: depth + 1, steps: &steps)
                cols.append(cell)
                skipSpaces(c, &i)
                if i < c.count && c[i] == "&" {
                    i += 1
                    continue
                }
                break
            }
            rows.append(cols)
            skipSpaces(c, &i)
            if i + 1 < c.count && c[i] == "\\" && c[i + 1] == "\\" {
                i += 2
                // Optional spacing suffix like `[4pt]`
                skipSpaces(c, &i)
                if i < c.count && c[i] == "[" {
                    while i < c.count && c[i] != "]" { i += 1 }
                    if i < c.count && c[i] == "]" { i += 1 }
                }
                continue
            }
            if matchCommandName(c, at: i) == "end" {
                i += "\\end".count
                _ = extractRawArg(c, &i)
                break
            }
        }
        return .matrix(kind: kind, rows: rows.isEmpty ? [[.empty]] : rows)
    }

    // MARK: Helpers

    private static func parseDelimiterToken(_ c: [Character], _ i: inout Int) -> String {
        skipSpaces(c, &i)
        guard i < c.count else { return "" }
        if c[i] == "." { i += 1; return "" }
        if c[i] == "\\" {
            i += 1
            guard i < c.count else { return "" }
            if !c[i].isLetter {
                let s = String(c[i]); i += 1
                if s == "|" { return "‖" }
                return s
            }
            var cmd = ""
            while i < c.count && c[i].isLetter { cmd.append(c[i]); i += 1 }
            switch cmd {
            case "langle": return "⟨"
            case "rangle": return "⟩"
            case "lvert", "rvert": return "|"
            case "lVert", "rVert", "Vert": return "‖"
            case "lfloor": return "⌊"
            case "rfloor": return "⌋"
            case "lceil": return "⌈"
            case "rceil": return "⌉"
            case "lbrace": return "{"
            case "rbrace": return "}"
            default: return InlineMath.symbols[cmd] ?? cmd
            }
        }
        let s = String(c[i]); i += 1
        return s
    }

    private static func extractRawArg(_ c: [Character], _ i: inout Int) -> String {
        skipSpaces(c, &i)
        guard i < c.count else { return "" }
        if c[i] == "{" {
            i += 1
            var depth = 1
            var out = ""
            while i < c.count && depth > 0 {
                let ch = c[i]; i += 1
                if ch == "{" { depth += 1; out.append(ch) }
                else if ch == "}" { depth -= 1; if depth > 0 { out.append(ch) } }
                else { out.append(ch) }
            }
            return out
        }
        let ch = c[i]; i += 1
        return String(ch)
    }

    private static func skipSpaces(_ c: [Character], _ i: inout Int) {
        while i < c.count && (c[i] == " " || c[i] == "\t" || c[i] == "\n") { i += 1 }
    }

    private static func matchKeyword(_ c: [Character], from idx: Int, _ word: String) -> Bool {
        let w = Array(word)
        guard idx >= 0 && idx + w.count <= c.count else { return false }
        for k in 0..<w.count where c[idx + k] != w[k] { return false }
        let after = idx + w.count
        if after < c.count && c[after].isLetter { return false }
        return true
    }

    private static func matchCommandName(_ c: [Character], at idx: Int) -> String? {
        guard idx >= 0 && idx + 1 < c.count && c[idx] == "\\" && c[idx + 1].isLetter else { return nil }
        var j = idx + 1
        var s = ""
        while j < c.count && c[j].isLetter { s.append(c[j]); j += 1 }
        return s
    }

    private static func simplify(_ items: [MathNode]) -> MathNode {
        let nonEmpty = items.filter { $0 != .empty }
        if nonEmpty.isEmpty { return .empty }
        if nonEmpty.count == 1 { return nonEmpty[0] }
        return .row(nonEmpty)
    }
}
