import AppKit
import SwiftUI

/// Unified right-hand tool pane (Hub · Chat · Terminal · Data · Split Canvas). Switching tools never
/// tears down the PTY (the shell lives in `WindowSession.terminal`) or the split canvas session.
struct RightAuxiliaryPane: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    @State private var dragStartWidth: Double?
    @State private var liveWidth: Double?
    @State private var hoveringHandle = false

    static let maximizedWidth: Double = 680

    var width: Double { liveWidth ?? session.rightPaneWidth }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.divider).frame(height: 1)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: CGFloat(width))
        .background(Theme.sidebarBackground)
        .overlay(alignment: .leading) { resizeHandle }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            if session.rightPaneTool == .hub {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                Text("Tools")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
            } else {
                toolSwitcher
            }
            Spacer(minLength: 4)
            if session.rightPaneTool.isSplit, let split = session.splitSession {
                SplitHeaderActions(split: split)
            }
            if session.rightPaneTool == .chat {
                headerIcon("dock.arrow.down.rectangle", help: "Undock to Bottom Bar (⌘L)") { session.setChatDockMode(.bottomPill) }
            }
            headerIcon(width >= Self.maximizedWidth - 1 ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                       help: "Maximize Panel") {
                withAnimation(.easeOut(duration: 0.2)) {
                    session.setRightPaneWidth(width >= Self.maximizedWidth - 1 ? Preferences.rightPaneDefaultWidth : Self.maximizedWidth)
                }
            }
            headerIcon("xmark", help: "Close Panel (⌘⌥B)") { session.closeRightPane() }
        }
        .padding(.horizontal, 10)
        .frame(height: Theme.toolbarHeight)
        .background(Theme.toolbarBackground)
    }

    /// Home + compact icon tabs: one click switches tools without losing any tool's state.
    private var toolSwitcher: some View {
        HStack(spacing: 2) {
            tab(.hub)
            Rectangle().fill(Theme.divider).frame(width: 1, height: 14).padding(.horizontal, 2)
            tab(.chat)
            tab(.terminal)
            tab(.data)
            tab(.diff)
            tab(.inbox)
            tab(.files)
            tab(.library)
            if let split = session.splitSession, let id = split.activeCanvasId { tab(.splitCanvas(id)) }
            Text(session.rightPaneTool.title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .padding(.leading, 6)
        }
        .padding(3)
        .background(Capsule().fill(Theme.subtleFill))
    }

    private func tab(_ tool: RightPaneTool) -> some View {
        let selected = session.rightPaneTool == tool
        return Button { session.openRightPane(tool) } label: {
            Image(systemName: tool.icon)
                .font(.system(size: 11.5, weight: .medium))
                .frame(width: 26, height: 22)
                .background(Capsule().fill(selected ? Theme.popoverSelected : .clear))
                .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(tool == .hub ? "Hub Home" : tool.title)
    }

    private func headerIcon(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .medium))
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.textSecondary)
        .help(help)
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        switch session.rightPaneTool {
        case .hub: HubHomeView()
        case .chat: RightChatPane()
        case .terminal: RightTerminalPane(model: session.terminal)
        case .data: RightDataPane()
        case .diff: RightDiffPane()
        case .inbox: AgentInboxView()
        case .files: FileInspectorView()
        case .library: CanvasLibraryView()
        case .splitCanvas:
            if let split = session.splitSession {
                RightSplitCanvasPane(split: split)
            } else {
                HubHomeView()
            }
        }
    }

    // MARK: Resize

    private var resizeHandle: some View {
        Rectangle()
            .fill(hoveringHandle || dragStartWidth != nil ? Theme.accent.opacity(0.55) : Color.clear)
            .frame(width: hoveringHandle || dragStartWidth != nil ? 2 : 6)
            .frame(width: 8)
            .contentShape(Rectangle())
            .offset(x: -4)
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    if !hoveringHandle { hoveringHandle = true; NSCursor.resizeLeftRight.push() }
                case .ended:
                    if hoveringHandle { hoveringHandle = false; NSCursor.pop() }
                }
            }
            .onDisappear {
                if hoveringHandle {
                    hoveringHandle = false
                    NSCursor.pop()
                }
            }
            .highPriorityGesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = dragStartWidth ?? session.rightPaneWidth
                        if dragStartWidth == nil { dragStartWidth = start }
                        liveWidth = Self.clampWidth(start - Double(value.translation.width))
                    }
                    .onEnded { _ in
                        if let w = liveWidth { session.setRightPaneWidth(w) }
                        dragStartWidth = nil
                        liveWidth = nil
                    }
            )
            .onTapGesture(count: 2) { session.setRightPaneWidth(Preferences.rightPaneDefaultWidth) }
            .help("Drag to resize · double-click to reset")
    }

    static func clampWidth(_ w: Double) -> Double {
        guard w.isFinite else { return Preferences.rightPaneDefaultWidth }
        return min(max(w, Preferences.rightPaneMinWidth), Preferences.rightPaneMaxWidth)
    }
}

// MARK: - Hub Home

struct HubHomeView: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    @State private var query = ""
    @State private var showOptions = false
    @State private var dataOpen = true
    @State private var blocksOpen = true
    @State private var outputsOpen = false
    @State private var outputs: [OutputFile] = []
    @FocusState private var searchFocused: Bool

    struct Tool: Identifiable {
        let id: String
        let title: String
        let icon: String
        let subtitle: String
        let action: () -> Void
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                searchBar
                VStack(spacing: 2) {
                    ForEach(filteredTools) { t in HubToolRow(tool: t) }
                }
                if let doc = session.activeCanvas {
                    dataSection(doc)
                    blocksSection(doc)
                    outputsSection
                }
            }
            .padding(12)
        }
        .onAppear(perform: loadOutputs)
        .onChange(of: session.activeCanvasId) { _, _ in loadOutputs() }
    }

    private var tools: [Tool] {
        [
            Tool(id: "chat", title: "Chat", icon: "bubble.left.and.bubble.right", subtitle: "Full-height chat for this canvas") {
                session.setChatDockMode(.rightSidebar)
            },
            Tool(id: "terminal", title: "Terminal", icon: "terminal", subtitle: "Interactive shell (⌃`)") { session.openRightPane(.terminal) },
            Tool(id: "data", title: "Data", icon: "cylinder.split.1x2", subtitle: "Inputs, outputs, rules and TOC") {
                session.openRightPane(.data)
            },
            Tool(id: "diff", title: "Changes & Diff", icon: "doc.text.magnifyingglass", subtitle: "Git diff, checkpoints & review comments (⌘⇧G)") {
                session.openRightPane(.diff)
            },
            Tool(id: "split", title: "Split Canvas", icon: "rectangle.split.2x1", subtitle: "Open another canvas side by side") {
                if let s = session.splitSession, let id = s.activeCanvasId {
                    session.openRightPane(.splitCanvas(id))
                } else if let other = controller.sortedSummaries.first(where: { $0.id != session.activeCanvasId && !$0.isArchived }) {
                    session.openSplit(other.id)
                } else {
                    controller.showToast("Create another canvas to split", icon: "rectangle.split.2x1", isError: true)
                }
            },
            Tool(id: "attach", title: "Attach File to Data", icon: "doc.badge.plus", subtitle: "Link files or folders (no copy)") {
                session.addDataInputs()
                session.openRightPane(.data)
            },
        ]
    }

    private var q: String { query.trimmingCharacters(in: .whitespaces).lowercased() }

    private var filteredTools: [Tool] {
        q.isEmpty ? tools : tools.filter { $0.title.lowercased().contains(q) || $0.subtitle.lowercased().contains(q) }
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11.5)).foregroundStyle(Theme.textTertiary)
                TextField("Search tools, blocks, or data…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($searchFocused)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(Capsule().fill(Theme.subtleFill))
            .overlay(Capsule().strokeBorder(searchFocused ? Theme.accent.opacity(0.6) : Theme.hairline))

            Button { showOptions.toggle() } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.textSecondary)
            .authPopover(isPresented: $showOptions, arrowEdge: .bottom, width: 220) {
                PopoverRow(title: "Reset Panel Width", action: {
                    showOptions = false
                    session.setRightPaneWidth(Preferences.rightPaneDefaultWidth)
                }) { Image(systemName: "arrow.left.and.right").frame(width: 16) }
                PopoverRow(title: session.chatDockMode == .rightSidebar ? "Dock Chat to Bottom" : "Dock Chat Here", action: {
                    showOptions = false
                    session.toggleChatDockMode()
                }) { Image(systemName: "bubble.right").frame(width: 16) }
                PopoverRow(title: "Clear Terminal", action: {
                    showOptions = false
                    if session.hasTerminal { session.terminal.clear() }
                }) { Image(systemName: "eraser").frame(width: 16) }
            }
        }
    }

    // MARK: Sections

    private func dataSection(_ doc: CanvasDocument) -> some View {
        let items = doc.dataItems.filter { q.isEmpty || $0.displayName.lowercased().contains(q) || $0.path.lowercased().contains(q) }
        return HubSection(title: "Data", count: items.count, isOpen: $dataOpen) {
            if items.isEmpty {
                HubEmptyRow(text: q.isEmpty ? "No data attached" : "No matching data")
            }
            ForEach(items) { item in
                HubResourceRow(icon: DataMetadataSniffer.icon(for: item), title: item.displayName,
                               subtitle: item.isDirectory ? "Folder" : DataMetadataSniffer.format(item.byteSize)) {
                    session.openRightPane(.data)
                }
            }
        }
    }

    private func blocksSection(_ doc: CanvasDocument) -> some View {
        let blocks = doc.blocks.sorted { a, b in
            a.status.isActive != b.status.isActive ? a.status.isActive : a.createdAt > b.createdAt
        }
        .filter { q.isEmpty || $0.promptText.lowercased().contains(q) }
        return HubSection(title: "Active / Recent Blocks", count: blocks.count, isOpen: $blocksOpen) {
            if blocks.isEmpty { HubEmptyRow(text: "No blocks yet") }
            ForEach(blocks.prefix(40)) { b in
                HubResourceRow(icon: nil, agent: b.agent, title: WorkspaceController.title(from: b.promptText),
                               subtitle: b.status.isActive ? "Streaming…" : nil, live: b.status.isActive) {
                    session.locate(b.id)
                }
            }
        }
    }

    private var outputsSection: some View {
        let files = outputs.filter { q.isEmpty || $0.name.lowercased().contains(q) }
        return HubSection(title: "Outputs", count: files.count, isOpen: $outputsOpen) {
            if files.isEmpty { HubEmptyRow(text: "No output files yet") }
            ForEach(files.prefix(40)) { f in
                HubResourceRow(icon: f.isDirectory ? "folder" : "doc", title: f.name,
                               subtitle: RelativeDateTimeFormatter().localizedString(for: f.modified, relativeTo: Date())) {
                    NSWorkspace.shared.activateFileViewerSelecting([f.url])
                }
            }
        }
    }

    private func loadOutputs() {
        guard let id = session.activeCanvasId else { outputs = []; return }
        let dir = controller.outputDirectory(for: id)
        OutputFile.list(dir) { outputs = $0 }
    }
}

struct HubToolRow: View {
    let tool: HubHomeView.Tool
    @State private var hovering = false

    var body: some View {
        Button(action: tool.action) {
            HStack(spacing: 11) {
                Image(systemName: tool.icon)
                    .font(.system(size: 14, weight: .regular))
                    .frame(width: 22)
                    .foregroundStyle(Theme.textSecondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tool.title).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary)
                    Text(tool.subtitle).font(.system(size: 11)).foregroundStyle(Theme.textTertiary).lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? Theme.popoverHover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct HubSection<Content: View>: View {
    let title: String
    let count: Int
    @Binding var isOpen: Bool
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button { withAnimation(.easeOut(duration: 0.16)) { isOpen.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .foregroundStyle(Theme.textTertiary)
                    Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                    Text("\(count)")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Theme.subtleFill))
                    Spacer()
                }
                .padding(.horizontal, 4).padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isOpen { content }
        }
    }
}

struct HubResourceRow: View {
    let icon: String?
    var agent: AgentProvider? = nil
    let title: String
    var subtitle: String? = nil
    var live = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let agent {
                    AgentIconView(provider: agent, size: 13).frame(width: 18)
                } else if let icon {
                    Image(systemName: icon).font(.system(size: 11.5)).frame(width: 18).foregroundStyle(Theme.textTertiary)
                }
                Text(title).font(.system(size: 12.5)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                Spacer(minLength: 4)
                if live { Circle().fill(Theme.accent).frame(width: 6, height: 6) }
                if let subtitle {
                    Text(subtitle).font(.system(size: 10.5)).foregroundStyle(Theme.textTertiary).lineLimit(1)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Theme.popoverHover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct HubEmptyRow: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(Theme.textTertiary)
            .padding(.horizontal, 30).padding(.vertical, 4)
    }
}

/// A file in the canvas's output folder (listed non-recursively on a background queue).
struct OutputFile: Identifiable, Equatable, Sendable {
    var id: String { url.path }
    let url: URL
    let name: String
    let isDirectory: Bool
    let modified: Date
    let size: Int64

    static func list(_ dir: URL, limit: Int = 200, completion: @escaping @MainActor ([OutputFile]) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey]
            let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys,
                                                                     options: [.skipsHiddenFiles])) ?? []
            let files = urls.prefix(2000).map { u -> OutputFile in
                let v = try? u.resourceValues(forKeys: Set(keys))
                return OutputFile(url: u, name: u.lastPathComponent, isDirectory: v?.isDirectory ?? false,
                                  modified: v?.contentModificationDate ?? .distantPast, size: Int64(v?.fileSize ?? 0))
            }
            .sorted { $0.modified > $1.modified }
            let result = Array(files.prefix(limit))
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(result) } }
        }
    }
}
