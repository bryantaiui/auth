import AppKit
import SwiftUI

/// Decluttered V2 top bar: sidebar · title · folder ··· permissions · Fit/Tidy · ⋮ · right pane.
struct TopBarView: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    @State private var editingTitle = false
    @State private var titleDraft = ""
    @State private var showFolder = false
    @State private var showMore = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        ZStack {
            WindowDragArea()
            HStack(spacing: 10) {
                leading
                Spacer(minLength: 8)
                if session.isPageMode {
                    BreadcrumbBar().layoutPriority(1)
                    Spacer(minLength: 8)
                }
                trailing
            }
            .padding(.leading, session.sidebarVisible ? 12 : 82)
            .padding(.trailing, 12)
        }
        .background(Theme.toolbarBackground)
        .contentShape(Rectangle())
        .onChange(of: session.renamingCanvasId) { _, id in
            if let id, id == session.activeCanvasId, let doc = session.activeCanvas {
                beginEditing(doc)
                session.renamingCanvasId = nil
            }
        }
    }

    // MARK: Leading

    private var leading: some View {
        HStack(spacing: 8) {
            toolbarIcon("sidebar.left", help: "Toggle Sidebar (⌘B)", active: false) { session.toggleSidebar() }
            if let doc = session.activeCanvas {
                titleField(doc)
                folderPill(doc)
            }
        }
    }

    @ViewBuilder private func titleField(_ doc: CanvasDocument) -> some View {
        if editingTitle {
            TextField("Canvas title", text: $titleDraft)
                .textFieldStyle(.plain)
                .font(Theme.font(13.5, weight: .semibold))
                .frame(width: 200)
                .focused($titleFocused)
                .onSubmit { commitTitle(doc.id) }
                .onExitCommand { editingTitle = false }
                .onChange(of: titleFocused) { _, focused in if !focused { commitTitle(doc.id) } }
        } else {
            HStack(spacing: 5) {
                if doc.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .help("Pinned")
                }
                Text(doc.title)
                    .font(Theme.font(13.5, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
            }
            .frame(maxWidth: session.isPageMode ? 140 : 260, alignment: .leading)
            .fixedSize()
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
                    Image(systemName: "folder.fill").font(.system(size: 10.5)).foregroundStyle(Theme.textSecondary)
                    Text((path as NSString).lastPathComponent).font(Theme.font(11.5, weight: .medium))
                    Circle()
                        .fill(doc.permissionPolicy == .turbo ? Theme.accent : (doc.permissionPolicy == .auto ? Theme.success : Theme.textTertiary))
                        .frame(width: 5, height: 5)
                        .help("\(doc.permissionPolicy.shortLabel): \(doc.permissionPolicy.longLabel)")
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
                        .font(Theme.font(11)).foregroundStyle(Theme.textTertiary)
                        .lineLimit(1).truncationMode(.middle)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                    PopoverSectionHeader(title: "Tool permissions")
                    ForEach(PermissionPolicy.allCases) { policy in
                        PopoverRow(title: policy.shortLabel, subtitle: policy.longLabel,
                                   isSelected: doc.permissionPolicy == policy, action: {
                            session.setPolicy(policy)
                            controller.updatePreferences { $0.defaultPermissionPolicy = policy }
                        }) {
                            Image(systemName: policy.iconName).frame(width: 16)
                                .foregroundStyle(policy == .turbo ? Theme.accent : Theme.textSecondary)
                        }
                    }
                    PopoverDivider()
                    if doc.defaultAgent == .codex || doc.codexSourceThreadId != nil {
                        PopoverSectionHeader(title: "Codex access")
                        PopoverRow(title: "Read Only", isSelected: doc.codexWorkspaceWrite != true, action: {
                            controller.mutateCanvas(doc.id) { $0.codexWorkspaceWrite = nil }
                        }) { Image(systemName: "lock").frame(width: 16) }
                        PopoverRow(title: "Workspace Write", subtitle: "Restricts writes to this folder",
                                   isSelected: doc.codexWorkspaceWrite == true, action: {
                            controller.mutateCanvas(doc.id) { $0.codexWorkspaceWrite = true }
                        }) { Image(systemName: "folder.badge.pencil").frame(width: 16) }
                    }
                    if let source = doc.codexSourceThreadId,
                       let url = URL(string: "codex://threads/\(source)") {
                        PopoverRow(title: "Open Original in Codex", action: { NSWorkspace.shared.open(url) }) {
                            Image(systemName: "arrow.up.forward.app").frame(width: 16)
                        }
                    }
                    PopoverRow(title: "Change Folder…", trailingText: "⌘O", action: { showFolder = false; session.chooseWorkspaceFolder() }) {
                        Image(systemName: "folder.badge.gearshape").frame(width: 16).foregroundStyle(Theme.textSecondary)
                    }
                    PopoverRow(title: "Open in Finder", action: { showFolder = false; controller.revealWorkspace(doc.id) }) {
                        Image(systemName: "finder").frame(width: 16).foregroundStyle(Theme.textSecondary)
                    }
                    PopoverRow(title: "Open in Terminal Pane", trailingText: "⌃`", action: {
                        showFolder = false
                        session.showTerminal(cdToWorkspace: true)
                    }) {
                        Image(systemName: "terminal").frame(width: 16).foregroundStyle(Theme.textSecondary)
                    }
                    PopoverDivider()
                    PopoverRow(title: "Detach Folder", subtitle: "Files are not touched", action: { showFolder = false; session.detachWorkspace() }) {
                        Image(systemName: "folder.badge.minus").frame(width: 16).foregroundStyle(Theme.danger)
                    }
                }
                .frame(width: 250)
            }
        } else {
            Button { session.chooseWorkspaceFolder() } label: {
                Label("Attach Folder…", systemImage: "folder.badge.plus").font(Theme.font(11.5, weight: .medium))
                    .lineLimit(1)
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(Theme.subtleFill))
        }
    }

    // MARK: Trailing

    private var trailing: some View {
        HStack(spacing: 6) {
            permissionAlert
            if !session.isPageMode && session.activeCanvas != nil {
                toolbarIcon("viewfinder", help: "Fit All (⌘1)", active: false) { session.fitAll() }
                toolbarIcon("wand.and.stars", help: "Tidy (⌘⇧L)", active: false) { session.tidy() }
            }
            Button { showMore.toggle() } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 28, height: 24)
                    .background(RoundedRectangle(cornerRadius: 6).fill(showMore ? Theme.popoverHover : .clear))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.textSecondary)
            .help("More")
            .popover(isPresented: $showMore, arrowEdge: .bottom) {
                AuthPopoverContainer(padding: 6) {
                    CanvasMoreMenuPopover(onRename: {
                        if let doc = session.activeCanvas { DispatchQueue.main.async { beginEditing(doc) } }
                    }, onClose: { showMore = false })
                    .environmentObject(controller)
                    .environmentObject(session)
                }
            }
            toolbarIcon("sidebar.right", help: "Toggle Right Panel (⌘⌥B)", active: session.rightPaneVisible) {
                session.toggleRightPane()
            }
        }
    }

    @ViewBuilder private var permissionAlert: some View {
        let blocks = session.offscreenPermissionBlocks
        let other = session.otherCanvasPermissionCount
        if !blocks.isEmpty || other > 0 {
            Button {
                if let first = blocks.first {
                    if session.isPageMode { session.navigatePage(to: first, forward: true) } else { session.enterPage(first) }
                } else if let req = controller.pendingPermissions.first(where: { $0.canvasId != session.activeCanvasId }),
                          let cid = req.canvasId {
                    session.selectCanvas(cid)
                    if let b = req.blockId { DispatchQueue.main.async { session.enterPage(b) } }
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

    private func toolbarIcon(_ name: String, help: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(active ? Theme.sidebarSelected : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(active ? Theme.textPrimary : Theme.textSecondary)
        .help(help)
    }
}

/// `← Canvas` + clickable ancestor path (Page Mode only).
struct BreadcrumbBar: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession

    var body: some View {
        HStack(spacing: 6) {
            Button { session.exitPage() } label: {
                Label("Canvas", systemImage: "chevron.left")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Theme.subtleFill))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.textPrimary)
            .help("Back to Canvas (Esc)")

            if let doc = session.activeCanvas, let id = session.pageBlockId {
                let chain = doc.lineage(of: id)
                let shown = chain.count > 4 ? [chain[0]] + Array(chain.suffix(3)) : chain
                ForEach(Array(shown.enumerated()), id: \.element.id) { idx, b in
                    if idx > 0 {
                        Text(chain.count > 4 && idx == 1 ? "› … ›" : "›").foregroundStyle(Theme.textTertiary).font(.system(size: 11))
                    }
                    Button { session.navigatePage(to: b.id, forward: false) } label: {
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
