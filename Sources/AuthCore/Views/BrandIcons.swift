import SwiftUI

/// Bespoke vector brand icons for Antigravity and Claude.
struct AgentIconView: View {
    let provider: AgentProvider
    var size: CGFloat = 14

    var body: some View {
        switch provider {
        case .antigravity: AntigravityIcon(size: size)
        case .claude: ClaudeIcon(size: size)
        }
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
