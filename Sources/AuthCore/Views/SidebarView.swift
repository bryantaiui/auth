import AppKit
import SwiftUI

/// Multi-canvas list, “+ New Canvas”, agent status pills, Settings.
struct SidebarView: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var agents: AgentManager
    @State private var pendingDelete: CanvasSummary?

    var body: some View {
        VStack(spacing: 0) {
            // Room for the traffic lights.
            WindowDragArea().frame(height: Theme.toolbarHeight)

            Button { controller.createCanvas() } label: {
                Label("New Canvas", systemImage: "plus")
                    .font(.system(size: 12.5, weight: .semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.subtleFill))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 10)
            .help("New Canvas (⌘N)")

            Text("CANVASES")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 6)

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(controller.sortedSummaries) { s in
                        CanvasRow(summary: s, isActive: s.id == controller.activeCanvasId, onDelete: { pendingDelete = s })
                    }
                }
                .padding(.horizontal, 8)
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
}

struct CanvasRow: View {
    @EnvironmentObject var controller: WorkspaceController
    let summary: CanvasSummary
    let isActive: Bool
    var onDelete: () -> Void
    @State private var hovering = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: summary.workspacePath == nil ? "square.on.square" : "folder.fill")
                .font(.system(size: 11))
                .foregroundStyle(summary.workspacePath == nil ? Theme.textTertiary : Theme.accent)
                .frame(width: 14)
                .help(summary.workspacePath ?? "No folder attached")
            if controller.renamingCanvasId == summary.id {
                TextField("Title", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .focused($focused)
                    .onSubmit { commit() }
                    .onExitCommand { controller.renamingCanvasId = nil }
                    .onChange(of: focused) { _, f in if !f { commit() } }
                    .onAppear {
                        draft = summary.title
                        DispatchQueue.main.async { focused = true }
                    }
            } else {
                Text(summary.title)
                    .font(.system(size: 12.5, weight: isActive ? .semibold : .regular))
                    .foregroundStyle(isActive ? Theme.textPrimary : Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if summary.blockCount > 0 {
                Text("\(summary.blockCount)")
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(Theme.subtleFill))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 7).fill(isActive ? Theme.accent.opacity(0.14) : (hovering ? Theme.subtleFill : .clear)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { controller.selectCanvas(summary.id) }
        .contextMenu {
            Button("Rename") { controller.renamingCanvasId = summary.id }
            Button("Duplicate") { controller.duplicateCanvas(summary.id) }
            Button("Reveal Workspace in Finder") { controller.revealWorkspace(summary.id) }
                .disabled(summary.workspacePath == nil)
            Divider()
            Button("Delete…", role: .destructive, action: onDelete)
        }
    }

    private func commit() {
        guard controller.renamingCanvasId == summary.id else { return }
        controller.renamingCanvasId = nil
        controller.renameCanvas(summary.id, to: draft)
    }
}

/// Footer pill: brand icon + live status dot; click opens the agent status popover.
struct AgentFooterPill: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var agents: AgentManager
    let provider: AgentProvider
    @State private var open = false

    var body: some View {
        let state = agents.state(provider)
        Button { open.toggle() } label: {
            HStack(spacing: 5) {
                ZStack(alignment: .bottomTrailing) {
                    AgentIconView(provider: provider, size: 13)
                    AgentStatusDot(state: state, size: 6)
                        .overlay(Circle().stroke(Theme.sidebarBackground, lineWidth: 1))
                        .offset(x: 2, y: 2)
                }
                Text(provider.displayName).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.textPrimary)
            }
            .fixedSize()
            .popoverTrigger(isOpen: open)
        }
        .buttonStyle(.plain)
        .help("\(provider.displayName): \(state.label)")
        .authPopover(isPresented: $open, arrowEdge: .top) {
            AgentStatusPopover(provider: provider) { open = false }
                .environmentObject(controller)
                .environmentObject(agents)
        }
    }
}

/// Live connection pills: green ready · amber sign-in · gray not started · red missing/error.
struct AgentStatusFooter: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var agents: AgentManager

    var body: some View {
        HStack(spacing: 6) {
            ForEach(AgentProvider.allCases) { p in pill(p) }
            Spacer(minLength: 0)
            Button { AppDelegate.shared?.showSettings(nil) } label: {
                Image(systemName: "gearshape").font(.system(size: 13))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.textSecondary)
            .help("Settings (⌘,)")
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }

    private func pill(_ p: AgentProvider) -> some View {
        AgentFooterPill(provider: p)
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
