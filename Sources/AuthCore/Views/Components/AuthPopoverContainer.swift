import AppKit
import SwiftUI

/// Shared visual language for every floating picker (model picker, theme, agent, card color):
/// compact 12–13pt type, grouped sections, muted subtitles, pill highlights, 12pt corners, hairline border.
struct AuthPopoverContainer<Content: View>: View {
    var width: CGFloat?
    var padding: CGFloat = 6
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 2) { content }
            .padding(padding)
            .frame(width: width, alignment: .leading)
            .background(Theme.popoverBackground)
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.popoverBorder).padding(0.5))
    }
}

extension View {
    /// SwiftUI `.popover` wrapped in `AuthPopoverContainer` (Esc closes it natively).
    func authPopover<P: View>(isPresented: Binding<Bool>, arrowEdge: Edge = .bottom, width: CGFloat? = nil,
                              @ViewBuilder content: @escaping () -> P) -> some View {
        popover(isPresented: isPresented, arrowEdge: arrowEdge) {
            AuthPopoverContainer(width: width) { content() }
        }
    }
}

/// Uppercase muted section label inside a popover.
struct PopoverSectionHeader: View {
    let title: String
    var body: some View {
        Text(title.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.4)
            .foregroundStyle(Theme.textTertiary)
            .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 2)
    }
}

/// One selectable row: leading view, title + optional subtitle, trailing checkmark when selected.
struct PopoverRow<Leading: View>: View {
    let title: String
    var subtitle: String? = nil
    var isSelected: Bool = false
    var isHighlighted: Bool = false
    var trailingText: String? = nil
    var action: () -> Void
    @ViewBuilder var leading: Leading
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: subtitle == nil ? .center : .top, spacing: 9) {
                leading
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                if let trailingText {
                    Text(trailingText)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                }
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.accent)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Theme.popoverSelected : (hovering || isHighlighted ? Theme.popoverHover : .clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

extension PopoverRow where Leading == EmptyView {
    init(title: String, subtitle: String? = nil, isSelected: Bool = false, isHighlighted: Bool = false,
         trailingText: String? = nil, action: @escaping () -> Void) {
        self.init(title: title, subtitle: subtitle, isSelected: isSelected, isHighlighted: isHighlighted,
                  trailingText: trailingText, action: action) { EmptyView() }
    }
}

struct PopoverDivider: View {
    var body: some View {
        Rectangle().fill(Theme.hairline).frame(height: 1).padding(.vertical, 4).padding(.horizontal, 4)
    }
}

/// Compact capsule trigger used in the toolbar and composer (hover brightens; open adds an accent border).
struct PopoverTriggerStyle: ViewModifier {
    var isOpen: Bool
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Capsule().fill(hovering || isOpen ? Theme.popoverHover : Theme.subtleFill))
            .overlay(Capsule().strokeBorder(isOpen ? Theme.accent.opacity(0.7) : .clear, lineWidth: 1))
            .contentShape(Capsule())
            .onHover { hovering = $0 }
    }
}

extension View {
    func popoverTrigger(isOpen: Bool) -> some View { modifier(PopoverTriggerStyle(isOpen: isOpen)) }
}

/// Small live connection dot (green ready · amber sign-in · gray idle · accent connecting · red missing/error).
struct AgentStatusDot: View {
    let state: AgentConnectionState
    var size: CGFloat = 7
    var body: some View {
        Circle().fill(Self.color(state)).frame(width: size, height: size)
    }

    static func color(_ s: AgentConnectionState) -> Color {
        switch s {
        case .ready: return Theme.success
        case .authNeeded: return Theme.warning
        case .notStarted: return Theme.textTertiary
        case .starting: return Theme.accent
        case .missing, .error: return Theme.danger
        }
    }
}
