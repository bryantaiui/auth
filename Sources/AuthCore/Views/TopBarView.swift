import AppKit
import SwiftUI

/// Context-aware unified toolbar drawn under the transparent titlebar.
struct TopBarView: View {
    @EnvironmentObject var controller: WorkspaceController
    @ObservedObject var camera: CanvasCamera
    @State private var editingTitle = false
    @State private var titleDraft = ""
    @State private var showFolder = false
    @State private var showTheme = false
    @State private var showAgent = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        ZStack {
            WindowDragArea()
            HStack(spacing: 10) {
                leading
                Spacer(minLength: 8)
                if controller.isPageMode {
                    BreadcrumbBar().layoutPriority(1)
                    Spacer(minLength: 8)
                }
                trailing
            }
            .padding(.leading, controller.preferences.sidebarVisible ? 12 : 82)
            .padding(.trailing, 12)
        }
        .background(Theme.toolbarBackground)
    }

    // MARK: Leading

    private var leading: some View {
        HStack(spacing: 8) {
            toolbarIcon("sidebar.left", help: "Toggle Sidebar (⌘B)") {
                withAnimation(.easeOut(duration: 0.2)) { controller.updatePreferences { $0.sidebarVisible.toggle() } }
            }
            if let doc = controller.activeCanvas {
                titleField(doc)
                folderPill(doc)
            }
        }
    }

    @ViewBuilder private func titleField(_ doc: CanvasDocument) -> some View {
        if editingTitle {
            TextField("Canvas title", text: $titleDraft)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5, weight: .semibold))
                .frame(width: 200)
                .focused($titleFocused)
                .onSubmit { commitTitle(doc.id) }
                .onExitCommand { editingTitle = false }
                .onChange(of: titleFocused) { _, focused in if !focused { commitTitle(doc.id) } }
        } else {
            Text(doc.title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .frame(maxWidth: controller.isPageMode ? 140 : 240, alignment: .leading)
                .onTapGesture(count: 2) { beginEditing(doc) }
                .help("Double-click to rename")
        }
    }

    private func beginEditing(_ doc: CanvasDocument) {
        titleDraft = doc.title
        editingTitle = true
        DispatchQueue.main.async { titleFocused = true }
    }

    private func commitTitle(_ id: UUID) {
        guard editingTitle else { return }
        editingTitle = false
        controller.renameCanvas(id, to: titleDraft)
    }

    @ViewBuilder private func folderPill(_ doc: CanvasDocument) -> some View {
        if let path = doc.workspacePath {
            Button { showFolder.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "folder.fill").font(.system(size: 10.5)).foregroundStyle(Theme.accent)
                    Text((path as NSString).lastPathComponent).font(.system(size: 11.5, weight: .medium))
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.textTertiary)
                }
                .foregroundStyle(Theme.textPrimary)
                .fixedSize()
                .popoverTrigger(isOpen: showFolder)
            }
            .buttonStyle(.plain)
            .help(path)
            .authPopover(isPresented: $showFolder, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(path)
                        .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                        .lineLimit(1).truncationMode(.middle)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                    PopoverRow(title: "Change Folder…", trailingText: "⌘O", action: { showFolder = false; controller.chooseWorkspaceFolder() }) {
                        Image(systemName: "folder.badge.gearshape").frame(width: 16).foregroundStyle(Theme.textSecondary)
                    }
                    PopoverRow(title: "Open in Finder", action: { showFolder = false; controller.revealWorkspace(doc.id) }) {
                        Image(systemName: "finder").frame(width: 16).foregroundStyle(Theme.textSecondary)
                    }
                    PopoverRow(title: "Open in Terminal Pane", trailingText: "⌃`", action: {
                        showFolder = false
                        controller.showTerminal(cdToWorkspace: true)
                    }) {
                        Image(systemName: "terminal").frame(width: 16).foregroundStyle(Theme.textSecondary)
                    }
                    PopoverDivider()
                    PopoverRow(title: "Detach Folder", subtitle: "Files are not touched", action: { showFolder = false; controller.detachWorkspace() }) {
                        Image(systemName: "folder.badge.minus").frame(width: 16).foregroundStyle(Theme.danger)
                    }
                }
                .frame(width: 250)
            }
        } else {
            Button { controller.chooseWorkspaceFolder() } label: {
                Label("Attach Folder…", systemImage: "folder.badge.plus").font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(Theme.subtleFill))
        }
    }

    // MARK: Trailing

    private var trailing: some View {
        HStack(spacing: 8) {
            permissionAlert
            if let doc = controller.activeCanvas, doc.workspacePath != nil {
                Picker("", selection: Binding(get: { doc.permissionPolicy }, set: { controller.setPolicy($0) })) {
                    Text("Ask").tag(PermissionPolicy.ask)
                    Text("Auto").tag(PermissionPolicy.autoInWorkspace)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Ask: ask before running tools · Auto: auto-approve inside the workspace")
            }
            if !controller.isPageMode {
                toolbarIcon("wand.and.stars", help: "Tidy (⌘⇧L)") { controller.tidy() }
                toolbarIcon("arrow.up.left.and.down.right.magnifyingglass", help: "Fit All (⌘1)") { controller.fitAll() }
                Button { controller.resetZoom() } label: {
                    Text("\(Int((camera.viewport.scale * 100).rounded()))%")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .frame(minWidth: 40)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textSecondary)
                .help("Reset zoom to 100% (⌘0)")
            }
            themeMenu
            agentPill
            terminalToggle
        }
    }

    private var themeMenu: some View {
        Button { showTheme.toggle() } label: {
            Image(systemName: controller.preferences.appearance.iconName)
                .font(.system(size: 12.5, weight: .medium))
                .frame(width: 26, height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(showTheme ? Theme.popoverHover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.textSecondary)
        .help("Theme: \(controller.preferences.appearance.label)")
        .authPopover(isPresented: $showTheme, arrowEdge: .bottom) {
            ThemePickerPopover { showTheme = false }.environmentObject(controller)
        }
    }

    @ViewBuilder private var permissionAlert: some View {
        let blocks = controller.offscreenPermissionBlocks
        let other = controller.otherCanvasPermissionCount
        if !blocks.isEmpty || other > 0 {
            Button {
                if let first = blocks.first {
                    if controller.isPageMode { controller.navigatePage(to: first, forward: true) } else { controller.enterPage(first) }
                } else if let req = controller.pendingPermissions.first(where: { $0.canvasId != controller.activeCanvasId }),
                          let cid = req.canvasId {
                    controller.selectCanvas(cid)
                    if let b = req.blockId { DispatchQueue.main.async { controller.enterPage(b) } }
                }
            } label: {
                Label("\(blocks.count + other) waiting", systemImage: "exclamationmark.shield.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.warning)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Theme.warningFill))
            }
            .buttonStyle(.plain)
            .help("Tool permission requests are waiting for you")
        }
    }

    private var agentPill: some View {
        Button { showAgent.toggle() } label: {
            HStack(spacing: 5) {
                AgentIconView(provider: controller.composerAgent, size: 13)
                Text(controller.composerAgent.displayName).font(.system(size: 11.5, weight: .semibold))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.textTertiary)
            }
            .foregroundStyle(Theme.textPrimary)
            .fixedSize()
            .popoverTrigger(isOpen: showAgent)
        }
        .buttonStyle(.plain)
        .help("Default agent for new threads")
        .authPopover(isPresented: $showAgent, arrowEdge: .bottom) {
            AgentChooserPopover { showAgent = false }
                .environmentObject(controller)
                .environmentObject(controller.agents)
        }
    }

    private var terminalToggle: some View {
        toolbarIcon(controller.preferences.terminalVisible ? "terminal.fill" : "terminal",
                    help: "Toggle Terminal (⌃` or ⌃')") { controller.toggleTerminal() }
    }

    private func toolbarIcon(_ name: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.textSecondary)
        .help(help)
    }
}

/// `← Canvas` + clickable ancestor path (Page Mode only).
struct BreadcrumbBar: View {
    @EnvironmentObject var controller: WorkspaceController

    var body: some View {
        HStack(spacing: 6) {
            Button { controller.exitPage() } label: {
                Label("Canvas", systemImage: "chevron.left")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Theme.subtleFill))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.textPrimary)
            .help("Back to Canvas (Esc)")

            if let doc = controller.activeCanvas, let id = controller.pageBlockId {
                let chain = doc.lineage(of: id)
                let shown = chain.count > 4 ? [chain[0]] + Array(chain.suffix(3)) : chain
                ForEach(Array(shown.enumerated()), id: \.element.id) { idx, b in
                    if idx > 0 {
                        Text(chain.count > 4 && idx == 1 ? "› … ›" : "›").foregroundStyle(Theme.textTertiary).font(.system(size: 11))
                    }
                    Button { controller.navigatePage(to: b.id, forward: false) } label: {
                        Text(MarkdownParser.plainPreview(b.promptText, limit: 22))
                            .font(.system(size: 12, weight: b.id == id ? .semibold : .regular))
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(b.id == id ? Theme.textPrimary : Theme.textSecondary)
                    .disabled(b.id == id)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
