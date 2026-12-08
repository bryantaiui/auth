import SwiftUI

/// Compact Antigravity-style permission policy picker (`Request Review`, `Default`, `Auto`, `Turbo`).
struct PermissionPolicyPicker: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    @State private var open = false
    @State private var hovering = false

    private var policy: PermissionPolicy {
        session.activeCanvas?.permissionPolicy ?? controller.preferences.defaultPermissionPolicy
    }

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 4) {
                Image(systemName: policy.iconName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(policy == .turbo ? Theme.accent : Theme.textSecondary)
                Text(policy.compactLabel)
                    .font(Theme.font(12, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovering || open ? Theme.popoverHover : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Tool permissions: \(policy.shortLabel) — \(policy.longLabel)")
        .popover(isPresented: $open, arrowEdge: .top) {
            AuthPopoverContainer(width: 296, padding: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Permissions")
                        .font(Theme.font(12, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.top, 4)
                        .padding(.bottom, 4)

                    ForEach(PermissionPolicy.allCases) { p in
                        PopoverRow(
                            title: p.shortLabel,
                            subtitle: p.longLabel,
                            isSelected: p == policy,
                            action: {
                                session.setPolicy(p)
                                controller.updatePreferences { $0.defaultPermissionPolicy = p }
                                open = false
                            }
                        ) {
                            Image(systemName: p.iconName)
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(width: 16)
                                .foregroundStyle(p == .turbo ? Theme.accent : Theme.textSecondary)
                        }
                    }
                }
            }
        }
    }
}
