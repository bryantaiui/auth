import AppKit
import SwiftUI

/// Centered display math block (`$$…$$`, `\[…\]`, `\begin{aligned}`) rendered natively with
/// `STIXTwoMath` via `MathTypesetter`, horizontal scroll for wide derivations, and Copy LaTeX button.
struct MathBlockView: View {
    @Environment(\.colorScheme) private var colorScheme
    let tex: String
    var bodySize: CGFloat = Theme.bodySize
    var allowHorizontalScroll: Bool = true

    @State private var hovering = false

    var body: some View {
        let isDark = colorScheme == .dark
        ZStack(alignment: .topTrailing) {
            MathRenderedContent(tex: tex, bodySize: bodySize, allowHorizontalScroll: allowHorizontalScroll, isDark: isDark)
                .equatable()

            if hovering {
                MathCopyButton(tex: tex)
                    .padding(6)
                    .transition(.opacity)
            }
        }
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.subtleFill.opacity(0.7)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.hairline))
        .onHover { hovering = $0 }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct MathRenderedContent: View, Equatable {
    let tex: String
    let bodySize: CGFloat
    let allowHorizontalScroll: Bool
    let isDark: Bool

    var body: some View {
        let rendered = MathTypesetter.render(tex: tex, fontSize: max(14, bodySize * 1.12), display: true, isDark: isDark)
        if allowHorizontalScroll {
            ScrollView(.horizontal, showsIndicators: false) {
                Image(nsImage: rendered.image)
                    .interpolation(.high)
                    .frame(width: rendered.size.width, height: rendered.size.height)
                    .padding(.vertical, 12)
                    .padding(.horizontal, 16)
                    .frame(minWidth: 120)
            }
            .frame(maxWidth: .infinity)
        } else {
            Image(nsImage: rendered.image)
                .interpolation(.high)
                .frame(width: rendered.size.width, height: rendered.size.height)
                .padding(.vertical, 12)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity)
                .clipped()
        }
    }
}

private struct MathCopyButton: View {
    let tex: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(tex, forType: .string)
            withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { copied = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) {
                withAnimation(.easeOut(duration: 0.2)) { copied = false }
            }
        } label: {
            Label(copied ? "Copied" : "LaTeX", systemImage: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(copied ? Theme.success : Theme.textSecondary)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(Capsule().fill(Theme.cardBackground.opacity(0.92)))
                .overlay(Capsule().strokeBorder(Theme.cardBorder))
        }
        .buttonStyle(.plain)
    }
}
