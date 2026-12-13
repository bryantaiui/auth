import SwiftUI

/// Bespoke vector brand icons for Antigravity, Gemini, Claude, and Auth's ribbon-A logo.
struct AgentIconView: View {
    let provider: AgentProvider
    var size: CGFloat = 14

    var body: some View {
        switch provider {
        case .antigravity: AntigravityIcon(size: size)
        case .claude: ClaudeIcon(size: size)
        case .codex: Image(systemName: "chevron.left.forwardslash.chevron.right").font(.system(size: size, weight: .semibold))
        }
    }
}

/// Model-aware icon for unified model pickers (Gemini 4-point sparkle, Claude sunburst, or Orchestrator indent).
struct ModelIconView: View {
    let provider: AgentProvider
    var modelValue: String?
    var modelName: String?
    var size: CGFloat = 15

    var body: some View {
        let key = ((modelValue ?? "") + " " + (modelName ?? "")).lowercased()
        if key.contains("orchestrator") {
            Color.clear.frame(width: size, height: size)
        } else if key.contains("claude") || key.contains("opus") || key.contains("sonnet") || key.contains("haiku") || key.contains("fable") {
            ClaudeIcon(size: size)
        } else if key.contains("gemini") || key.contains("flash") || key.contains("hydrogen") || key.contains("carbon") || key.contains("neon") || key.contains("argon") {
            GeminiSparkleIcon(size: size)
        } else {
            AgentIconView(provider: provider, size: size)
        }
    }
}

/// Subtle folded-ribbon "A" logo mark derived from Auth's app icon.
struct AuthLogoMark: View {
    enum Style {
        case subtleMonochrome
        case subtleCrimson
    }

    var size: CGFloat = 48
    var style: Style = .subtleMonochrome

    var body: some View {
        ZStack {
            AuthRibbonLegsShape()
                .stroke(
                    legsFill,
                    style: StrokeStyle(lineWidth: size * 0.145, lineCap: .round, lineJoin: .round)
                )
            AuthRibbonLoopShape()
                .stroke(
                    loopFill,
                    style: StrokeStyle(lineWidth: size * 0.135, lineCap: .round, lineJoin: .round)
                )
        }
        .frame(width: size, height: size)
    }

    private var legsFill: LinearGradient {
        switch style {
        case .subtleMonochrome:
            return LinearGradient(
                colors: [Color.primary.opacity(0.24), Color.primary.opacity(0.11)],
                startPoint: .top,
                endPoint: .bottom
            )
        case .subtleCrimson:
            return LinearGradient(
                colors: [Theme.accent, Theme.accent.opacity(0.76)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    private var loopFill: LinearGradient {
        switch style {
        case .subtleMonochrome:
            return LinearGradient(
                colors: [Color.primary.opacity(0.18), Color.primary.opacity(0.08)],
                startPoint: .leading,
                endPoint: .trailing
            )
        case .subtleCrimson:
            return LinearGradient(
                colors: [Theme.accent.opacity(0.82), Theme.accent],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
    }
}

struct AuthRibbonLegsShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: w * 0.22, y: h * 0.80))
        p.addLine(to: CGPoint(x: w * 0.45, y: h * 0.18))
        p.addQuadCurve(to: CGPoint(x: w * 0.55, y: h * 0.18), control: CGPoint(x: w * 0.50, y: h * 0.13))
        p.addLine(to: CGPoint(x: w * 0.78, y: h * 0.80))
        return p
    }
}

struct AuthRibbonLoopShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: w * 0.20, y: h * 0.78))
        p.addCurve(to: CGPoint(x: w * 0.84, y: h * 0.56),
                   control1: CGPoint(x: w * 0.36, y: h * 0.82),
                   control2: CGPoint(x: w * 0.74, y: h * 0.70))
        p.addCurve(to: CGPoint(x: w * 0.50, y: h * 0.43),
                   control1: CGPoint(x: w * 0.90, y: h * 0.45),
                   control2: CGPoint(x: w * 0.68, y: h * 0.40))
        p.addCurve(to: CGPoint(x: w * 0.16, y: h * 0.56),
                   control1: CGPoint(x: w * 0.32, y: h * 0.47),
                   control2: CGPoint(x: w * 0.10, y: h * 0.45))
        p.addCurve(to: CGPoint(x: w * 0.80, y: h * 0.78),
                   control1: CGPoint(x: w * 0.24, y: h * 0.70),
                   control2: CGPoint(x: w * 0.64, y: h * 0.82))
        return p
    }
}

/// 4-point Gemini sparkle icon (matching Antigravity's model dropdown).
struct GeminiSparkleIcon: View {
    var size: CGFloat = 15

    var body: some View {
        FourPointSparkShape()
            .fill(
                AngularGradient(
                    colors: [
                        Color(nsColor: NSColor(hex: 0x4285F4)),
                        Color(nsColor: NSColor(hex: 0x34A853)),
                        Color(nsColor: NSColor(hex: 0xFBBC05)),
                        Color(nsColor: NSColor(hex: 0xEA4335)),
                        Color(nsColor: NSColor(hex: 0x4285F4)),
                    ],
                    center: .center
                )
            )
            .frame(width: size, height: size)
    }
}

struct FourPointSparkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let cy = rect.midY
        let r = min(rect.width, rect.height) * 0.48
        let c = r * 0.22
        var p = Path()
        p.move(to: CGPoint(x: cx, y: cy - r))
        p.addQuadCurve(to: CGPoint(x: cx + r, y: cy), control: CGPoint(x: cx + c, y: cy - c))
        p.addQuadCurve(to: CGPoint(x: cx, y: cy + r), control: CGPoint(x: cx + c, y: cy + c))
        p.addQuadCurve(to: CGPoint(x: cx - r, y: cy), control: CGPoint(x: cx - c, y: cy + c))
        p.addQuadCurve(to: CGPoint(x: cx, y: cy - r), control: CGPoint(x: cx - c, y: cy - c))
        p.closeSubpath()
        return p
    }
}

/// Sculpted modern delta / arch mark inspired by Antigravity.
struct AntigravityIcon: View {
    var size: CGFloat = 14

    var body: some View {
        AntigravityMarkShape()
            .fill(
                LinearGradient(
                    colors: [Color(nsColor: NSColor(hex: 0x6E7BF2)), Color(nsColor: NSColor(hex: 0x38BDF8))],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .frame(width: size, height: size)
    }
}

struct AntigravityMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var p = Path()
        // Outer sculpted arch / delta rising to a soft peak.
        p.move(to: CGPoint(x: w * 0.50, y: h * 0.06))
        p.addCurve(
            to: CGPoint(x: w * 0.90, y: h * 0.88),
            control1: CGPoint(x: w * 0.68, y: h * 0.28),
            control2: CGPoint(x: w * 0.83, y: h * 0.62)
        )
        p.addQuadCurve(
            to: CGPoint(x: w * 0.72, y: h * 0.90),
            control: CGPoint(x: w * 0.84, y: h * 0.94)
        )
        p.addCurve(
            to: CGPoint(x: w * 0.50, y: h * 0.42),
            control1: CGPoint(x: w * 0.65, y: h * 0.72),
            control2: CGPoint(x: w * 0.57, y: h * 0.52)
        )
        p.addCurve(
            to: CGPoint(x: w * 0.28, y: h * 0.90),
            control1: CGPoint(x: w * 0.43, y: h * 0.52),
            control2: CGPoint(x: w * 0.35, y: h * 0.72)
        )
        p.addQuadCurve(
            to: CGPoint(x: w * 0.10, y: h * 0.88),
            control: CGPoint(x: w * 0.16, y: h * 0.94)
        )
        p.addCurve(
            to: CGPoint(x: w * 0.50, y: h * 0.06),
            control1: CGPoint(x: w * 0.17, y: h * 0.62),
            control2: CGPoint(x: w * 0.32, y: h * 0.28)
        )
        p.closeSubpath()
        return p
    }
}

/// 12-ray warm sunburst / spark emblem inspired by Claude.
struct ClaudeIcon: View {
    var size: CGFloat = 14

    var body: some View {
        ClaudeSparkShape()
            .fill(Theme.claude)
            .frame(width: size, height: size)
    }
}

struct ClaudeSparkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let cy = rect.midY
        let rOuter = min(rect.width, rect.height) * 0.48
        let rInner = rOuter * 0.28
        let rays = 12
        var p = Path()
        for i in 0..<rays {
            let baseAngle = (Double(i) / Double(rays)) * (.pi * 2) - .pi / 2
            let halfTip = 0.095
            let halfBase = 0.145
            let a0 = baseAngle - halfBase
            let a1 = baseAngle - halfTip
            let a2 = baseAngle + halfTip
            let a3 = baseAngle + halfBase

            let p0 = CGPoint(x: cx + CGFloat(cos(a0)) * rInner, y: cy + CGFloat(sin(a0)) * rInner)
            let p1 = CGPoint(x: cx + CGFloat(cos(a1)) * rOuter, y: cy + CGFloat(sin(a1)) * rOuter)
            let p2 = CGPoint(x: cx + CGFloat(cos(a2)) * rOuter, y: cy + CGFloat(sin(a2)) * rOuter)
            let p3 = CGPoint(x: cx + CGFloat(cos(a3)) * rInner, y: cy + CGFloat(sin(a3)) * rInner)

            p.move(to: p0)
            p.addLine(to: p1)
            p.addLine(to: p2)
            p.addLine(to: p3)
            p.closeSubpath()
        }
        p.addEllipse(in: CGRect(x: cx - rInner * 1.1, y: cy - rInner * 1.1, width: rInner * 2.2, height: rInner * 2.2))
        return p
    }
}
