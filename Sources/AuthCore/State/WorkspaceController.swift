import AppKit
import SwiftUI

/// Shared app state for every window: canvases, streaming, agents, permissions, persistence.
/// Per-window view state (active canvas, selection, page, camera, right pane) lives in `WindowSession`.
@MainActor
final class WorkspaceController: ObservableObject {
    let store: CanvasStore
    let agents: AgentManager

    @Published var summaries: [CanvasSummary] = []
    @Published var documents: [UUID: CanvasDocument] = [:]
    @Published var preferences: Preferences
    @Published var pendingPermissions: [PendingPermissionRequest] = []
    @Published var signInProvider: AgentProvider?
    @Published var isAppOccluded: Bool = false
    /// Transient status pill (agent connection tests, palette feedback).
    @Published var toast: Toast?
    private var toastWork: DispatchWorkItem?
    lazy var resourceMonitor = ResourceMonitor(controller: self)
    let streamingStore = StreamingStore()
    let usageTracker: UsageTracker
    let quotaService = QuotaService()
    let attentionManager = AttentionManager()
    let remoteApprovals = RemoteApprovals()
    let promptStash: PromptStashStore
    private var idleSleepTimer: Timer?
    private var stallWatchdogTimer: Timer?

    /// Every live window/split session (weak).
    private var sessionRefs: [WeakSession] = []
    /// The session of the key window (menus and shortcuts act on it).
    weak var focusedSession: WindowSession?
    /// Per ACP session: which canvas cards and data it has already been told about (full-canvas context).
    var sessionKnownState: [String: SessionContextSnapshot] = [:]
    /// Per-canvas multi-step Undo/Redo stacks (up to 50 steps each).
    var undoStacks: [UUID: CanvasUndoStack] = [:]

    private struct WeakSession {
        weak var value: WindowSession?
    }

    struct Toast: Equatable {
        var id = UUID()
        var text: String
        var icon: String
        var isError = false
    }

    struct QueuedPrompt: Identifiable, Equatable, Sendable {
        var id = UUID()
        var canvasId: UUID
        var parentBlockId: UUID?
        var text: String
        var agent: AgentProvider
        var model: String?
        var effort: String?
        var useAuto = false
        var routingText: String? = nil
        var createdAt = Date()
    }

    // Streaming bookkeeping
    var sessionOwners: [String: (canvas: UUID, block: UUID)] = [:]
    var activeRunTokens: [UUID: UUID] = [:]
    var cancelRequested: Set<UUID> = []
    var terminalCodexThreads: Set<String> = []
    var busyVariantGroups: Set<UUID> = []
    var awaitingSignInReturn: Set<AgentProvider> = []
    @Published var queuedPrompts: [UUID: [QueuedPrompt]] = [:]

    private var saveWork: [UUID: DispatchWorkItem] = [:]
    private var viewportSaveWork: [UUID: DispatchWorkItem] = [:]
    private var indexSaveWork: DispatchWorkItem?
    private var prefsSaveWork: DispatchWorkItem?
    private var dirtyCanvasIds: Set<UUID> = []
    private var canvasLastAccess: [UUID: Date] = [:]
    static let maxResidentIdleCanvases = 6
    let ioQueue = DispatchQueue(label: "auth.persistence", qos: .utility)

    init(store: CanvasStore = CanvasStore()) {
        self.store = store
        let prefs = store.loadPreferences()
        preferences = prefs
        Theme.useSystemFont = prefs.useSystemFont
        usageTracker = UsageTracker(store: store)
        promptStash = PromptStashStore(rootDirectory: store.root)
        agents = AgentManager(
            probeDirectory: store.scratchRoot.appendingPathComponent("_probe", isDirectory: true),
            codexHome: store.root.appendingPathComponent("Codex", isDirectory: true)
        )
        agents.binaryOverrides = Dictionary(uniqueKeysWithValues: AgentProvider.allCases.compactMap { p in
            prefs.binaryOverride(for: p).map { (p, $0) }
        })
        agents.refreshBinaryStatus()
        agents.preloadCachedCatalogs(store.loadCatalogCache())
        agents.onCatalogUpdated = { [weak self] cats in
            guard let self else { return }
            let store = self.store
            self.ioQueue.async { try? store.saveCatalogCache(cats) }
        }
        agents.onCodexTurnStarted = { [weak self] thread, turn in
            guard let self, let owner = self.sessionOwners[thread] else { return }
            self.mutateBlock(owner.canvas, owner.block, touch: false) { $0.codexTurnId = turn }
        }
        agents.onCodexRequestResolved = { [weak self] thread, id in
            self?.clearResolvedCodexRequest(threadId: thread, rpcId: id)
        }
        agents.onSessionUpdate = { [weak self] p, sid, update in self?.handleSessionUpdate(p, sid, update) }
        agents.onPromptUsage = { [weak self] p, sid, result in self?.handlePromptUsage(p, sid, result) }
        agents.onRateLimitEvent = { [weak self] p, sid, payload in self?.handleRateLimitEvent(p, sid, payload) }
        agents.onPermissionRequest = { [weak self] req in self?.handlePermissionRequest(req) }
        agents.onAgentExited = { [weak self] p in
            self?.handleAgentExited(p)
            self?.stopIdleSleepTimerIfUnused()
        }
        agents.onAgentLaunched = { [weak self] in self?.startIdleSleepTimerIfNeeded() }
        streamingStore.onPeriodicCheckpoint = { [weak self] canvasId, blockId, resp, think in
            self?.commitStreamCheckpoint(canvasId: canvasId, blockId: blockId, response: resp, thinking: think)
        }

        summaries = store.loadIndex()
        if summaries.isEmpty { createCanvasDocument() }
    }

    // MARK: Sessions

    func register(_ session: WindowSession) {
        sessionRefs.removeAll { $0.value == nil }
        sessionRefs.append(WeakSession(value: session))
        if focusedSession == nil && !session.isEmbedded { focusedSession = session }
    }

    /// All live sessions, including split-pane ones.
    var sessions: [WindowSession] {
        sessionRefs.compactMap(\.value)
    }

    /// The canvas a new window should open on.
    func initialCanvasId() -> UUID {
        let visible = summaries.filter { !$0.isArchived }
        if let last = preferences.lastCanvasId, summaries.contains(where: { $0.id == last }) { return last }
        if let first = visible.first ?? summaries.first { return first.id }
        return createCanvasDocument()
    }

    /// Loads a canvas for display (interrupted streams from a previous run become cancelled).
    @discardableResult
    func loadForDisplay(_ id: UUID) -> Bool {
        canvasLastAccess[id] = Date()
        if documents[id] != nil {
            evictIdleCanvasesIfNeeded()
            return true
        }
        guard var doc = store.loadCanvas(id) else {
            summaries.removeAll { $0.id == id }
            return false
        }
        for i in doc.blocks.indices where doc.blocks[i].status.isActive && !isLive(doc.blocks[i].id) {
            doc.blocks[i].status = .cancelled
            if doc.blocks[i].errorMessage == nil { doc.blocks[i].errorMessage = "Interrupted when Auth last quit." }
        }
        for i in doc.blocks.indices {
            guard let run = doc.blocks[i].reviewRun else { continue }
            let reviewerStatus = doc.block(run.reviewerId)?.status
            switch run.phase {
            case .implementing where !doc.blocks[i].status.isActive:
                doc.blocks[i].reviewRun?.phase = .stopped
            case .reviewing where reviewerStatus?.isActive != true:
                doc.blocks[i].reviewRun?.phase = reviewerStatus == .completed
                    ? .waitingForApproval : .stopped
            default:
                break
            }
        }
        documents[id] = doc
        let recent = Date().addingTimeInterval(-7 * 24 * 3600)
        for block in doc.blocks.suffix(24) where block.updatedAt > recent && !block.status.isActive {
            if let kind = block.failureKind, kind == .quotaExhausted || kind == .rateLimited {
                rememberAutoQuota(block.agent, failure: FailureClassification(kind: kind, resetAt: block.failureResetAt,
                    cleanMessage: block.errorMessage ?? ""), modelFamily: block.failureLimitFamily, at: block.updatedAt)
            } else if block.toolCalls.isEmpty, let notice = UsageLimit.notice(block.responseMarkdown, now: block.updatedAt) {
                rememberAutoQuota(block.agent, failure: notice, at: block.updatedAt)
            }
        }
        if let saved = doc.sessionSnapshots {
            for (sid, snap) in saved where sessionKnownState[sid] == nil {
                sessionKnownState[sid] = snap
            }
        }
        evictIdleCanvasesIfNeeded()
        return true
    }

    private func isLive(_ blockId: UUID) -> Bool {
        sessionOwners.values.contains { $0.block == blockId }
    }

    func mutateCanvas(_ id: UUID?, touch: Bool = true, _ body: (inout CanvasDocument) -> Void) {
        guard let id, var doc = documents[id] else { return }
        body(&doc)
        if touch { doc.updatedAt = Date() }
        documents[id] = doc
        canvasLastAccess[id] = Date()
        dirtyCanvasIds.insert(id)
        scheduleSave(id)
    }

    func mutateBlock(_ canvasId: UUID, _ blockId: UUID, touch: Bool = true, streaming: Bool = false, _ body: (inout BlockNode) -> Void) {
        guard var doc = documents[canvasId], let i = doc.index(of: blockId) else { return }
        body(&doc.blocks[i])
        if touch {
            doc.blocks[i].updatedAt = Date()
            doc.updatedAt = Date()
        }
        documents[canvasId] = doc
        canvasLastAccess[canvasId] = Date()
        dirtyCanvasIds.insert(canvasId)
        scheduleSave(canvasId, streaming: streaming)
    }

    func workingDirectory(for doc: CanvasDocument) -> String {
        if let w = doc.workspacePath, FileManager.default.fileExists(atPath: w) { return w }
        return store.scratchDirectory(for: doc.id).path
    }

    // MARK: Canvases

    /// Creates an empty canvas document (does not select it — sessions do that).
    @discardableResult
    func createCanvasDocument(title: String? = nil) -> UUID {
        var doc = CanvasDocument(defaultAgent: preferences.defaultAgent, permissionPolicy: preferences.defaultPermissionPolicy)
        let n = summaries.count + 1
        doc.title = title ?? (n == 1 ? "Untitled Canvas" : "Untitled Canvas \(n)")
        documents[doc.id] = doc
        canvasLastAccess[doc.id] = Date()
        dirtyCanvasIds.insert(doc.id)
        summaries.insert(doc.summary, at: 0)
        saveNow(doc.id)
        evictIdleCanvasesIfNeeded()
        return doc.id
    }

    func renameCanvas(_ id: UUID, to title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        ensureLoaded(id)
        mutateCanvas(id) { $0.title = String(t.prefix(120)) }
    }

    /// Copies a canvas (sessions are not shared: the copy re-sends context instead).
    @discardableResult
    func duplicateCanvasDocument(_ id: UUID) -> UUID? {
        ensureLoaded(id)
        guard let src = documents[id] else { return nil }
        var copy = src
        copy.id = UUID()
        copy.title = src.title + " Copy"
        copy.createdAt = Date()
        copy.updatedAt = Date()
        copy.isPinned = false
        copy.isArchived = false
        copy.dataItems = src.dataItems.filter { $0.storageKind == .linkedReference }
        copy.codexSourceThreadId = nil
        copy.codexWorkspaceWrite = nil
        for i in copy.blocks.indices {
            copy.blocks[i].acpSessionId = nil
            copy.blocks[i].codexTurnId = nil
            copy.blocks[i].ownsSessionTip = false
            copy.blocks[i].reviewRun = nil
            copy.blocks[i].reviewSourceId = nil
            copy.blocks[i].worktreePath = nil
            copy.blocks[i].worktreeBranch = nil
            copy.blocks[i].variantGroupId = nil
            if var revisions = copy.blocks[i].revisions {
                for j in revisions.indices {
                    revisions[j].codexThreadId = nil
                    revisions[j].codexTurnId = nil
                }
                copy.blocks[i].revisions = revisions
            }
            if copy.blocks[i].status.isActive { copy.blocks[i].status = .cancelled }
        }
        documents[copy.id] = copy
        summaries.insert(copy.summary, at: 0)
        saveNow(copy.id)
        return copy.id
    }

    /// Clones `rootBlockId` and its descendants into a new standalone canvas (fresh IDs, no sessions).
    @discardableResult
    func forkSubtreeToNewCanvas(from sourceCanvasId: UUID, rootBlockId: UUID) -> UUID? {
        ensureLoaded(sourceCanvasId)
        guard let src = documents[sourceCanvasId], let root = src.block(rootBlockId) else { return nil }
        let ids = src.subtreeIds(of: rootBlockId)
        var remap: [UUID: UUID] = [:]
        for id in ids { remap[id] = UUID() }
        let dx = -root.position.x, dy = -root.position.y
        var blocks: [BlockNode] = []
        for b in src.blocks where ids.contains(b.id) {
            var c = b
            c.id = remap[b.id]!
            c.parentId = b.id == rootBlockId ? nil : b.parentId.flatMap { remap[$0] }
            c.position = CanvasPoint(x: b.position.x + dx, y: b.position.y + dy)
            c.acpSessionId = nil
            c.ownsSessionTip = false
            c.reviewRun = nil
            c.reviewSourceId = nil
            c.worktreePath = nil
            c.worktreeBranch = nil
            c.variantGroupId = nil
            if c.status.isActive { c.status = .cancelled }
            blocks.append(c)
        }
        var doc = CanvasDocument(defaultAgent: src.defaultAgent)
        doc.title = "Fork: " + WorkspaceController.title(from: root.promptText)
        doc.workspacePath = src.workspacePath
        doc.permissionPolicy = src.permissionPolicy
        doc.contextScope = src.contextScope
        doc.dataItems = src.dataItems.filter { $0.storageKind == .linkedReference }
        doc.blocks = blocks
        doc.connectors = Self.remapConnectors(src.connectors, remap: remap)
        documents[doc.id] = doc
        summaries.insert(doc.summary, at: 0)
        saveNow(doc.id)
        return doc.id
    }

    /// Clones an arbitrary multi-selection of blocks (preserving links between selected blocks) into a new canvas.
    @discardableResult
    func forkSelectionToNewCanvas(from sourceCanvasId: UUID, blockIds: Set<UUID>) -> UUID? {
        ensureLoaded(sourceCanvasId)
        guard let src = documents[sourceCanvasId] else { return nil }
        let selected = src.blocks.filter { blockIds.contains($0.id) }
        guard let first = selected.min(by: { ($0.position.x, $0.position.y) < ($1.position.x, $1.position.y) }) else { return nil }
        var remap: [UUID: UUID] = [:]
        for b in selected { remap[b.id] = UUID() }
        let dx = -first.position.x, dy = -first.position.y
        var blocks: [BlockNode] = []
        for b in selected {
            var c = b
            c.id = remap[b.id]!
            c.parentId = b.parentId.flatMap { remap[$0] }
            c.position = CanvasPoint(x: b.position.x + dx, y: b.position.y + dy)
            c.acpSessionId = nil
            c.ownsSessionTip = false
            c.reviewRun = nil
            c.reviewSourceId = nil
            c.worktreePath = nil
            c.worktreeBranch = nil
            c.variantGroupId = nil
            if c.status.isActive { c.status = .cancelled }
            blocks.append(c)
        }
        var doc = CanvasDocument(defaultAgent: src.defaultAgent)
        doc.title = "Selection (\(blocks.count)): " + WorkspaceController.title(from: first.promptText)
        doc.workspacePath = src.workspacePath
        doc.permissionPolicy = src.permissionPolicy
        doc.contextScope = src.contextScope
        doc.dataItems = src.dataItems.filter { $0.storageKind == .linkedReference }
        doc.blocks = blocks
        doc.connectors = Self.remapConnectors(src.connectors, remap: remap)
        documents[doc.id] = doc
        summaries.insert(doc.summary, at: 0)
        saveNow(doc.id)
        return doc.id
    }

    /// Clones any visual connector whose both endpoints survived a fork/selection copy, remapping IDs.
    private static func remapConnectors(_ connectors: [CanvasConnector], remap: [UUID: UUID]) -> [CanvasConnector] {
        connectors.compactMap { conn in
            guard let from = remap[conn.fromBlockId], let to = remap[conn.toBlockId] else { return nil }
            return CanvasConnector(id: UUID(), fromBlockId: from, toBlockId: to,
                                   fromAnchor: conn.fromAnchor, toAnchor: conn.toAnchor,
                                   color: conn.color, style: conn.style, label: conn.label,
                                   createdAt: conn.createdAt)
        }
    }

    func setPinned(_ id: UUID, _ pinned: Bool) {
        ensureLoaded(id)
        mutateCanvas(id, touch: false) { $0.isPinned = pinned }
        saveNow(id)
    }

    func setArchived(_ id: UUID, _ archived: Bool) {
        ensureLoaded(id)
        mutateCanvas(id, touch: false) {
            $0.isArchived = archived
            if archived { $0.isPinned = false }
        }
        saveNow(id)
    }

    func setContextScope(_ id: UUID, _ scope: CanvasContextScope) {
        mutateCanvas(id, touch: false) { $0.contextScope = scope }
    }

    // MARK: Undo / Redo

    private func undoStack(for id: UUID) -> CanvasUndoStack {
        if let existing = undoStacks[id] { return existing }
        let s = CanvasUndoStack()
        undoStacks[id] = s
        return s
    }

    func canUndo(in canvasId: UUID?) -> Bool {
        guard let canvasId else { return false }
        return undoStacks[canvasId]?.canUndo ?? false
    }

    func canRedo(in canvasId: UUID?) -> Bool {
        guard let canvasId else { return false }
        return undoStacks[canvasId]?.canRedo ?? false
    }

    func undoLabel(in canvasId: UUID?) -> String? {
        canvasId.flatMap { undoStacks[$0]?.undoLabel }
    }

    func redoLabel(in canvasId: UUID?) -> String? {
        canvasId.flatMap { undoStacks[$0]?.redoLabel }
    }

    func captureSnapshot(in canvasId: UUID?, label: String) -> CanvasSnapshot? {
        guard let canvasId, let doc = documents[canvasId] else { return nil }
        return CanvasSnapshot(label: label, blocks: doc.blocks, connectors: doc.connectors)
    }

    func recordUndo(in canvasId: UUID?, label: String) {
        guard let snap = captureSnapshot(in: canvasId, label: label), let canvasId else { return }
        undoStack(for: canvasId).record(snap)
    }

    func pushUndoSnapshot(_ snapshot: CanvasSnapshot?, in canvasId: UUID?) {
        guard let snapshot, let canvasId else { return }
        undoStack(for: canvasId).record(snapshot)
    }

    @discardableResult
    func undo(in canvasId: UUID) -> String? {
        guard let doc = documents[canvasId] else { return nil }
        let current = CanvasSnapshot(label: "", blocks: doc.blocks, connectors: doc.connectors)
        guard let restored = undoStack(for: canvasId).undo(current: current) else { return nil }
        applySnapshot(restored, to: canvasId)
        return restored.label
    }

    @discardableResult
    func redo(in canvasId: UUID) -> String? {
        guard let doc = documents[canvasId] else { return nil }
        let current = CanvasSnapshot(label: "", blocks: doc.blocks, connectors: doc.connectors)
        guard let restored = undoStack(for: canvasId).redo(current: current) else { return nil }
        applySnapshot(restored, to: canvasId)
        return restored.label
    }

    private func applySnapshot(_ snapshot: CanvasSnapshot, to canvasId: UUID) {
        guard let current = documents[canvasId] else { return }
        let keptIds = Set(snapshot.blocks.map(\.id))
        let removedIds = Set(current.blocks.map(\.id)).subtracting(keptIds)
        for id in removedIds {
            if current.block(id)?.status.isActive == true { stopBlock(id, canvasId: canvasId) }
            streamingStore.drop(blockId: id)
        }
        cancelPermissions { $0.blockId.map(removedIds.contains) ?? false }
        mutateCanvas(canvasId) { d in
            d.blocks = snapshot.blocks
            d.connectors = snapshot.connectors
        }
        invalidateSessionFingerprints(in: canvasId)
        saveNow(canvasId)
        for s in sessions { s.snapshotApplied(canvasId: canvasId, validBlockIds: keptIds, validConnectorIds: Set(snapshot.connectors.map(\.id))) }
    }

    /// Cancels dangling permission requests when an agent worker exits unexpectedly.
    func handleAgentExited(_ provider: AgentProvider) {
        cancelPermissions { $0.provider == provider }
    }

    /// Saves a session's context fingerprint map in memory and on the canvas (pruned & capped to keep JSON small).
    func persistSessionSnapshot(_ snapshot: SessionContextSnapshot, sessionId: String, in canvasId: UUID) {
        sessionKnownState[sessionId] = snapshot
        guard var doc = documents[canvasId] else { return }
        var map = doc.sessionSnapshots ?? [:]
        map[sessionId] = snapshot
        let activeSessionIds = Set(doc.blocks.compactMap(\.acpSessionId))
        if map.count > 16 {
            map = map.filter { $0.key == sessionId || activeSessionIds.contains($0.key) }
            while map.count > 16, let dropKey = map.keys.first(where: { $0 != sessionId }) {
                map.removeValue(forKey: dropKey)
            }
        }
        doc.sessionSnapshots = map
        documents[canvasId] = doc
        scheduleSave(canvasId)
    }

    /// Invalidates cached card fingerprints on a canvas so warm sessions re-read edited, retried, or undone cards.
    func invalidateSessionFingerprints(in canvasId: UUID, blockIds: Set<UUID>? = nil) {
        let currentById: [UUID: BlockNode] = documents[canvasId].map { doc in
            Dictionary(doc.blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        } ?? [:]

        func prune(_ snap: inout SessionContextSnapshot) {
            if let blockIds {
                for id in blockIds { snap.seenBlockFingerprints.removeValue(forKey: id) }
            } else {
                // Reconcile after Undo/Redo: drop IDs whose content differs from current blocks; keep missing IDs so `<canvas_removed>` triggers.
                for (id, fp) in snap.seenBlockFingerprints {
                    guard let current = currentById[id] else { continue }
                    if fp != CanvasContextBuilder.blockFingerprint(current) {
                        snap.seenBlockFingerprints.removeValue(forKey: id)
                    }
                }
            }
        }

        for sid in Array(sessionKnownState.keys) where sessionKnownState[sid]?.canvasId == canvasId {
            if var s = sessionKnownState[sid] {
                prune(&s)
                sessionKnownState[sid] = s
            }
        }
        if var doc = documents[canvasId], var persisted = doc.sessionSnapshots {
            for sid in Array(persisted.keys) {
                if var s = persisted[sid] {
                    prune(&s)
                    persisted[sid] = s
                }
            }
            doc.sessionSnapshots = persisted
            documents[canvasId] = doc
        }
    }

    func deleteCanvas(_ id: UUID) {
        if let doc = documents[id] {
            for b in doc.blocks where b.status.isActive { stopBlock(b.id, canvasId: id) }
        }
        saveWork[id]?.cancel()
        documents[id] = nil
        summaries.removeAll { $0.id == id }
        sessionKnownState = sessionKnownState.filter { $0.value.canvasId != id }
        undoStacks[id] = nil
        ioQueue.async { [store] in store.deleteCanvas(id) }
        saveIndexSoon()
        if summaries.isEmpty { createCanvasDocument() }
        for s in sessions { s.canvasWasDeleted(id) }
    }

    /// Canvases grouped for the left sidebar.
    var pinnedSummaries: [CanvasSummary] { sortedSummaries.filter { $0.isPinned && !$0.isArchived } }
    var activeSummaries: [CanvasSummary] { sortedSummaries.filter { !$0.isPinned && !$0.isArchived } }
    var archivedSummaries: [CanvasSummary] { sortedSummaries.filter(\.isArchived) }

    func ensureLoaded(_ id: UUID) {
        canvasLastAccess[id] = Date()
        if documents[id] == nil, let doc = store.loadCanvas(id) {
            documents[id] = doc
            evictIdleCanvasesIfNeeded()
        }
    }

    private func evictIdleCanvasesIfNeeded() {
        guard documents.count > Self.maxResidentIdleCanvases else { return }
        var protected = streamingStore.activeCanvasIds
        for s in sessions {
            if let aid = s.activeCanvasId { protected.insert(aid) }
        }
        for owner in sessionOwners.values { protected.insert(owner.canvas) }
        for p in pendingPermissions {
            if let cid = p.canvasId { protected.insert(cid) }
        }

        let idle = documents.keys
            .filter { !protected.contains($0) }
            .sorted { (canvasLastAccess[$0] ?? .distantPast) < (canvasLastAccess[$1] ?? .distantPast) }
        guard idle.count > Self.maxResidentIdleCanvases else { return }
        for victim in idle.prefix(idle.count - Self.maxResidentIdleCanvases) {
            if dirtyCanvasIds.contains(victim) {
                saveNow(victim)
            }
            documents.removeValue(forKey: victim)
            undoStacks.removeValue(forKey: victim)
            sessionKnownState = sessionKnownState.filter { $0.value.canvasId != victim }
        }
    }

    func revealWorkspace(_ id: UUID) {
        ensureLoaded(id)
        guard let path = documents[id]?.workspacePath else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    // MARK: Workspace folder & policy

    func chooseWorkspaceFolder(for id: UUID) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Attach Folder"
        panel.message = "Choose a project folder the agents may read and edit for this canvas."
        if let current = documents[id]?.workspacePath { panel.directoryURL = URL(fileURLWithPath: current) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        mutateCanvas(id) {
            $0.workspacePath = url.standardizedFileURL.path
            $0.codexWorkspaceWrite = nil
        }
    }

    func detachWorkspace(_ id: UUID) {
        mutateCanvas(id) {
            $0.workspacePath = nil
            $0.codexWorkspaceWrite = nil
            if $0.permissionPolicy == .auto { $0.permissionPolicy = .default }
        }
    }

    func warmUpAgents() {
        for p in AgentProvider.allCases where p != .codex { agents.ensureCatalog(p) }
    }

    func startStallWatchdogIfNeeded() {
        guard stallWatchdogTimer == nil, streamingStore.hasActiveStreams else { return }
        let t = Timer(timeInterval: 3.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkStreamStalls() }
        }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        stallWatchdogTimer = t
    }

    func stopStallWatchdogIfIdle() {
        guard !streamingStore.hasActiveStreams else { return }
        stallWatchdogTimer?.invalidate()
        stallWatchdogTimer = nil
    }

    func checkStreamStalls(now: Date = Date()) {
        let awaitingPermIds = Set(pendingPermissions.compactMap(\.blockId))
        streamingStore.evaluateStalls(
            now: now,
            thresholdSeconds: preferences.streamStallTimeoutSeconds,
            awaitingPermissionIds: awaitingPermIds
        )
        stopStallWatchdogIfIdle()
    }

    private func startIdleSleepTimerIfNeeded() {
        guard idleSleepTimer == nil else { return }
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIdleAgents() }
        }
        t.tolerance = 15
        RunLoop.main.add(t, forMode: .common)
        idleSleepTimer = t
    }

    private func stopIdleSleepTimerIfUnused() {
        guard agents.childPids().isEmpty else { return }
        idleSleepTimer?.invalidate()
        idleSleepTimer = nil
    }

    func checkIdleAgents() {
        let mins = preferences.idleAgentSleepMinutes
        guard mins > 0 else { return }
        let streaming = streamingProviders
        _ = agents.sleepIdleAgents(olderThan: TimeInterval(mins * 60), streamingProviders: streaming)
        stopIdleSleepTimerIfUnused()
    }

    var streamingProviders: Set<AgentProvider> {
        var out = Set<AgentProvider>()
        for owner in sessionOwners.values {
            if let a = documents[owner.canvas]?.block(owner.block)?.agent { out.insert(a) }
        }
        return out
    }

    @discardableResult
    func sleepIdleAgentsNow() -> Int {
        let streaming = streamingProviders
        var slept = 0
        for p in AgentProvider.allCases where !streaming.contains(p) {
            if agents.state(p) == .ready {
                agents.terminate(p, wait: false)
                slept += 1
            }
        }
        if slept > 0 {
            showToast("Slept \(slept) idle agent\(slept == 1 ? "" : "s")", icon: "moon.zzz.fill")
        } else {
            showToast("No idle agents running", icon: "checkmark.circle")
        }
        return slept
    }

    func handleAppDidBecomeActive() {
        if let viewing = focusedSession?.activeCanvasId {
            attentionManager.markCanvasViewed(viewing)
            updateAttentionTracking()
        }
        guard !awaitingSignInReturn.isEmpty else { return }
        let returning = awaitingSignInReturn
        awaitingSignInReturn.removeAll()
        for p in returning { restartAgent(p) }
    }

    func updateAttentionTracking() {
        let streamingCount = activeRunTokens.count
        let blockedCount = pendingPermissions.count
        attentionManager.updateStreamingCount(
            streamingCount,
            keepAwakeEnabled: preferences.keepAwakeWhileStreaming,
            blockedCount: blockedCount
        )
    }

    func handleRateLimitEvent(_ provider: AgentProvider, _ sessionId: String, _ payload: JSONValue) {
        let info = payload["rate_limit_info"] ?? payload["rateLimitInfo"] ?? payload["info"] ?? payload
        let label = info["rateLimitType"]?.string ?? info["rate_limit_type"]?.string ?? info["window"]?.string
        let status = info["status"]?.string?.lowercased()
        let reported = info["remainingFraction"]?.doubleValue ?? info["remaining_fraction"]?.doubleValue
            ?? info["utilization"]?.doubleValue.map { max(0, 1 - $0) }
        let fraction: Double? = ["rejected", "exhausted"].contains(status) ? 0
            : (reported ?? (status == "allowed_warning" ? 0.20 : nil))
        let resetAt: Date? = {
            let reset = info["resetsAt"] ?? info["resetAt"] ?? info["resets_at"] ?? info["reset_at"]
            if let ts = reset?.doubleValue, ts.isFinite {
                return Date(timeIntervalSince1970: ts > 10_000_000_000 ? ts / 1000.0 : ts)
            }
            if let str = reset?.string {
                let f = ISO8601DateFormatter()
                if let d = f.date(from: str) { return d }
            }
            return nil
        }()
        quotaService.recordObservedWindow(provider: provider, windowLabel: label, remainingFraction: fraction, resetAt: resetAt)
    }

    func jumpToNextAttentionCanvas() {
        guard let session = focusedSession ?? sessionRefs.compactMap(\.value).first else { return }
        let ordered = sortedSummaries.filter { !$0.isArchived }.map(\.id)
        let streamingCanvases = Set(sessionOwners.values.map(\.canvas))
        let blockedCanvases = Set(pendingPermissions.compactMap(\.canvasId))
        guard let nextId = attentionManager.nextAttentionCanvasId(
            orderedCanvasIds: ordered,
            streamingCanvasIds: streamingCanvases,
            blockedCanvasIds: blockedCanvases,
            currentCanvasId: session.activeCanvasId
        ) else {
            showToast("All canvases are up to date", icon: "checkmark.circle")
            return
        }
        session.selectCanvas(nextId)
        if let blockedBlock = pendingPermissions.first(where: { $0.canvasId == nextId })?.blockId {
            session.select(blockedBlock)
            session.centerOn(blockedBlock, animated: true)
        }
    }

    // MARK: Wave 3 Queue, Steering & Knowledge

    func enqueuePrompt(
        _ text: String,
        in canvasId: UUID,
        parentBlockId: UUID?,
        agent: AgentProvider,
        model: String?,
        effort: String?,
        useAuto: Bool = false,
        routingText: String? = nil
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var queue = queuedPrompts[canvasId] ?? []
        queue.append(QueuedPrompt(
            canvasId: canvasId,
            parentBlockId: parentBlockId,
            text: trimmed,
            agent: agent,
            model: model,
            effort: effort,
            useAuto: useAuto,
            routingText: routingText
        ))
        queuedPrompts[canvasId] = queue
        showToast("Queued prompt (#\(queue.count))", icon: "text.badge.plus")
    }

    func removeQueuedPrompt(_ id: UUID, in canvasId: UUID) {
        guard var queue = queuedPrompts[canvasId] else { return }
        queue.removeAll { $0.id == id }
        queuedPrompts[canvasId] = queue.isEmpty ? nil : queue
    }

    func steerActiveBlock(
        in canvasId: UUID,
        blockId: UUID,
        text: String,
        agent: AgentProvider,
        model: String?,
        effort: String?
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let block = documents[canvasId]?.block(blockId), block.agent == .codex {
            guard let threadId = block.acpSessionId else {
                showToast("Codex is still starting the turn.", isError: true)
                return
            }
            Task {
                do {
                    try await agents.steerCodex(threadId: threadId, text: trimmed)
                    showToast("Steered Codex turn")
                } catch {
                    showToast(AgentManager.short(error), isError: true)
                }
            }
            return
        }
        stopBlock(blockId, canvasId: canvasId)
        _ = submitPrompt(trimmed, in: canvasId, parentId: blockId, agent: agent, model: model, effort: effort)
        showToast("Steered turn onto updated instruction", icon: "arrow.triangle.turn.up.right.diamond")
    }

    func toggleKnowledgeItem(_ id: String, in canvasId: UUID) {
        mutateCanvas(canvasId) { doc in
            if let idx = doc.enabledKnowledgeIds.firstIndex(of: id) {
                doc.enabledKnowledgeIds.remove(at: idx)
            } else {
                doc.enabledKnowledgeIds.append(id)
            }
        }
        saveNow(canvasId)
    }

    // MARK: Toasts

    func showToast(_ text: String, icon: String = "checkmark.circle.fill", isError: Bool = false, duration: TimeInterval = 3.2) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { toast = Toast(text: text, icon: icon, isError: isError) }
        toastWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { withAnimation(.easeOut(duration: 0.25)) { self?.toast = nil } }
        }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func testAgentConnection(_ p: AgentProvider) {
        showToast("Testing \(p.displayName)…", icon: "stethoscope", duration: 60)
        Task {
            switch await agents.testConnection(p) {
            case .success(let msg): showToast(msg, icon: "checkmark.circle.fill", duration: 4.5)
            case .failure(let err): showToast("\(p.displayName): \(AgentManager.short(err))", icon: "exclamationmark.triangle.fill", isError: true, duration: 6)
            }
        }
    }

    // MARK: Composer defaults (sticky per provider)

    func defaultModel(for p: AgentProvider) -> String? {
        if let v = preferences.defaultModels[p.rawValue] { return v }
        return agents.catalog(p).modelOption?.currentValue
    }

    func defaultEffort(for p: AgentProvider) -> String? {
        if let v = preferences.defaultEfforts[p.rawValue] { return v }
        return agents.catalog(p).effortOption?.currentValue
    }

    func rememberComposerChoice(agent: AgentProvider, model: String?, effort: String?) {
        if let model { preferences.defaultModels[agent.rawValue] = model }
        if let effort { preferences.defaultEfforts[agent.rawValue] = effort }
        savePreferences()
    }

    // MARK: Preferences

    func updatePreferences(_ body: (inout Preferences) -> Void) {
        body(&preferences)
        Theme.useSystemFont = preferences.useSystemFont
        agents.binaryOverrides = Dictionary(uniqueKeysWithValues: AgentProvider.allCases.compactMap { p in
            preferences.binaryOverride(for: p).map { (p, $0) }
        })
        agents.refreshBinaryStatus()
        applyAppearance()
        savePreferences()
    }

    func applyAppearance() {
        switch preferences.appearance {
        case .system: NSApp.appearance = nil
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        }
        AppDelegate.shared?.refreshWindowAppearance()
    }

    func savePreferences() {
        prefsSaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let prefs = self.preferences
                self.ioQueue.async { [store = self.store] in try? store.savePreferences(prefs) }
            }
        }
        prefsSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    // MARK: Persistence

    /// Debounced save (400 ms normal edits, 6 s while streaming).
    func scheduleSave(_ id: UUID, streaming: Bool = false) {
        dirtyCanvasIds.insert(id)
        saveWork[id]?.cancel()
        viewportSaveWork[id]?.cancel()
        viewportSaveWork[id] = nil
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveNow(id) }
        }
        saveWork[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (streaming ? 6.0 : 0.4), execute: work)
    }

    /// Persists viewport pan/zoom after a 2s pause without mutating `@Published documents`.
    func scheduleViewportPersist(_ id: UUID) {
        dirtyCanvasIds.insert(id)
        viewportSaveWork[id]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, var docCopy = self.documents[id] else { return }
                if let viewer = ([self.focusedSession].compactMap { $0 } + self.sessions).first(where: {
                    $0.activeCanvasId == id && !$0.isEmbedded && $0.camera.hasMeasuredSize
                }) {
                    docCopy.viewport = viewer.camera.viewport
                }
                self.dirtyCanvasIds.remove(id)
                self.ioQueue.async { [store = self.store] in
                    if let data = try? CanvasStore.makeEncoder().encode(docCopy) {
                        try? store.atomicWrite(data, to: store.canvasURL(id))
                    }
                }
            }
        }
        viewportSaveWork[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }

    func saveNow(_ id: UUID) {
        saveWork[id]?.cancel()
        saveWork[id] = nil
        viewportSaveWork[id]?.cancel()
        viewportSaveWork[id] = nil
        dirtyCanvasIds.remove(id)
        guard var docCopy = documents[id] else { return }
        // Merge the viewport of the main window showing this canvas onto the saved copy.
        let viewer = ([focusedSession].compactMap { $0 } + sessions).first {
            $0.activeCanvasId == id && !$0.isEmbedded && $0.camera.hasMeasuredSize
        }
        if let viewer {
            docCopy.viewport = viewer.camera.viewport
        }
        if let i = summaries.firstIndex(where: { $0.id == id }) {
            if summaries[i] != docCopy.summary { summaries[i] = docCopy.summary }
        } else {
            summaries.insert(docCopy.summary, at: 0)
        }
        let store = self.store
        ioQueue.async {
            if let data = try? CanvasStore.makeEncoder().encode(docCopy) {
                try? store.atomicWrite(data, to: store.canvasURL(id))
            }
        }
        saveIndexSoon()
    }

    private func saveIndexSoon() {
        indexSaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let list = self.summaries
                self.ioQueue.async { [store = self.store] in try? store.saveIndex(list) }
            }
        }
        indexSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    var sortedSummaries: [CanvasSummary] { summaries.sorted { $0.updatedAt > $1.updatedAt } }

    /// Synchronous flush for quit.
    func flushAllSync() {
        var activeIds: Set<UUID> = []
        for s in sessions {
            if let aid = s.activeCanvasId { activeIds.insert(aid) }
            s.commitCameraToDocument()
        }
        saveWork.values.forEach { $0.cancel() }
        saveWork.removeAll()
        viewportSaveWork.values.forEach { $0.cancel() }
        viewportSaveWork.removeAll()
        indexSaveWork?.cancel()
        indexSaveWork = nil
        prefsSaveWork?.cancel()
        prefsSaveWork = nil
        flushTextBuffers()
        let flushIds = dirtyCanvasIds.union(activeIds)
        for id in flushIds {
            if let doc = documents[id] { try? store.saveCanvas(doc) }
        }
        dirtyCanvasIds.removeAll()
        let list = documents.values.reduce(into: summaries) { acc, doc in
            if let i = acc.firstIndex(where: { $0.id == doc.id }) { acc[i] = doc.summary }
        }
        try? store.saveIndex(list)
        try? store.savePreferences(preferences)
        ioQueue.sync {}
    }

    /// Quit: mark live turns as interrupted, persist everything, stop all agents.
    func shutdown() {
        remoteApprovals.stop()
        idleSleepTimer?.invalidate()
        idleSleepTimer = nil
        stallWatchdogTimer?.invalidate()
        stallWatchdogTimer = nil
        resourceMonitor.forceStop()
        for (sid, owner) in sessionOwners {
            if let b = documents[owner.canvas]?.block(owner.block) { agents.cancel(b.agent, sessionId: sid) }
            mutateBlock(owner.canvas, owner.block) {
                $0.status = .cancelled
                if $0.errorMessage == nil { $0.errorMessage = "Interrupted when Auth quit." }
            }
        }
        flushAllSync()
        usageTracker.saveNow(wait: true)
        attentionManager.shutdown()
        for s in sessions where s.hasTerminal { s.terminal.terminate(wait: true) }
        agents.terminateAll(wait: true)
    }
}
