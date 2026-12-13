import AppKit
import SwiftUI

/// Antigravity-style left sidebar: New Canvas button, clean canvas list with relative timestamps, Usage & Settings footer.
struct SidebarView: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    @EnvironmentObject var agents: AgentManager
    @State private var pendingDelete: CanvasSummary?
    @State private var archivedExpanded = false
    @State private var hoveringNew = false

    var body: some View {
        VStack(spacing: 0) {
            // Room for the traffic lights.
            WindowDragArea().frame(height: Theme.toolbarHeight)

            Button { _ = session.newCanvas() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(Theme.textSecondary)
                    Text("New Canvas")
                        .font(Theme.font(13.5, weight: .regular))
                        .foregroundStyle(Theme.textPrimary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(hoveringNew ? Theme.popoverHover : Theme.subtleFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Theme.hairlineHover, lineWidth: 1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hoveringNew = $0 }
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
            .help("New Canvas (⌘N)")

            ScrollView {
                let grouped = Self.groupSummaries(controller.sortedSummaries)
                let streamingIds = controller.streamingStore.activeCanvasIds
                let permissionIds = Set(controller.pendingPermissions.map(\.canvasId))

                LazyVStack(spacing: 2, pinnedViews: []) {
                    if !grouped.pinned.isEmpty {
                        sectionHeader("Pinned")
                        ForEach(grouped.pinned) { s in
                            row(s, isStreaming: streamingIds.contains(s.id), hasPendingPermission: permissionIds.contains(s.id))
                        }
                    }
                    HStack {
                        Text("Canvases")
                            .font(Theme.font(12, weight: .regular))
                            .foregroundStyle(Theme.textTertiary)
                        Spacer()
                        Button { _ = session.newCanvas() } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Theme.textTertiary)
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("New Canvas (⌘N)")
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 14)
                    .padding(.bottom, 4)

                    ForEach(grouped.active) { s in
                        row(s, isStreaming: streamingIds.contains(s.id), hasPendingPermission: permissionIds.contains(s.id))
                    }

                    if !grouped.archived.isEmpty {
                        Button {
                            withAnimation(.easeOut(duration: 0.18)) { archivedExpanded.toggle() }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .rotationEffect(.degrees(archivedExpanded ? 90 : 0))
                                Text("Archived (\(grouped.archived.count))")
                                    .font(Theme.font(12, weight: .regular))
                                Spacer()
                            }
                            .foregroundStyle(Theme.textTertiary)
                            .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if archivedExpanded {
                            ForEach(grouped.archived) { s in
                                row(s, isStreaming: streamingIds.contains(s.id), hasPendingPermission: permissionIds.contains(s.id))
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
            }

            Rectangle().fill(Theme.divider).frame(height: 1)
            AgentStatusFooter()
        }
        .background(Theme.sidebarBackground)
        .confirmationDialog("Delete “\(pendingDelete?.title ?? "")”?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            Button("Delete Canvas", role: .destructive) {
                if let s = pendingDelete { controller.deleteCanvas(s.id) }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("All of its blocks will be deleted. Files in an attached folder are not touched. This cannot be undone.")
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(Theme.font(12, weight: .regular))
            .foregroundStyle(Theme.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
    }

    private static func groupSummaries(_ sorted: [CanvasSummary]) -> (pinned: [CanvasSummary], active: [CanvasSummary], archived: [CanvasSummary]) {
        var pinned: [CanvasSummary] = []
        var active: [CanvasSummary] = []
        var archived: [CanvasSummary] = []
        for s in sorted {
            if s.isArchived { archived.append(s) }
            else if s.isPinned { pinned.append(s) }
            else { active.append(s) }
        }
        return (pinned, active, archived)
    }

    private func row(_ s: CanvasSummary, isStreaming: Bool, hasPendingPermission: Bool) -> some View {
        CanvasRow(summary: s, isActive: s.id == session.activeCanvasId,
                  isStreaming: isStreaming, hasPendingPermission: hasPendingPermission,
                  onDelete: { pendingDelete = s })
    }
}

struct CanvasRow: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    let summary: CanvasSummary
    let isActive: Bool
    let isStreaming: Bool
    let hasPendingPermission: Bool
    var onDelete: () -> Void
    @State private var hovering = false
    @State private var draft = ""
    @State private var sidebarRenaming = false
    @FocusState private var focused: Bool

    private var attention: CanvasAttentionState {
        controller.attentionManager.attentionState(
            for: summary.id,
            isStreaming: isStreaming,
            hasPendingPermission: hasPendingPermission
        )
    }

    var body: some View {
        HStack(spacing: 7) {
            switch attention {
            case .blocked:
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Theme.warning)
                    .help(attention.label)
            case .working:
                Circle()
                    .fill(Theme.accent)
                    .frame(width: 6, height: 6)
                    .help(attention.label)
            case .doneUnread:
                Circle()
                    .fill(Theme.success)
                    .frame(width: 6, height: 6)
                    .help(attention.label)
            case .idle:
                if summary.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                }
            }

            if sidebarRenaming {
                TextField("Title", text: $draft)
                    .textFieldStyle(.plain)
                    .font(Theme.font(13.5, weight: .medium))
                    .focused($focused)
                    .onSubmit { commit() }
                    .onExitCommand { sidebarRenaming = false }
                    .onChange(of: focused) { _, f in if !f { commit() } }
                    .onAppear {
                        draft = summary.title
                        DispatchQueue.main.async { focused = true }
                    }
            } else {
                Text(summary.title)
                    .font(Theme.font(13.5, weight: isActive ? .medium : .regular))
                    .foregroundStyle(isActive ? Theme.textPrimary : Theme.textPrimary.opacity(0.84))
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Text(CompactRelativeTime.string(from: summary.updatedAt))
                .font(Theme.font(12, weight: .regular).monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isActive ? Theme.sidebarSelected : (hovering ? Theme.subtleFill : .clear)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { session.selectCanvas(summary.id) }
        .opacity(summary.isArchived ? 0.65 : 1)
        .contextMenu {
            Button { session.openSplit(summary.id) } label: { Label("Open in Right Sidebar", systemImage: "sidebar.right") }
                .disabled(summary.id == session.activeCanvasId)
            Button { AppDelegate.shared?.openCanvasInNewWindow(summary.id) } label: {
                Label("Open in New Window", systemImage: "macwindow.badge.plus")
            }
            Divider()
            Button("Rename") { renameFromMenu() }
            Button(summary.isPinned ? "Unpin" : "Pin") { controller.setPinned(summary.id, !summary.isPinned) }
            Button("Duplicate") { session.duplicateCanvas(summary.id) }
            Button(summary.isArchived ? "Unarchive" : "Archive") { session.setArchived(summary.id, !summary.isArchived) }
            Button("Reveal Workspace in Finder") { controller.revealWorkspace(summary.id) }
                .disabled(summary.workspacePath == nil)
            Divider()
            Button("Delete…", role: .destructive, action: onDelete)
        }
    }

    private func renameFromMenu() {
        if summary.id == session.activeCanvasId && !session.sidebarVisible {
            session.renamingCanvasId = summary.id
        } else {
            draft = summary.title
            sidebarRenaming = true
        }
    }

    private func commit() {
        guard sidebarRenaming else { return }
        sidebarRenaming = false
        controller.renameCanvas(summary.id, to: draft)
    }
}

enum CompactRelativeTime {
    static func string(from date: Date, relativeTo now: Date = Date()) -> String {
        let secs = max(0, Int(now.timeIntervalSince(date)))
        if secs < 60 { return "now" }
        let mins = secs / 60
        if mins < 60 { return "\(mins)m" }
        let hours = mins / 60
        if hours < 24 { return "\(hours)h" }
        let days = hours / 24
        if days < 30 { return "\(days)d" }
        let months = days / 30
        if months < 12 { return "\(months)mo" }
        return "\(months / 12)y"
    }
}

/// Compact agent status icon trigger in sidebar footer.
struct AgentFooterPill: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    @EnvironmentObject var agents: AgentManager
    let provider: AgentProvider
    @State private var open = false
    @State private var hovering = false

    var body: some View {
        let state = agents.state(provider)
        Button { open.toggle() } label: {
            ZStack(alignment: .bottomTrailing) {
                AgentIconView(provider: provider, size: 13)
                AgentStatusDot(state: state, size: 5.5)
                    .overlay(Circle().stroke(Theme.sidebarBackground, lineWidth: 1))
                    .offset(x: 2, y: 2)
            }
            .frame(width: 24, height: 22)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering || open ? Theme.popoverHover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("\(provider.displayName): \(state.label)")
        .authPopover(isPresented: $open, arrowEdge: .top) {
            AgentStatusPopover(provider: provider) { open = false }
                .environmentObject(controller)
                .environmentObject(agents)
        }
    }
}

/// Clean Antigravity-style sidebar footer: Usage + Agent statuses + Settings.
struct AgentStatusFooter: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    @EnvironmentObject var agents: AgentManager
    @State private var hoveringUsage = false
    @State private var hoveringSettings = false

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 6) {
                Button { session.showUsageModal = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "gauge.with.needle")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.textSecondary)
                        Text("Usage")
                            .font(Theme.font(13, weight: .regular))
                            .foregroundStyle(Theme.textPrimary.opacity(0.88))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hoveringUsage ? Theme.subtleFill : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hoveringUsage = $0 }
                .help("Compare Antigravity vs Claude usage")

                Spacer(minLength: 4)
                ForEach(AgentProvider.allCases) { p in AgentFooterPill(provider: p) }
            }

            Button { AppDelegate.shared?.showSettings(nil) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Theme.textSecondary)
                    Text("Settings")
                        .font(Theme.font(13.5, weight: .regular))
                        .foregroundStyle(Theme.textPrimary.opacity(0.88))
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hoveringSettings ? Theme.subtleFill : .clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hoveringSettings = $0 }
            .help("Settings (⌘,)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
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
