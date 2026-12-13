import AppKit
import SwiftUI

/// Luxury black/white + strategic crimson design tokens and Antigravity-prioritized typography.
enum Theme {
    // MARK: Color helpers

    static func dynamic(dark: UInt32, light: UInt32, darkAlpha: CGFloat = 1, lightAlpha: CGFloat = 1) -> Color {
        Color(nsColor: dynamicNS(dark: dark, light: light, darkAlpha: darkAlpha, lightAlpha: lightAlpha))
    }

    static func dynamicNS(dark: UInt32, light: UInt32, darkAlpha: CGFloat = 1, lightAlpha: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? NSColor(hex: dark, alpha: darkAlpha) : NSColor(hex: light, alpha: lightAlpha)
        }
    }

    // MARK: Surfaces (neutral obsidian/charcoal in dark mode; warm bone/white in light mode)

    static let canvasBackground = dynamic(dark: 0x0E0E0F, light: 0xF5F5F3)
    static let canvasBackgroundNS = dynamicNS(dark: 0x0E0E0F, light: 0xF5F5F3)
    static let pageBackground = dynamic(dark: 0x111112, light: 0xFAF9F7)
    static let sidebarBackground = dynamic(dark: 0x151516, light: 0xEFEFEB)
    static let toolbarBackground = dynamic(dark: 0x111112, light: 0xF3F2EE)
    static let cardBackground = dynamic(dark: 0x18181A, light: 0xFFFFFF)
    static let cardBorder = dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.08, lightAlpha: 0.09)
    static let cardBorderSelected = dynamic(dark: 0xE53935, light: 0xC62020, darkAlpha: 0.80, lightAlpha: 0.82)
    static let subtleFill = dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.055, lightAlpha: 0.045)
    static let sidebarSelected = dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.09, lightAlpha: 0.07)
    static let composerSurface = dynamic(dark: 0x1A1A1C, light: 0xFFFFFF)
    static let composerBorder = dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.11, lightAlpha: 0.11)
    static let sendButtonBackground = dynamic(dark: 0xF2F2F4, light: 0x141416)
    static let sendButtonForeground = dynamic(dark: 0x0E0E0F, light: 0xFFFFFF)
    static let codeBackground = dynamic(dark: 0x0B0B0C, light: 0xF2F1ED)
    static let divider = dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.08, lightAlpha: 0.08)
    static let dotGrid = dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.055, lightAlpha: 0.055)

    // MARK: Floating popovers & palette

    static let popoverBackground = dynamic(dark: 0x1C1C1E, light: 0xFFFFFF)
    static let popoverBorder = dynamic(dark: 0xFFFFFF, light: 0x231E14, darkAlpha: 0.10, lightAlpha: 0.10)
    static let popoverHover = dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.07, lightAlpha: 0.05)
    static let popoverSelected = dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.09, lightAlpha: 0.07)
    static let hairline = dynamic(dark: 0xFFFFFF, light: 0x231E14, darkAlpha: 0.08, lightAlpha: 0.09)
    static let hairlineHover = dynamic(dark: 0xFFFFFF, light: 0x231E14, darkAlpha: 0.15, lightAlpha: 0.16)

    // MARK: Rich text (inline code + file chips)

    static let inlineCodeText = dynamic(dark: 0xE5C07B, light: 0x9A5B13)
    static let inlineCodeFill = dynamic(dark: 0x242428, light: 0xEFECE4)
    static let inlineCodeBorder = dynamic(dark: 0xFFFFFF, light: 0x231E14, darkAlpha: 0.06, lightAlpha: 0.07)
    static let fileChipLink = dynamic(dark: 0x6EA8FE, light: 0x2563EB)
    static let mathText = dynamic(dark: 0xD7DAE2, light: 0x2A2B30)

    // MARK: Syntax highlighting

    static let codeBlockBackground = dynamic(dark: 0x0B0B0C, light: 0xF2F1ED)
    static let codeHeaderBackground = dynamic(dark: 0xFFFFFF, light: 0x231E14, darkAlpha: 0.035, lightAlpha: 0.04)
    static let codePlain = dynamic(dark: 0xD4D7DE, light: 0x24292F)
    static let codeKeyword = dynamic(dark: 0xC678DD, light: 0x8250DF)
    static let codeType = dynamic(dark: 0xE5C07B, light: 0x953800)
    static let codeString = dynamic(dark: 0x98C379, light: 0x116329)
    static let codeNumber = dynamic(dark: 0xD19A66, light: 0x0550AE)
    static let codeFunction = dynamic(dark: 0x61AFEF, light: 0x0550AE)
    static let codeComment = dynamic(dark: 0x6C7382, light: 0x6E7781)
    static let codeAttribute = dynamic(dark: 0x56B6C2, light: 0x0A7EA4)
    static let codeRemoved = dynamic(dark: 0xE06C75, light: 0xB42318)

    // MARK: Callouts

    private static let noteCalloutColor = dynamic(dark: 0x6EA8FE, light: 0x2563EB)
    private static let tipCalloutColor = dynamic(dark: 0x4CC38A, light: 0x1A7F4B)
    private static let importantCalloutColor = dynamic(dark: 0xA78BFA, light: 0x7C3AED)
    private static let warningCalloutColor = dynamic(dark: 0xEAB308, light: 0xA16207)
    private static let cautionCalloutColor = dynamic(dark: 0xE53935, light: 0xC62020)

    static func calloutColor(_ kind: CalloutKind) -> Color {
        switch kind {
        case .note: return noteCalloutColor
        case .tip: return tipCalloutColor
        case .important: return importantCalloutColor
        case .warning: return warningCalloutColor
        case .caution: return cautionCalloutColor
        }
    }

    // MARK: Card colors

    struct CardTint {
        let fill: Color
        let border: Color
        let borderSelected: Color
        let accent: Color
    }

    static func cardAccentHex(_ c: CardColor) -> UInt32 {
        switch c {
        case .default: return 0xE53935
        case .indigo: return 0x7C8CFF
        case .terracotta: return 0xE0845C
        case .emerald: return 0x4CC38A
        case .amber: return 0xEAB308
        case .rose: return 0xF472B6
        case .violet: return 0xA78BFA
        case .slate: return 0x94A3B8
        }
    }

    private static let cardTints: [CardColor: CardTint] = {
        var out: [CardColor: CardTint] = [:]
        for c in CardColor.allCases where c != .default {
            let hex = cardAccentHex(c)
            out[c] = CardTint(fill: dynamic(dark: hex, light: hex, darkAlpha: 0.11, lightAlpha: 0.08),
                              border: dynamic(dark: hex, light: hex, darkAlpha: 0.36, lightAlpha: 0.30),
                              borderSelected: dynamic(dark: hex, light: hex, darkAlpha: 0.90, lightAlpha: 0.85),
                              accent: dynamic(dark: hex, light: hex))
        }
        return out
    }()

    /// `nil` for `.default` (the card keeps its neutral surface).
    static func cardTint(_ c: CardColor) -> CardTint? { cardTints[c] }
    static func cardSwatch(_ c: CardColor) -> Color { cardTints[c]?.accent ?? cardBackground }

    // MARK: Text

    static let textPrimary = dynamic(dark: 0xF1F1F3, light: 0x141416)
    static let textSecondary = dynamic(dark: 0xA0A0A8, light: 0x5A5A62)
    static let textTertiary = dynamic(dark: 0x6E6E76, light: 0x8A8A92)

    // MARK: Accents (luxury B&W base + restrained crimson for important focus/action signals)

    static let antigravity = dynamic(dark: 0xE5E5EA, light: 0x242428)
    static let claude = dynamic(dark: 0xE0845C, light: 0xC8643C)
    static let accent = dynamic(dark: 0xE53935, light: 0xC62020)
    static let edge = dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.16, lightAlpha: 0.18)
    static let edgeActive = dynamic(dark: 0xE53935, light: 0xC62020, darkAlpha: 0.72, lightAlpha: 0.72)
    static let warning = dynamic(dark: 0xF2B451, light: 0xB7791F)
    static let warningFill = dynamic(dark: 0xF2B451, light: 0xF2B451, darkAlpha: 0.10, lightAlpha: 0.16)
    static let danger = dynamic(dark: 0xEF4444, light: 0xC62020)
    static let success = dynamic(dark: 0x6FCF97, light: 0x2E9B5E)
    static let diffAdded = dynamic(dark: 0x2EA043, light: 0x2EA043, darkAlpha: 0.18, lightAlpha: 0.14)
    static let diffRemoved = dynamic(dark: 0xF85149, light: 0xF85149, darkAlpha: 0.18, lightAlpha: 0.12)

    static func agentColor(_ p: AgentProvider) -> Color {
        switch p {
        case .antigravity: return antigravity
        case .claude: return claude
        case .codex: return textPrimary
        }
    }

    // MARK: Typography & metrics (Antigravity-prioritized geometric sans + JetBrains Mono)

    private static let fontLock = NSLock()
    private static var _useSystemFont: Bool = false
    static var useSystemFont: Bool {
        get {
            fontLock.lock(); defer { fontLock.unlock() }
            return _useSystemFont
        }
        set {
            fontLock.lock(); defer { fontLock.unlock() }
            _useSystemFont = newValue
        }
    }

    static let resolvedUIFontFamily: String? = {
        let available = Set(NSFontManager.shared.availableFontFamilies)
        let preferred = [
            "Google Sans Text",
            "Google Sans",
            "Google Sans Flex",
            "Inter",
            "Plus Jakarta Sans",
            "DM Sans",
            "Avenir Next",
        ]
        return preferred.first { available.contains($0) }
    }()

    static let resolvedMonoFamily: String? = {
        let available = Set(NSFontManager.shared.availableFontFamilies)
        let preferred = ["JetBrains Mono", "JetBrains Mono NL"]
        return preferred.first { available.contains($0) }
    }()

    private static let cachedUIFontNames: [Int: String] = {
        guard let family = resolvedUIFontFamily else { return [:] }
        if family == "Avenir Next" {
            return [
                0: "AvenirNext-Regular",
                1: "AvenirNext-Medium",
                2: "AvenirNext-DemiBold",
                3: "AvenirNext-Bold"
            ]
        }
        var map: [Int: String] = [:]
        for (bucket, weight) in [(0, NSFont.Weight.regular), (1, .medium), (2, .semibold), (3, .bold)] {
            if let f = resolveNSFont(family: family, size: 13, weight: weight) {
                map[bucket] = f.fontName
            }
        }
        return map
    }()

    private static let cachedMonoFontNames: [Int: String] = {
        guard let family = resolvedMonoFamily, family.hasPrefix("JetBrains Mono") else { return [:] }
        var map: [Int: String] = [:]
        for (bucket, suffix) in [(0, "Regular"), (1, "Medium"), (2, "SemiBold"), (3, "Bold")] {
            let psName = family == "JetBrains Mono NL" ? "JetBrainsMonoNL-\(suffix)" : "JetBrainsMono-\(suffix)"
            if NSFont(name: psName, size: 12.5) != nil {
                map[bucket] = psName
            }
        }
        return map
    }()

    private static func weightBucket(_ weight: Font.Weight) -> Int {
        switch weight {
        case .bold, .heavy, .black: return 3
        case .semibold: return 2
        case .medium: return 1
        default: return 0
        }
    }

    private static func weightBucket(_ weight: NSFont.Weight) -> Int {
        if weight >= .bold { return 3 }
        if weight >= .semibold { return 2 }
        if weight >= .medium { return 1 }
        return 0
    }

    static func font(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        guard !useSystemFont, let family = resolvedUIFontFamily else {
            return .system(size: size, weight: weight)
        }
        if let name = cachedUIFontNames[weightBucket(weight)] {
            return Font.custom(name, size: size)
        }
        return Font.custom(family, size: size).weight(weight)
    }

    static func nsFont(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        guard !useSystemFont, resolvedUIFontFamily != nil else {
            return .systemFont(ofSize: size, weight: weight)
        }
        if let name = cachedUIFontNames[weightBucket(weight)], let f = NSFont(name: name, size: size) {
            return f
        }
        return .systemFont(ofSize: size, weight: weight)
    }

    static func monoFont(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        guard !useSystemFont, resolvedMonoFamily != nil else {
            return .system(size: size, weight: weight, design: .monospaced)
        }
        if let psName = cachedMonoFontNames[weightBucket(weight)] {
            return Font.custom(psName, size: size)
        }
        return .system(size: size, weight: weight, design: .monospaced)
    }

    private static func avenirNextPostScriptName(for weight: Font.Weight) -> String {
        switch weight {
        case .bold, .heavy, .black: return "AvenirNext-Bold"
        case .semibold: return "AvenirNext-DemiBold"
        case .medium: return "AvenirNext-Medium"
        default: return "AvenirNext-Regular"
        }
    }

    private static func avenirNextPostScriptName(for weight: NSFont.Weight) -> String {
        if weight >= .bold { return "AvenirNext-Bold" }
        if weight >= .semibold { return "AvenirNext-DemiBold" }
        if weight >= .medium { return "AvenirNext-Medium" }
        return "AvenirNext-Regular"
    }

    private static func nsFontWeight(from weight: Font.Weight) -> NSFont.Weight {
        switch weight {
        case .ultraLight: return .ultraLight
        case .thin: return .thin
        case .light: return .light
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        case .black: return .black
        default: return .regular
        }
    }

    private static func resolveNSFont(family: String, size: CGFloat, weight: NSFont.Weight) -> NSFont? {
        let appleWeight: Int
        if weight >= .bold { appleWeight = 9 }
        else if weight >= .semibold { appleWeight = 8 }
        else if weight >= .medium { appleWeight = 6 }
        else if weight <= .light { appleWeight = 3 }
        else { appleWeight = 5 }
        return NSFontManager.shared.font(withFamily: family, traits: [], weight: appleWeight, size: size)
    }

    static let bodySize: CGFloat = 15
    /// Body line spacing for comfortable reading rhythm.
    static let bodyLineSpacing: CGFloat = 15 * 1.55 - 18
    static let readingWidth: CGFloat = 740
    static let cardRadius: CGFloat = 14
    static let toolbarHeight: CGFloat = 52
    static let sidebarWidth: CGFloat = 252

    static var mono: Font { monoFont(12.5, weight: .regular) }
    static var monoNS: NSFont {
        if !useSystemFont, let psName = cachedMonoFontNames[0], let f = NSFont(name: psName, size: 12.5) {
            return f
        }
        return NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255
        let g = CGFloat((hex >> 8) & 0xFF) / 255
        let b = CGFloat(hex & 0xFF) / 255
        self.init(srgbRed: r, green: g, blue: b, alpha: alpha)
    }
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

func clamp<T: Comparable>(_ v: T, _ lo: T, _ hi: T) -> T { min(max(v, lo), hi) }
func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
func lerpRect(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
    CGRect(x: lerp(a.minX, b.minX, t), y: lerp(a.minY, b.minY, t),
           width: lerp(a.width, b.width, t), height: lerp(a.height, b.height, t))
}
