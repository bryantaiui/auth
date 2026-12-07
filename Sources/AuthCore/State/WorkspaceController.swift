import AppKit
import SwiftUI

/// Central app state: canvases, selection, page mode, streaming, permissions, persistence.
@MainActor
final class WorkspaceController: ObservableObject {
    let store: CanvasStore
    let agents: AgentManager
    let camera = CanvasCamera()
    let zoom = ZoomState()

    @Published var summaries: [CanvasSummary] = []
    @Published var documents: [UUID: CanvasDocument] = [:]
    @Published var activeCanvasId: UUID?
    @Published var selectedBlockId: UUID?
    @Published var pageBlockId: UUID?
    @Published var preferences: Preferences
    @Published var pendingPermissions: [PendingPermissionRequest] = []
    @Published var signInProvider: AgentProvider?
    @Published var renamingCanvasId: UUID?
    @Published var composerAgent: AgentProvider
    /// Transient status pill (agent connection tests, palette feedback).
    @Published var toast: Toast?
    /// Command palette (⌘⇧P / ⌘F).
    @Published var paletteScope: CommandPaletteScope?
    /// Bumped by ⌘K: the primary composer (page or canvas) takes keyboard focus.
    @Published var focusComposerToken = 0
    /// Right-sidebar terminal session (created lazily on first show).
    lazy var terminal = TerminalSessionModel(controller: self)
    lazy var palette = CommandPaletteModel(controller: self)
    private var toastWork: DispatchWorkItem?

    struct Toast: Equatable {
        var id = UUID()
        var text: String
        var icon: String
        var isError = false
    }

    // Streaming bookkeeping
    var sessionOwners: [String: (canvas: UUID, block: UUID)] = [:]
    var cancelRequested: Set<UUID> = []
    var awaitingSignInReturn: Set<AgentProvider> = []
    var textBuffers: [UUID: (canvas: UUID, response: String, thinking: String)] = [:]
    var flushScheduled = false

    private var saveWork: [UUID: DispatchWorkItem] = [:]
    private var indexSaveWork: DispatchWorkItem?
    private let ioQueue = DispatchQueue(label: "auth.persistence", qos: .utility)
    private var appearanceObserver: Any?

    init(store: CanvasStore = CanvasStore()) {
        self.store = store
        let prefs = store.loadPreferences()
        preferences = prefs
        composerAgent = prefs.defaultAgent
        agents = AgentManager(probeDirectory: store.scratchRoot.appendingPathComponent("_probe", isDirectory: true))
        agents.binaryOverrides = Dictionary(uniqueKeysWithValues: AgentProvider.allCases.compactMap { p in
            prefs.binaryOverride(for: p).map { (p, $0) }
        })
        agents.refreshBinaryStatus()
        agents.onSessionUpdate = { [weak self] p, sid, update in self?.handleSessionUpdate(p, sid, update) }
        agents.onPermissionRequest = { [weak self] req in self?.handlePermissionRequest(req) }

        summaries = store.loadIndex()
        if summaries.isEmpty {
            createCanvas()
        } else {
            let target = prefs.lastCanvasId.flatMap { id in summaries.first { $0.id == id }?.id } ?? summaries[0].id
            selectCanvas(target)
        }
    }

    // MARK: Accessors

    var activeCanvas: CanvasDocument? { activeCanvasId.flatMap { documents[$0] } }
    var pageBlock: BlockNode? { activeCanvas?.block(pageBlockId) }
    var isPageMode: Bool { pageBlockId != nil }

    func mutateCanvas(_ id: UUID?, touch: Bool = true, _ body: (inout CanvasDocument) -> Void) {
        guard let id, var doc = documents[id] else { return }
        body(&doc)
        if touch { doc.updatedAt = Date() }
        documents[id] = doc
        scheduleSave(id)
    }

    func mutateBlock(_ canvasId: UUID, _ blockId: UUID, touch: Bool = true, _ body: (inout BlockNode) -> Void) {
        guard var doc = documents[canvasId], let i = doc.index(of: blockId) else { return }
        body(&doc.blocks[i])
        if touch {
            doc.blocks[i].updatedAt = Date()
            doc.updatedAt = Date()
        }
        documents[canvasId] = doc
        scheduleSave(canvasId)
    }

    func workingDirectory(for doc: CanvasDocument) -> String {
        if let w = doc.workspacePath, FileManager.default.fileExists(atPath: w) { return w }
        return store.scratchDirectory(for: doc.id).path
    }

    // MARK: Canvases

    @discardableResult
    func createCanvas() -> UUID {
        commitCameraToDocument()
        var doc = CanvasDocument(defaultAgent: preferences.defaultAgent)
        let n = summaries.count + 1
        doc.title = n == 1 ? "Untitled Canvas" : "Untitled Canvas \(n)"
        documents[doc.id] = doc
        summaries.insert(doc.summary, at: 0)
        saveNow(doc.id)
        selectCanvas(doc.id)
        return doc.id
    }

    func selectCanvas(_ id: UUID) {
        if id == activeCanvasId, documents[id] != nil { return }
        commitCameraToDocument()
        if documents[id] == nil {
            guard var doc = store.loadCanvas(id) else { summaries.removeAll { $0.id == id }; return }
            // Anything left "streaming" from a previous run was interrupted.
            for i in doc.blocks.indices where doc.blocks[i].status.isActive {
                doc.blocks[i].status = .cancelled
                if doc.blocks[i].errorMessage == nil { doc.blocks[i].errorMessage = "Interrupted when Auth last quit." }
            }
            documents[id] = doc
        }
        pageBlockId = nil
        zoom.morphProgress = 0
        zoom.exitCharge = 0
        selectedBlockId = nil
        activeCanvasId = id
        camera.viewport = documents[id]?.viewport ?? ViewportState()
        composerAgent = documents[id]?.defaultAgent ?? preferences.defaultAgent
        preferences.lastCanvasId = id
        savePreferences()
    }

    func commitCameraToDocument() {
        guard let id = activeCanvasId, var doc = documents[id], doc.viewport != camera.viewport else { return }
        doc.viewport = camera.viewport
        documents[id] = doc
        scheduleSave(id)
    }

    func renameCanvas(_ id: UUID, to title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        ensureLoaded(id)
        mutateCanvas(id) { $0.title = String(t.prefix(120)) }
    }

    func duplicateCanvas(_ id: UUID) {
        ensureLoaded(id)
        guard let src = documents[id] else { return }
        commitCameraToDocument()
        var copy = src
        copy.id = UUID()
        copy.title = src.title + " Copy"
        copy.createdAt = Date()
        copy.updatedAt = Date()
        // Sessions belong to the original canvas; the copy branches with ancestor context instead.
        for i in copy.blocks.indices {
            copy.blocks[i].acpSessionId = nil
            copy.blocks[i].ownsSessionTip = false
            if copy.blocks[i].status.isActive { copy.blocks[i].status = .cancelled }
        }
        documents[copy.id] = copy
        summaries.insert(copy.summary, at: 0)
        saveNow(copy.id)
        selectCanvas(copy.id)
    }

    func deleteCanvas(_ id: UUID) {
        if let doc = documents[id] {
            for b in doc.blocks where b.status.isActive { stopBlock(b.id, canvasId: id) }
        }
        saveWork[id]?.cancel()
        documents[id] = nil
        summaries.removeAll { $0.id == id }
        ioQueue.async { [store] in store.deleteCanvas(id) }
        saveIndexSoon()
        if activeCanvasId == id {
            activeCanvasId = nil
            if let next = summaries.first { selectCanvas(next.id) } else { createCanvas() }
        }
    }

    func ensureLoaded(_ id: UUID) {
        if documents[id] == nil, let doc = store.loadCanvas(id) { documents[id] = doc }
    }

    func revealWorkspace(_ id: UUID) {
        ensureLoaded(id)
        guard let path = documents[id]?.workspacePath else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    // MARK: Workspace folder & policy

    func chooseWorkspaceFolder() {
        guard let id = activeCanvasId else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Attach Folder"
        panel.message = "Choose a project folder the agents may read and edit for this canvas."
        if let current = activeCanvas?.workspacePath { panel.directoryURL = URL(fileURLWithPath: current) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        mutateCanvas(id) { $0.workspacePath = url.standardizedFileURL.path }
    }

    func detachWorkspace() {
        mutateCanvas(activeCanvasId) {
            $0.workspacePath = nil
            $0.permissionPolicy = .ask
        }
    }

    func setPolicy(_ policy: PermissionPolicy) {
        mutateCanvas(activeCanvasId) { $0.permissionPolicy = policy }
    }

    func setCanvasDefaultAgent(_ p: AgentProvider) {
        composerAgent = p
        agents.ensureCatalog(p)
        mutateCanvas(activeCanvasId, touch: false) { $0.defaultAgent = p }
    }

    func warmUpAgents() {
        for p in AgentProvider.allCases { agents.ensureCatalog(p) }
    }

    func handleAppDidBecomeActive() {
        guard !awaitingSignInReturn.isEmpty else { return }
        let returning = awaitingSignInReturn
        awaitingSignInReturn.removeAll()
        for p in returning { restartAgent(p) }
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
        let prefs = preferences
        ioQueue.async { [store] in try? store.savePreferences(prefs) }
    }

    // MARK: Persistence

    /// Debounced save (400 ms) — used during streaming and continuous edits.
    func scheduleSave(_ id: UUID) {
        saveWork[id]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveNow(id) }
        }
        saveWork[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func saveNow(_ id: UUID) {
        saveWork[id]?.cancel()
        saveWork[id] = nil
        if id == activeCanvasId, var doc = documents[id], doc.viewport != camera.viewport {
            doc.viewport = camera.viewport
            documents[id] = doc
        }
        guard let doc = documents[id] else { return }
        if let i = summaries.firstIndex(where: { $0.id == id }) {
            if summaries[i] != doc.summary { summaries[i] = doc.summary }
        } else {
            summaries.insert(doc.summary, at: 0)
        }
        let data = try? CanvasStore.makeEncoder().encode(doc)
        ioQueue.async { [store] in
            if let data { try? store.atomicWrite(data, to: store.canvasURL(id)) }
        }
        saveIndexSoon()
    }

    private func saveIndexSoon() {
        indexSaveWork?.cancel()
        let list = summaries
        let work = DispatchWorkItem { [store] in try? store.saveIndex(list) }
        indexSaveWork = work
        ioQueue.async(execute: work)
    }

    var sortedSummaries: [CanvasSummary] { summaries.sorted { $0.updatedAt > $1.updatedAt } }

    /// Synchronous flush for quit.
    func flushAllSync() {
        commitCameraToDocument()
        saveWork.values.forEach { $0.cancel() }
        saveWork.removeAll()
        flushTextBuffers()
        for (_, doc) in documents { try? store.saveCanvas(doc) }
        let list = documents.values.reduce(into: summaries) { acc, doc in
            if let i = acc.firstIndex(where: { $0.id == doc.id }) { acc[i] = doc.summary }
        }
        try? store.saveIndex(list)
        try? store.savePreferences(preferences)
        ioQueue.sync {}
    }

    /// Quit: mark live turns as interrupted, persist everything, stop all agents.
    func shutdown() {
        for (sid, owner) in sessionOwners {
            if let b = documents[owner.canvas]?.block(owner.block) { agents.cancel(b.agent, sessionId: sid) }
            mutateBlock(owner.canvas, owner.block) {
                $0.status = .cancelled
                if $0.errorMessage == nil { $0.errorMessage = "Interrupted when Auth quit." }
            }
        }
        flushAllSync()
        terminal.terminate(wait: true)
        agents.terminateAll(wait: true)
    }
}
