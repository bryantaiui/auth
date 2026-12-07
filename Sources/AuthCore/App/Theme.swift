import AppKit
import SwiftUI

/// Eye-comfort design tokens. Every color adapts to Dark/Light appearance.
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

    // MARK: Surfaces

    static let canvasBackground = dynamic(dark: 0x111215, light: 0xF4F3EE)
    static let canvasBackgroundNS = dynamicNS(dark: 0x111215, light: 0xF4F3EE)
    static let pageBackground = dynamic(dark: 0x15161A, light: 0xFAF9F5)
    static let sidebarBackground = dynamic(dark: 0x16171B, light: 0xECEAE2)
    static let toolbarBackground = dynamic(dark: 0x15161A, light: 0xF2F0E8)
    static let cardBackground = dynamic(dark: 0x1C1E24, light: 0xFFFFFF)
    static let cardBorder = dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.08, lightAlpha: 0.09)
    static let cardBorderSelected = dynamic(dark: 0x8EA2FF, light: 0x4B5FD6, darkAlpha: 0.85, lightAlpha: 0.85)
    static let subtleFill = dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.055, lightAlpha: 0.045)
    static let codeBackground = dynamic(dark: 0x101114, light: 0xF0EEE7)
    static let divider = dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.08, lightAlpha: 0.08)
    static let dotGrid = dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.06, lightAlpha: 0.06)

    // MARK: Floating popovers & palette

    static let popoverBackground = dynamic(dark: 0x1E2028, light: 0xFFFFFF)
    static let popoverBorder = dynamic(dark: 0xFFFFFF, light: 0x231E14, darkAlpha: 0.10, lightAlpha: 0.10)
    static let popoverHover = dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.07, lightAlpha: 0.05)
    static let popoverSelected = dynamic(dark: 0x7C8CFF, light: 0x4F5FD9, darkAlpha: 0.16, lightAlpha: 0.10)
    static let hairline = dynamic(dark: 0xFFFFFF, light: 0x231E14, darkAlpha: 0.08, lightAlpha: 0.09)
    static let hairlineHover = dynamic(dark: 0xFFFFFF, light: 0x231E14, darkAlpha: 0.15, lightAlpha: 0.16)

    // MARK: Rich text (Antigravity-style inline code + file chips)

    static let inlineCodeText = dynamic(dark: 0xE5C07B, light: 0x9A5B13)
    static let inlineCodeFill = dynamic(dark: 0x262932, light: 0xEFECE3)
    static let inlineCodeBorder = dynamic(dark: 0xFFFFFF, light: 0x231E14, darkAlpha: 0.06, lightAlpha: 0.07)
    static let fileChipLink = dynamic(dark: 0x6EA8FE, light: 0x2563EB)
    static let mathText = dynamic(dark: 0xD7DAE2, light: 0x2A2B30)

    // MARK: Syntax highlighting

    static let codeBlockBackground = dynamic(dark: 0x0F1115, light: 0xF5F3EC)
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

    static func calloutColor(_ kind: CalloutKind) -> Color {
        switch kind {
        case .note: return dynamic(dark: 0x6EA8FE, light: 0x2563EB)
        case .tip: return dynamic(dark: 0x4CC38A, light: 0x1A7F4B)
        case .important: return dynamic(dark: 0xA78BFA, light: 0x7C3AED)
        case .warning: return dynamic(dark: 0xEAB308, light: 0xA16207)
        case .caution: return dynamic(dark: 0xF07171, light: 0xC53A3A)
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
        case .default: return 0x8EA2FF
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

    static let textPrimary = dynamic(dark: 0xE6E7EA, light: 0x1D1E22)
    static let textSecondary = dynamic(dark: 0xA3A6AE, light: 0x5B5F69)
    static let textTertiary = dynamic(dark: 0x71747C, light: 0x8A8E98)

    // MARK: Accents

    static let antigravity = dynamic(dark: 0x7C8CFF, light: 0x4F5FD9)
    static let claude = dynamic(dark: 0xE0845C, light: 0xC8643C)
    static let accent = dynamic(dark: 0x8EA2FF, light: 0x4B5FD6)
    static let edge = dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.16, lightAlpha: 0.18)
    static let edgeActive = dynamic(dark: 0x8EA2FF, light: 0x4B5FD6, darkAlpha: 0.75, lightAlpha: 0.75)
    static let warning = dynamic(dark: 0xF2B451, light: 0xB7791F)
    static let warningFill = dynamic(dark: 0xF2B451, light: 0xF2B451, darkAlpha: 0.10, lightAlpha: 0.16)
    static let danger = dynamic(dark: 0xF07171, light: 0xC53A3A)
    static let success = dynamic(dark: 0x6FCF97, light: 0x2E9B5E)
    static let diffAdded = dynamic(dark: 0x2EA043, light: 0x2EA043, darkAlpha: 0.18, lightAlpha: 0.14)
    static let diffRemoved = dynamic(dark: 0xF85149, light: 0xF85149, darkAlpha: 0.18, lightAlpha: 0.12)

    static func agentColor(_ p: AgentProvider) -> Color { p == .antigravity ? antigravity : claude }

    // MARK: Typography & metrics

    static let bodySize: CGFloat = 15
    /// SF Pro 15pt has a natural line height of ~18pt; +5.25pt gives the 1.55 reading rhythm.
    static let bodyLineSpacing: CGFloat = 15 * 1.55 - 18
    static let readingWidth: CGFloat = 740
    static let cardRadius: CGFloat = 14
    static let toolbarHeight: CGFloat = 52
    static let sidebarWidth: CGFloat = 248

    static let mono = Font.system(size: 12.5, design: .monospaced)
    static let monoNS = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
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
