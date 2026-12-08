import CoreGraphics
import Foundation

enum MathFontStyle: Equatable, Sendable {
    case italic
    case upright
    case bold
    case text
}

enum MatrixKind: String, Equatable, Sendable {
    case matrix, pmatrix, bmatrix, vmatrix, Bmatrix, Vmatrix, cases, aligned, gathered

    var delimiters: (left: String, right: String) {
        switch self {
        case .matrix, .aligned, .gathered: return ("", "")
        case .pmatrix: return ("(", ")")
        case .bmatrix: return ("[", "]")
        case .vmatrix: return ("|", "|")
        case .Bmatrix: return ("{", "}")
        case .Vmatrix: return ("‖", "‖")
        case .cases: return ("{", "")
        }
    }
}

enum MathAccentKind: String, Equatable, Sendable {
    case vec, hat, bar, overline, underline, tilde, dot, ddot
}

indirect enum MathNode: Equatable, Sendable {
    case empty
    case symbol(String, style: MathFontStyle)
    case row([MathNode])
    case fraction(num: MathNode, den: MathNode, barThickness: CGFloat)
    case script(base: MathNode, sup: MathNode?, sub: MathNode?, limitsStyle: Bool)
    case radical(index: MathNode?, radicand: MathNode)
    case delimited(left: String, body: MathNode, right: String)
    case matrix(kind: MatrixKind, rows: [[MathNode]])
    case accent(kind: MathAccentKind, body: MathNode)
    case space(CGFloat)
}

/// Detects whether an inline TeX snippet needs full 2D box-model typesetting vs fast serif inline styling.
enum MathSyntaxDetector {
    private static let triggers = [
        "\\frac", "\\dfrac", "\\tfrac", "\\binom", "\\sqrt",
        "\\sum", "\\prod", "\\int", "\\iint", "\\iiint", "\\oint",
        "\\lim", "\\bigcup", "\\bigcap", "\\bigoplus", "\\bigotimes",
        "\\begin", "\\vec", "\\hat", "\\widehat", "\\bar", "\\overline",
        "\\underline", "\\tilde", "\\widetilde", "\\dot", "\\ddot",
        "\\overset", "\\underset", "\\left", "\\right"
    ]

    static func needs2DRender(_ tex: String) -> Bool {
        for t in triggers where tex.contains(t) { return true }
        // Simultaneous subscript + superscript (e.g. x_i^2) or braced scripts (a_{n+1}).
        if tex.contains("^") && tex.contains("_") { return true }
        if tex.contains("^{") || tex.contains("_{") { return true }
        return false
    }
}
