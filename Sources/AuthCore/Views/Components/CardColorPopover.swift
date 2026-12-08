import SwiftUI

/// 8-swatch card color picker with "Apply to Branch" (tints the card and all of its descendants).
struct CardColorPopover: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    let blockId: UUID
    let current: CardColor
    var onDone: () -> Void

    @State private var hovered: CardColor?

    var body: some View {
        let hasDescendants = (session.activeCanvas?.subtreeIds(of: blockId).count ?? 1) > 1
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Card Color")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Text((hovered ?? current).label)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 4)

            LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 8), count: 4), spacing: 8) {
                ForEach(CardColor.allCases) { c in swatch(c) }
            }
            .padding(.horizontal, 2)

            PopoverDivider()
            PopoverRow(title: "Apply \(current.label) to Branch",
                       subtitle: hasDescendants ? "Tint this card and every descendant" : "This card has no descendants yet",
                       action: {
                           session.setCardColor(blockId, color: current, includeDescendants: true)
                           onDone()
                       }) {
                Image(systemName: "arrow.triangle.branch").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            .disabled(!hasDescendants)
            .opacity(hasDescendants ? 1 : 0.5)
        }
        .padding(4)
        .frame(width: 168)
    }

    private func swatch(_ c: CardColor) -> some View {
        Button {
            session.setCardColor(blockId, color: c)
        } label: {
            ZStack {
                if c == .default {
                    Circle().fill(Theme.cardBackground)
                    Circle().strokeBorder(Theme.textTertiary.opacity(0.6), lineWidth: 1)
                    Image(systemName: "slash.circle").font(.system(size: 12)).foregroundStyle(Theme.textTertiary)
                        .opacity(c == current ? 0 : 1)
                } else {
                    Circle().fill(Theme.cardSwatch(c))
                }
                if c == current {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(c == .default ? Theme.textPrimary : .white)
                }
            }
            .frame(width: 24, height: 24)
            .padding(2)
            .overlay(Circle().strokeBorder(hovered == c || c == current ? Theme.accent.opacity(0.8) : .clear, lineWidth: 1.5))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(c == .default ? "Default (no tint)" : c.label)
        .onHover { hovered = $0 ? c : (hovered == c ? nil : hovered) }
    }
}
