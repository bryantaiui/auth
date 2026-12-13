import AppKit
import SwiftUI

/// What the right auxiliary hub is showing.
enum RightPaneTool: Equatable, Hashable, Sendable {
    case hub
    case chat
    case terminal
    case data
    case diff
    case inbox
    case files
    case library
    case splitCanvas(UUID)

    /// Persisted key (split canvases are not restored across launches).
    var key: String {
        switch self {
        case .hub: return "hub"
        case .chat: return "chat"
        case .terminal: return "terminal"
        case .data: return "data"
        case .diff: return "diff"
        case .inbox: return "inbox"
        case .files: return "files"
        case .library: return "library"
        case .splitCanvas: return "split"
        }
    }

    init(key: String) {
        switch key {
        case "chat": self = .chat
        case "terminal": self = .terminal
        case "data": self = .data
        case "diff": self = .diff
        case "inbox": self = .inbox
        case "files": self = .files
        case "library": self = .library
        default: self = .hub
        }
    }

    var title: String {
        switch self {
        case .hub: return "Hub"
        case .chat: return "Chat"
        case .terminal: return "Terminal"
        case .data: return "Data"
        case .diff: return "Diff"
        case .inbox: return "Inbox"
        case .files: return "Files"
        case .library: return "Library"
        case .splitCanvas: return "Split Canvas"
        }
    }

    var icon: String {
        switch self {
        case .hub: return "square.grid.2x2"
        case .chat: return "bubble.left.and.bubble.right"
        case .terminal: return "terminal"
        case .data: return "cylinder.split.1x2"
        case .diff: return "doc.text.magnifyingglass"
        case .inbox: return "tray"
        case .files: return "doc.text"
        case .library: return "bookmark"
        case .splitCanvas: return "rectangle.split.2x1"
        }
    }

    var isSplit: Bool { if case .splitCanvas = self { return true } else { return false } }
}

struct ReviewCommentChip: Identifiable, Equatable, Hashable, Sendable {
    var id = UUID()
    var filePath: String
    var lineNumber: Int?
    var linePreview: String
    var comment: String
}

struct CitedExcerptChip: Identifiable, Equatable, Hashable, Sendable {
    var id = UUID()
    var sourceBlockId: UUID?
    var sourceTitle: String
    var excerpt: String
}

struct ChatScrollRequest: Equatable {
    var blockId: UUID?
    var nonce = 0
}

struct AgentHandoffRequest: Equatable {
    var agent: AgentProvider
    var nonce = 0
}

struct InlineCanvasDraft: Equatable {
    var id = UUID()
    var worldPosition: CanvasPoint
    var draftText: String = ""
    var width: Double = 440
}

struct DraftConnector: Equatable {
    var fromBlockId: UUID
    var fromAnchor: ConnectorAnchor
    var currentWorldPoint: CGPoint
    var hoveredTargetBlockId: UUID?
}

enum BlockAlignMode: String, CaseIterable {
    case alignLeft, alignTop, horizontalRow, verticalColumn, matchWidth
}

/// High-frequency composer draft storage isolated from `WindowSession` so keystrokes
/// never invalidate canvas cards, sidebars, or toolbars.
@MainActor
final class ComposerDraftStore: ObservableObject {
    @Published var text: String = ""
}

/// Isolated zoom pill visibility so fade-in/fade-out doesn't invalidate `WindowSession` observers.
@MainActor
final class ZoomHUDState: ObservableObject {
    @Published var visible: Bool = false
}

/// Per-window (or per-split-pane) view state over the shared `WorkspaceController`.
///
/// Documents, streaming, agents and persistence are shared, so an edit or a live stream in one window
/// shows in every window displaying that canvas — while each session keeps its own viewport,
/// selection, page, palette and right pane.
@MainActor
final class WindowSession: ObservableObject, Identifiable {
    let id = UUID()
    unowned let controller: WorkspaceController
    /// True for the canvas embedded in a window's right pane (no chrome of its own).
    let isEmbedded: Bool
    weak var window: NSWindow?

    @Published var activeCanvasId: UUID?
    @Published var selectedBlockIds: Set<UUID> = []
    @Published var primarySelectedBlockId: UUID?
    @Published var selectedConnectorId: UUID?
    @Published var draftConnector: DraftConnector?
    @Published var connectingFromBlockId: UUID?
    @Published var inlineDraft: InlineCanvasDraft?
    @Published var focusedSelectionContextIds: Set<UUID> = []
    @Published var pageBlockId: UUID?

    /// Single-selection compatibility accessor (tracks `primarySelectedBlockId ?? selectedBlockIds.first`).
    var selectedBlockId: UUID? {
        get { primarySelectedBlockId ?? selectedBlockIds.first }
        set {
            if let id = newValue {
                selectedBlockIds = [id]
                primarySelectedBlockId = id
                selectedConnectorId = nil
            } else {
                selectedBlockIds.removeAll()
                primarySelectedBlockId = nil
            }
        }
    }
    let camera = CanvasCamera()
    let zoom = ZoomState()
    let composerDraft = ComposerDraftStore()
    let zoomHUD = ZoomHUDState()
    @Published var composerAgent: AgentProvider
    var composerDraftText: String {
        get { composerDraft.text }
        set { composerDraft.text = newValue }
    }
    @Published var agentHandoffRequest: AgentHandoffRequest?
    @Published var composerOverride: AgentRunChoice?
    @Published var paletteScope: CommandPaletteScope?
    @Published var showUsageModal: Bool = false
    @Published var showCodexImport = false
    @Published var focusGroup: CanvasGroup?
    @Published var inspectedFile: FileInspection?
    @Published var showComparisonSettings = false
    @Published var showReviewFlow = false
    @Published var reviewedBlockId: UUID?
    @Published var compareVariantGroupId: UUID?
    @Published var pendingReviewComments: [ReviewCommentChip] = []
    @Published var pendingCitations: [CitedExcerptChip] = []
    @Published var focusComposerToken = 0
    @Published var renamingCanvasId: UUID?

    // Window chrome (mirrored into preferences as the defaults for new windows).
    @Published var sidebarVisible: Bool
    @Published var rightPaneVisible: Bool
    @Published var rightPaneWidth: Double
    @Published var rightPaneTool: RightPaneTool
    @Published var chatDockMode: ChatDockMode
    /// The canvas shown in the right pane's Split Canvas tool.
    @Published private(set) var splitSession: WindowSession?
    /// Set when a card is clicked so the chat sidebar can scroll to it.
    @Published var chatScrollRequest = ChatScrollRequest()
    /// Briefly highlighted card ("Locate on Canvas").
    @Published var flashBlockId: UUID?
    /// Zoom pill visibility (auto-fades after zooming).
    var zoomPillVisible: Bool {
        get { zoomHUD.visible }
        set { zoomHUD.visible = newValue }
    }

    lazy var terminal = TerminalSessionModel(session: self)
    lazy var palette = CommandPaletteModel(session: self)
    private var zoomPillWork: DispatchWorkItem?
    private var flashWork: DispatchWorkItem?

    init(controller: WorkspaceController, initialCanvasId: UUID? = nil, embedded: Bool = false) {
        self.controller = controller
        self.isEmbedded = embedded
        let prefs = controller.preferences
        composerAgent = prefs.defaultAgent
        sidebarVisible = prefs.sidebarVisible
        rightPaneVisible = embedded ? false : prefs.rightPaneVisible
        rightPaneWidth = prefs.rightPaneWidth
        rightPaneTool = RightPaneTool(key: prefs.rightPaneLastTool)
        chatDockMode = prefs.chatDockMode
        controller.register(self)
        if let id = initialCanvasId { selectCanvas(id) }
    }

    // MARK: Accessors

    var activeCanvas: CanvasDocument? { activeCanvasId.flatMap { controller.documents[$0] } }
    var pageBlock: BlockNode? { activeCanvas?.block(pageBlockId) }
    var isPageMode: Bool { pageBlockId != nil }
    var preferences: Preferences { controller.preferences }
    var agents: AgentManager { controller.agents }

    /// Whether the terminal model has been created (so quitting does not spawn a shell).
    private(set) var hasTerminal = false
    func markTerminalCreated() { hasTerminal = true }

    // MARK: Canvas selection

    func selectCanvas(_ id: UUID) {
        if id == activeCanvasId, controller.documents[id] != nil { return }
        commitCameraToDocument()
        guard controller.loadForDisplay(id) else { return }
        pageBlockId = nil
        zoom.morphProgress = 0
        zoom.exitCharge = 0
        selectedBlockId = nil
        selectedConnectorId = nil
        draftConnector = nil
        connectingFromBlockId = nil
        inlineDraft = nil
        focusedSelectionContextIds.removeAll()
        pendingReviewComments.removeAll()
        pendingCitations.removeAll()
        compareVariantGroupId = nil
        focusGroup = nil
        inspectedFile = nil
        reviewedBlockId = nil
        composerOverride = nil
        activeCanvasId = id
        controller.attentionManager.markCanvasViewed(id)
        controller.updateAttentionTracking()
        camera.viewport = controller.documents[id]?.viewport ?? ViewportState()
        camera.cardHeights = [:]
        composerAgent = controller.documents[id]?.defaultAgent ?? controller.preferences.defaultAgent
        if !isEmbedded {
            controller.preferences.lastCanvasId = id
            controller.savePreferences()
        }
    }

    /// Writes this session's viewport into the canvas document (debounced save).
    func commitCameraToDocument() {
        guard let id = activeCanvasId, var doc = controller.documents[id], doc.viewport != camera.viewport else { return }
        guard camera.hasMeasuredSize else { return }
        doc.viewport = camera.viewport
        controller.documents[id] = doc
        controller.scheduleSave(id)
    }

    @discardableResult
    func newCanvas() -> UUID {
        commitCameraToDocument()
        let id = controller.createCanvasDocument()
        selectCanvas(id)
        return id
    }

    func duplicateCanvas(_ id: UUID) {
        commitCameraToDocument()
        if let copy = controller.duplicateCanvasDocument(id) { selectCanvas(copy) }
    }

    func forkSubtreeToNewCanvas(_ rootBlockId: UUID) {
        guard let source = activeCanvasId else { return }
        commitCameraToDocument()
        if let copy = controller.forkSubtreeToNewCanvas(from: source, rootBlockId: rootBlockId) {
            selectCanvas(copy)
            DispatchQueue.main.async { [weak self] in self?.fitAll(animated: false) }
            controller.showToast("Forked branch to a new canvas", icon: "arrow.triangle.branch")
        }
    }

    /// Called by the controller when a canvas this session shows was deleted.
    func canvasWasDeleted(_ id: UUID) {
        if splitSession?.activeCanvasId == id { closeSplit() }
        guard activeCanvasId == id else { return }
        activeCanvasId = nil
        pageBlockId = nil
        selectedBlockId = nil
        if isEmbedded { return }
        if let next = controller.sortedSummaries.first(where: { !$0.isArchived }) ?? controller.sortedSummaries.first {
            selectCanvas(next.id)
        } else {
            newCanvas()
        }
    }

    func chooseWorkspaceFolder() {
        guard let id = activeCanvasId else { return }
        controller.chooseWorkspaceFolder(for: id)
    }

    func detachWorkspace() {
        guard let id = activeCanvasId else { return }
        controller.detachWorkspace(id)
    }

    func setPolicy(_ policy: PermissionPolicy) {
        controller.mutateCanvas(activeCanvasId) { $0.permissionPolicy = policy }
    }

    func setCanvasDefaultAgent(_ p: AgentProvider) {
        composerAgent = p
        composerOverride = AgentRunChoice(provider: p, model: controller.defaultModel(for: p), effort: controller.defaultEffort(for: p))
        controller.agents.ensureCatalog(p)
        controller.mutateCanvas(activeCanvasId, touch: false) { $0.defaultAgent = p }
    }

    func setBranchRouting(_ routing: BranchRouting, from blockId: UUID) {
        guard let cid = activeCanvasId, let block = activeCanvas?.block(blockId), !block.status.isActive else { return }
        controller.recordUndo(in: cid, label: "Branch Routing")
        controller.mutateBlock(cid, blockId) { $0.branchRouting = routing }
        controller.saveNow(cid)
    }

    // MARK: Prompts

    /// Creates a block on this session's canvas (placed with this session's measured heights) and streams it.
    @discardableResult
    func submitPrompt(_ text: String, parentId: UUID?, agent: AgentProvider, model: String?, effort: String?,
                      customPosition: CanvasPoint? = nil, focusedBlockIds: Set<UUID>? = nil,
                      useAuto: Bool = false, routingText: String? = nil) -> UUID? {
        guard let cid = activeCanvasId else { return nil }
        let focus = focusedBlockIds ?? focusedSelectionContextIds
        guard let id = controller.submitPrompt(text, in: cid, parentId: parentId, agent: agent, model: model,
                                               effort: effort, heights: camera.cardHeights,
                                               customPosition: customPosition, focusedBlockIds: focus,
                                               useAuto: useAuto, routingText: routingText) else { return nil }
        focusedSelectionContextIds.removeAll()
        selectedBlockId = id
        return id
    }

    func openInlineDraft(atScreenPoint point: CGPoint) {
        guard !isPageMode, !isEmbedded else { return }
        let world = TreeLayoutEngine.screenToWorld(point, camera.viewport)
        let pos = CanvasPoint(x: world.x - 220, y: world.y - 44)
        selectedBlockId = nil
        selectedConnectorId = nil
        inlineDraft = InlineCanvasDraft(worldPosition: pos)
    }

    func moveInlineDraft(to worldPosition: CanvasPoint) {
        guard var draft = inlineDraft else { return }
        draft.worldPosition = worldPosition
        inlineDraft = draft
    }

    func cancelInlineDraft() {
        inlineDraft = nil
    }

    func submitInlineDraft(text: String, agent: AgentProvider, model: String?, effort: String?,
                           useAuto: Bool = false, routingText: String? = nil) {
        guard let draft = inlineDraft else { return }
        inlineDraft = nil
        _ = submitPrompt(text, parentId: nil, agent: agent, model: model, effort: effort, customPosition: draft.worldPosition,
                         useAuto: useAuto, routingText: routingText)
    }

    func submitInlineDraftBoth(text: String) {
        guard let draft = inlineDraft else { return }
        inlineDraft = nil
        _ = submitDualPrompt(text, parentId: nil, customPosition: draft.worldPosition)
    }

    func stopBlock(_ blockId: UUID) {
        guard let cid = activeCanvasId else { return }
        controller.stopBlock(blockId, canvasId: cid)
    }

    func stopFocusedBlock() {
        if let id = pageBlockId ?? selectedBlockId { stopBlock(id) }
    }

    func retryBlock(_ blockId: UUID) {
        guard let cid = activeCanvasId else { return }
        controller.retryBlock(blockId, canvasId: cid)
    }

    func deleteBlock(_ blockId: UUID) {
        guard let cid = activeCanvasId else { return }
        controller.deleteBlock(blockId, canvasId: cid)
    }

    /// Keyboard Delete: deletes selected connector or selected card(s) non-destructively (preserving
    /// children by re-parenting them) and records a single undo step (`⌃Z` / `⌘Z`).
    func deleteSelectedBlocks() {
        guard let cid = activeCanvasId else { return }
        if let connId = selectedConnectorId {
            deleteConnector(connId)
            controller.showToast("Removed arrow · ⌃Z or ⌘Z to undo", icon: "arrow.uturn.backward")
            return
        }
        guard !selectedBlockIds.isEmpty else { return }
        let removed = controller.deleteBlocks(selectedBlockIds, canvasId: cid, includeDescendants: false)
        if !removed.isEmpty {
            let noun = removed.count == 1 ? "card" : "\(removed.count) cards"
            controller.showToast("Deleted \(noun) · ⌃Z or ⌘Z to undo", icon: "trash")
        }
    }

    func deleteConnector(_ connectorId: UUID) {
        guard let cid = activeCanvasId,
              let doc = controller.documents[cid],
              doc.connectors.contains(where: { $0.id == connectorId }) else { return }
        controller.recordUndo(in: cid, label: "Delete Arrow")
        controller.mutateCanvas(cid) { $0.connectors.removeAll { $0.id == connectorId } }
        if selectedConnectorId == connectorId { selectedConnectorId = nil }
        controller.saveNow(cid)
    }

    @discardableResult
    func addConnector(from: UUID, to: UUID, fromAnchor: ConnectorAnchor = .auto, toAnchor: ConnectorAnchor = .auto) -> UUID? {
        guard from != to, let cid = activeCanvasId, let doc = controller.documents[cid],
              doc.block(from) != nil, doc.block(to) != nil else { return nil }
        controller.recordUndo(in: cid, label: "Draw Arrow")
        let conn = CanvasConnector(fromBlockId: from, toBlockId: to, fromAnchor: fromAnchor, toAnchor: toAnchor)
        controller.mutateCanvas(cid) { $0.connectors.append(conn) }
        controller.saveNow(cid)
        selectedBlockId = nil
        selectedConnectorId = conn.id
        connectingFromBlockId = nil
        draftConnector = nil
        return conn.id
    }

    func setConnectorColor(_ id: UUID, _ color: CardColor) {
        guard let cid = activeCanvasId, let i = controller.documents[cid]?.connectors.firstIndex(where: { $0.id == id }) else { return }
        controller.recordUndo(in: cid, label: "Style Arrow")
        controller.mutateCanvas(cid, touch: false) { $0.connectors[i].color = color }
        controller.saveNow(cid)
    }

    func toggleConnectorStyle(_ id: UUID) {
        guard let cid = activeCanvasId, let i = controller.documents[cid]?.connectors.firstIndex(where: { $0.id == id }) else { return }
        controller.recordUndo(in: cid, label: "Toggle Arrow Style")
        controller.mutateCanvas(cid, touch: false) {
            $0.connectors[i].style = $0.connectors[i].style == .dashed ? .solid : .dashed
        }
        controller.saveNow(cid)
    }

    func flipConnector(_ id: UUID) {
        guard let cid = activeCanvasId, let i = controller.documents[cid]?.connectors.firstIndex(where: { $0.id == id }) else { return }
        controller.recordUndo(in: cid, label: "Flip Arrow")
        controller.mutateCanvas(cid, touch: false) { d in
            let f = d.connectors[i].fromBlockId
            let fa = d.connectors[i].fromAnchor
            d.connectors[i].fromBlockId = d.connectors[i].toBlockId
            d.connectors[i].fromAnchor = d.connectors[i].toAnchor
            d.connectors[i].toBlockId = f
            d.connectors[i].toAnchor = fa
        }
        controller.saveNow(cid)
    }

    func setConnectorLabel(_ id: UUID, _ label: String?) {
        guard let cid = activeCanvasId, let i = controller.documents[cid]?.connectors.firstIndex(where: { $0.id == id }) else { return }
        let clean = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        controller.recordUndo(in: cid, label: "Label Arrow")
        controller.mutateCanvas(cid, touch: false) { $0.connectors[i].label = clean?.isEmpty == true ? nil : clean }
        controller.saveNow(cid)
    }

    func cancelConnectModes() {
        draftConnector = nil
        connectingFromBlockId = nil
    }

    func undoCanvas() {
        guard let cid = activeCanvasId else { return }
        if let label = controller.undo(in: cid) {
            controller.showToast("Undid \(label)", icon: "arrow.uturn.backward")
        }
    }

    func redoCanvas() {
        guard let cid = activeCanvasId else { return }
        if let label = controller.redo(in: cid) {
            controller.showToast("Redid \(label)", icon: "arrow.uturn.forward")
        }
    }

    /// Fix up selection/page after blocks were removed from a canvas (called for every session).
    func blocksRemoved(_ ids: Set<UUID>, canvasId: UUID, fallbackSelection: UUID?) {
        guard activeCanvasId == canvasId else { return }
        if let p = pageBlockId, ids.contains(p) {
            pageBlockId = nil
            zoom.morphProgress = 0
            zoom.exitCharge = 0
        }
        let hadSingle = selectedBlockIds.count == 1 && selectedBlockIds.isSubset(of: ids)
        selectedBlockIds.subtract(ids)
        if let primary = primarySelectedBlockId, ids.contains(primary) {
            primarySelectedBlockId = selectedBlockIds.first
        }
        if hadSingle, let fallbackSelection, !ids.contains(fallbackSelection) {
            selectedBlockId = fallbackSelection
        }
        for id in ids { camera.cardHeights[id] = nil }
    }

    func snapshotApplied(canvasId: UUID, validBlockIds: Set<UUID>, validConnectorIds: Set<UUID>) {
        guard activeCanvasId == canvasId else { return }
        if let p = pageBlockId, !validBlockIds.contains(p) {
            pageBlockId = nil
            zoom.morphProgress = 0
            zoom.exitCharge = 0
        }
        selectedBlockIds.formIntersection(validBlockIds)
        if let primary = primarySelectedBlockId, !validBlockIds.contains(primary) {
            primarySelectedBlockId = selectedBlockIds.first
        }
        if let c = selectedConnectorId, !validConnectorIds.contains(c) {
            selectedConnectorId = nil
        }
        for k in Array(camera.cardHeights.keys) where !validBlockIds.contains(k) {
            camera.cardHeights[k] = nil
        }
    }

    // MARK: Command palette & composer focus

    var isPaletteOpen: Bool { paletteScope != nil }

    func openPalette(_ scope: CommandPaletteScope = .all) {
        palette.open(scope: scope)
        paletteScope = scope
    }

    func closePalette() {
        guard paletteScope != nil else { return }
        paletteScope = nil
        palette.close()
    }

    /// ⌘K — the composer for the current mode takes focus (the chat sidebar's when docked there).
    func focusComposer() {
        closePalette()
        if chatDockMode == .rightSidebar && !isPageMode && !isEmbedded {
            openRightPane(.chat)
        }
        focusComposerToken &+= 1
    }

    // MARK: Zoom pill

    func pingZoomPill() {
        if !zoomHUD.visible { withAnimation(.easeOut(duration: 0.15)) { zoomHUD.visible = true } }
        zoomPillWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { withAnimation(.easeOut(duration: 0.4)) { self?.zoomHUD.visible = false } }
        }
        zoomPillWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    func flash(_ id: UUID) {
        flashBlockId = id
        flashWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { withAnimation(.easeOut(duration: 0.5)) { self?.flashBlockId = nil } }
        }
        flashWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }
}

// MARK: - Window chrome: sidebars, right pane, chat dock

extension WindowSession {
    func toggleSidebar() {
        withAnimation(.easeOut(duration: 0.2)) { sidebarVisible.toggle() }
        controller.preferences.sidebarVisible = sidebarVisible
        controller.savePreferences()
    }

    func toggleRightPane() {
        if rightPaneVisible { closeRightPane() } else { openRightPane(rightPaneTool) }
    }

    /// Shows the right pane on `tool` (state of every other tool is preserved).
    func openRightPane(_ tool: RightPaneTool) {
        guard !isEmbedded else { return }
        if case .splitCanvas = tool, rightPaneWidth < 480 { rightPaneWidth = 480 }
        withAnimation(.easeOut(duration: 0.2)) {
            rightPaneTool = tool
            rightPaneVisible = true
        }
        if tool == .terminal {
            terminal.startIfNeeded()
            terminal.focusToken += 1
        }
        persistRightPane()
    }

    func closeRightPane() {
        if let window, window.firstResponder is TerminalTextView { window.makeFirstResponder(nil) }
        withAnimation(.easeOut(duration: 0.2)) { rightPaneVisible = false }
        // Docked chat needs a composer somewhere: closing the pane brings the bottom pill back.
        persistRightPane()
    }

    /// ⌃` — straight to the terminal (or close the pane when the terminal is already showing).
    func toggleTerminal() {
        if rightPaneVisible && rightPaneTool == .terminal { closeRightPane() } else { openRightPane(.terminal) }
    }

    func toggleDiffPane() {
        if rightPaneVisible && rightPaneTool == .diff { closeRightPane() } else { openRightPane(.diff) }
    }

    func openVariantCompare(_ groupId: UUID) {
        compareVariantGroupId = groupId
    }

    func addReviewComment(filePath: String, lineNumber: Int?, linePreview: String, comment: String) {
        let trimmed = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pendingReviewComments.append(ReviewCommentChip(
            filePath: filePath,
            lineNumber: lineNumber,
            linePreview: linePreview,
            comment: trimmed
        ))
        focusComposerToken &+= 1
        controller.showToast("Added review comment on \(URL(fileURLWithPath: filePath).lastPathComponent)", icon: "text.bubble")
    }

    func citeBlock(_ blockId: UUID, excerpt: String? = nil) {
        guard let block = activeCanvas?.block(blockId) else { return }
        let raw = (excerpt ?? block.responseMarkdown).trimmingCharacters(in: .whitespacesAndNewlines)
        let source = raw.isEmpty ? block.promptText : raw
        let capped = String(source.prefix(480))
        guard !capped.isEmpty else { return }
        pendingCitations.append(CitedExcerptChip(
            sourceBlockId: blockId,
            sourceTitle: WorkspaceController.title(from: block.promptText),
            excerpt: capped
        ))
        focusComposerToken &+= 1
        controller.showToast("Quoted card in composer", icon: "quote.opening")
    }

    func executePlan(from blockId: UUID, steps: [PlanStep], mode: PlanExecutionMode, assignment: PlanAgentAssignment) {
        guard let cid = activeCanvasId else { return }
        controller.executePlanSteps(in: cid, from: blockId, steps: steps, mode: mode, assignment: assignment, heights: camera.cardHeights)
    }

    func showTerminal(cdToWorkspace: Bool = false) {
        openRightPane(.terminal)
        if cdToWorkspace { terminal.cdToWorkspace() }
    }

    func setRightPaneWidth(_ width: Double) {
        let w = width.isFinite ? clamp(width, Preferences.rightPaneMinWidth, Preferences.rightPaneMaxWidth) : Preferences.rightPaneDefaultWidth
        guard abs(rightPaneWidth - w) > 0.5 else { return }
        rightPaneWidth = w
        persistRightPane()
    }

    /// ⌘L (and ⌘⇧J) — open/focus right chat sidebar, or dock back to bottom pill if already visible.
    func toggleChatDockMode() {
        if isChatDockedVisible {
            setChatDockMode(.bottomPill)
        } else {
            setChatDockMode(.rightSidebar)
            focusComposerToken &+= 1
        }
    }

    func setChatDockMode(_ mode: ChatDockMode) {
        withAnimation(.easeOut(duration: 0.2)) { chatDockMode = mode }
        if mode == .rightSidebar {
            openRightPane(.chat)
        } else if rightPaneTool == .chat && rightPaneVisible {
            closeRightPane()
        }
        controller.preferences.chatDockMode = mode
        controller.savePreferences()
    }

    /// The bottom pill hides only while the chat is actually visible in the right pane.
    var isChatDockedVisible: Bool {
        chatDockMode == .rightSidebar && rightPaneVisible && rightPaneTool == .chat
    }

    private func persistRightPane() {
        guard !isEmbedded else { return }
        controller.preferences.rightPaneVisible = rightPaneVisible
        controller.preferences.rightPaneWidth = rightPaneWidth
        if !rightPaneTool.isSplit { controller.preferences.rightPaneLastTool = rightPaneTool.key }
        controller.savePreferences()
    }

    // MARK: Split canvas

    func openSplit(_ canvasId: UUID) {
        guard !isEmbedded else { return }
        controller.ensureLoaded(canvasId)
        guard controller.documents[canvasId] != nil else { return }
        if splitSession == nil || splitSession?.activeCanvasId != canvasId {
            splitSession?.commitCameraToDocument()
            splitSession = WindowSession(controller: controller, initialCanvasId: canvasId, embedded: true)
        }
        openRightPane(.splitCanvas(canvasId))
    }

    func closeSplit() {
        splitSession?.commitCameraToDocument()
        splitSession = nil
        if rightPaneTool.isSplit {
            rightPaneTool = .hub
            if rightPaneVisible { closeRightPane() }
        }
    }

    /// Swap the main canvas with the split one.
    func swapSplitWithMain() {
        guard let split = splitSession, let other = split.activeCanvasId, let main = activeCanvasId else { return }
        split.commitCameraToDocument()
        commitCameraToDocument()
        selectCanvas(other)
        splitSession = WindowSession(controller: controller, initialCanvasId: main, embedded: true)
        rightPaneTool = .splitCanvas(main)
    }
}

// MARK: - Canvas-level actions (⋮ menu, palette, sidebar)

extension WindowSession {
    func setArchived(_ id: UUID, _ archived: Bool) {
        controller.setArchived(id, archived)
        if archived {
            for s in controller.sessions where s.activeCanvasId == id && !s.isEmbedded { s.canvasWasArchived(id) }
        }
        controller.showToast(archived ? "Canvas archived" : "Canvas restored", icon: "archivebox")
    }

    fileprivate func canvasWasArchived(_ id: UUID) {
        if splitSession?.activeCanvasId == id { closeSplit() }
        if let next = controller.sortedSummaries.first(where: { !$0.isArchived && $0.id != id }) {
            selectCanvas(next.id)
        } else {
            _ = newCanvas()
        }
    }

    func copyToPasteboard(_ text: String, toast: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        controller.showToast(toast, icon: "doc.on.doc")
    }

    func copyCanvasMarkdown() {
        guard let doc = activeCanvas else { return }
        copyToPasteboard(CanvasExporter.markdown(for: doc), toast: "Canvas copied as Markdown")
    }

    func copySelectedBlockMarkdown() {
        guard let id = pageBlockId ?? selectedBlockId, let b = activeCanvas?.block(id) else {
            controller.showToast("Select a card first", icon: "hand.tap", isError: true)
            return
        }
        copyToPasteboard(CanvasExporter.markdown(for: b), toast: "Card copied as Markdown")
    }

    func copyWorkspacePath() {
        guard let doc = activeCanvas else { return }
        let path = doc.workspacePath ?? controller.outputDirectory(for: doc.id).path
        copyToPasteboard(path, toast: "Path copied")
    }

    func setContextScope(_ scope: CanvasContextScope) {
        guard let id = activeCanvasId else { return }
        controller.setContextScope(id, scope)
        controller.showToast("Context: \(scope.label)", icon: "square.stack.3d.up")
    }

    /// Opens a Data attach panel (linked references, zero copy).
    func addDataInputs() {
        guard let id = activeCanvasId else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add Input"
        panel.message = "Attach files or folders to this canvas. Auth links them in place (no copy)."
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let added = controller.addDataItems(panel.urls, to: id)
        if !added.isEmpty { controller.showToast("Added \(added.count) item\(added.count == 1 ? "" : "s") to Data", icon: "tablecells") }
    }

    /// Copies files into Auth's managed Data folder (warns above 500 MB).
    func uploadDataFiles() {
        guard let id = activeCanvasId else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Upload"
        panel.message = "Copy files into this canvas's Data folder."
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let urls = panel.urls
        let total = WorkspaceController.totalFileSize(urls)
        if total > WorkspaceController.uploadWarningBytes {
            let alert = NSAlert()
            alert.messageText = "Copy \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file)) into Auth?"
            alert.informativeText = "Large datasets are usually better linked with “Add Input”, which references the file in place without duplicating it on disk."
            alert.addButton(withTitle: "Link Instead")
            alert.addButton(withTitle: "Copy Anyway")
            alert.addButton(withTitle: "Cancel")
            switch alert.runModal() {
            case .alertFirstButtonReturn: controller.addDataItems(urls, to: id); return
            case .alertSecondButtonReturn: break
            default: return
            }
        }
        controller.uploadDataFilesAsync(urls, to: id)
    }

    /// Drag-and-drop of Finder files onto the canvas or composer.
    func attachDroppedFiles(_ urls: [URL]) {
        guard let id = activeCanvasId, !urls.isEmpty else { return }
        let added = controller.addDataItems(urls, to: id)
        if added.isEmpty {
            controller.showToast("Already in Data", icon: "tablecells")
        } else {
            controller.showToast("Attached \(added.count) item\(added.count == 1 ? "" : "s") to Data", icon: "tablecells")
        }
    }
}
