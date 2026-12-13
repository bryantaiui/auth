import AppKit
import SwiftUI

// MARK: - Shared document edits (explicit canvasId ⇒ every window showing it updates live)

extension WorkspaceController {
    func moveBlock(in canvasId: UUID, _ id: UUID, to p: CanvasPoint) {
        mutateCanvas(canvasId, touch: false) { doc in
            guard let i = doc.index(of: id) else { return }
            doc.blocks[i].position = p
            doc.blocks[i].isManuallyPositioned = true
        }
    }

    func moveBlocks(in canvasId: UUID, origins: [UUID: CanvasPoint], deltaWorld: CGSize) {
        guard !origins.isEmpty, deltaWorld.width.isFinite, deltaWorld.height.isFinite else { return }
        mutateCanvas(canvasId, touch: false) { doc in
            for i in doc.blocks.indices {
                let id = doc.blocks[i].id
                if let o = origins[id] {
                    doc.blocks[i].position = CanvasPoint(x: o.x + Double(deltaWorld.width),
                                                         y: o.y + Double(deltaWorld.height))
                    doc.blocks[i].isManuallyPositioned = true
                }
            }
        }
    }

    func alignBlocks(in canvasId: UUID, ids: Set<UUID>, mode: BlockAlignMode, heights: [UUID: CGFloat]) {
        guard let doc = documents[canvasId], ids.count >= 2 else { return }
        let selected = doc.blocks.filter { ids.contains($0.id) }.sorted {
            ($0.position.x, $0.position.y, $0.createdAt) < ($1.position.x, $1.position.y, $1.createdAt)
        }
        guard selected.count >= 2 else { return }
        recordUndo(in: canvasId, label: "Align \(selected.count) Cards")
        var updates: [UUID: (pos: CanvasPoint?, width: Double?)] = [:]
        switch mode {
        case .alignLeft:
            let minX = selected.map(\.position.x).min() ?? 0
            for b in selected { updates[b.id] = (CanvasPoint(x: minX, y: b.position.y), nil) }
        case .alignTop:
            let minY = selected.map(\.position.y).min() ?? 0
            for b in selected { updates[b.id] = (CanvasPoint(x: b.position.x, y: minY), nil) }
        case .horizontalRow:
            let y = selected.map(\.position.y).min() ?? 0
            var cursorX = selected.map(\.position.x).min() ?? 0
            for b in selected {
                updates[b.id] = (CanvasPoint(x: cursorX, y: y), nil)
                cursorX += Double(TreeLayoutEngine.width(for: b)) + 36
            }
        case .verticalColumn:
            let x = selected.map(\.position.x).min() ?? 0
            var cursorY = selected.map(\.position.y).min() ?? 0
            let ordered = selected.sorted { ($0.position.y, $0.createdAt) < ($1.position.y, $1.createdAt) }
            for b in ordered {
                updates[b.id] = (CanvasPoint(x: x, y: cursorY), nil)
                cursorY += Double(TreeLayoutEngine.height(for: b, heights: heights)) + 28
            }
        case .matchWidth:
            let targetW = Double(selected.map { TreeLayoutEngine.width(for: $0) }.max() ?? TreeLayoutEngine.defaultCardWidth)
            for b in selected { updates[b.id] = (nil, targetW) }
        }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
            mutateCanvas(canvasId) { d in
                for i in d.blocks.indices {
                    guard let u = updates[d.blocks[i].id] else { continue }
                    if let pos = u.pos {
                        d.blocks[i].position = pos
                        d.blocks[i].isManuallyPositioned = true
                    }
                    if let w = u.width {
                        d.blocks[i].customWidth = abs(w - Double(TreeLayoutEngine.defaultCardWidth)) < 0.5 ? nil : w
                    }
                }
            }
        }
        saveNow(canvasId)
    }

    /// 2D card resize. Width/height are clamped; a width within 0.5pt of the default is stored as `nil`.
    /// `updateWidth` / `updateHeight` choose which dimensions change (a `nil` value resets that dimension).
    /// Moving the position (left/top drags) marks the card as manually positioned.
    func resizeBlock(in canvasId: UUID, _ id: UUID, width: Double?, height: Double?, position: CanvasPoint?,
                     updateWidth: Bool, updateHeight: Bool) {
        mutateCanvas(canvasId, touch: false) { doc in
            guard let i = doc.index(of: id) else { return }
            if updateWidth {
                if let w = width, w.isFinite {
                    let c = Double(clamp(CGFloat(w), TreeLayoutEngine.minCardWidth, TreeLayoutEngine.finiteSanityLimit))
                    doc.blocks[i].customWidth = abs(c - Double(TreeLayoutEngine.defaultCardWidth)) < 0.5 ? nil : c
                } else {
                    doc.blocks[i].customWidth = nil
                }
            }
            if updateHeight {
                if let h = height, h.isFinite {
                    doc.blocks[i].customHeight = Double(clamp(CGFloat(h), TreeLayoutEngine.minCardHeight, TreeLayoutEngine.finiteSanityLimit))
                } else {
                    doc.blocks[i].customHeight = nil
                }
            }
            if let p = position, p.x.isFinite, p.y.isFinite,
               abs(p.x - doc.blocks[i].position.x) > 0.01 || abs(p.y - doc.blocks[i].position.y) > 0.01 {
                doc.blocks[i].position = p
                doc.blocks[i].isManuallyPositioned = true
            }
        }
    }

    func setCardColor(in canvasId: UUID, _ blockId: UUID, color: CardColor, includeDescendants: Bool = false) {
        guard let doc = documents[canvasId], doc.block(blockId) != nil else { return }
        controllerRecordColorUndo(in: canvasId, blockIds: [blockId], includeDescendants: includeDescendants, color: color)
    }

    func setCardsColor(in canvasId: UUID, _ blockIds: Set<UUID>, color: CardColor, includeDescendants: Bool = false) {
        controllerRecordColorUndo(in: canvasId, blockIds: blockIds, includeDescendants: includeDescendants, color: color)
    }

    private func controllerRecordColorUndo(in canvasId: UUID, blockIds: Set<UUID>, includeDescendants: Bool, color: CardColor) {
        guard let doc = documents[canvasId] else { return }
        var ids = Set<UUID>()
        for bid in blockIds where doc.block(bid) != nil {
            ids.formUnion(includeDescendants ? doc.subtreeIds(of: bid) : [bid])
        }
        guard !ids.isEmpty else { return }
        recordUndo(in: canvasId, label: ids.count == 1 ? "Color Card" : "Color \(ids.count) Cards")
        withAnimation(.easeOut(duration: 0.18)) {
            mutateCanvas(canvasId, touch: false) { d in
                for i in d.blocks.indices where ids.contains(d.blocks[i].id) { d.blocks[i].cardColor = color }
            }
        }
    }
}

// MARK: - Per-session navigation (viewport, selection, Page mode)

extension WindowSession {
    static let morphSpring = Animation.spring(response: 0.34, dampingFraction: 0.88)
    static let glideSpring = Animation.spring(response: 0.30, dampingFraction: 0.88)
    static let snapBackSpring = Animation.spring(response: 0.24, dampingFraction: 0.82)

    // MARK: Selection & cards

    func select(_ id: UUID?) {
        selectedConnectorId = nil
        if selectedBlockId != id || selectedBlockIds.count > 1 { selectedBlockId = id }
        if let id { chatScrollRequest = ChatScrollRequest(blockId: id, nonce: chatScrollRequest.nonce &+ 1) }
    }

    /// `⌘+Click` / `⇧+Click`: toggles a card in/out of the multi-selection.
    func toggleSelect(_ id: UUID) {
        selectedConnectorId = nil
        if selectedBlockIds.contains(id) {
            selectedBlockIds.remove(id)
            if primarySelectedBlockId == id {
                primarySelectedBlockId = selectedBlockIds.first
            }
        } else {
            selectedBlockIds.insert(id)
            primarySelectedBlockId = id
            chatScrollRequest = ChatScrollRequest(blockId: id, nonce: chatScrollRequest.nonce &+ 1)
        }
    }

    func selectMultiple(_ ids: Set<UUID>, additive: Bool) {
        selectedConnectorId = nil
        if additive {
            selectedBlockIds.formUnion(ids)
        } else {
            selectedBlockIds = ids
        }
        if let p = primarySelectedBlockId, !selectedBlockIds.contains(p) {
            primarySelectedBlockId = selectedBlockIds.first
        } else if primarySelectedBlockId == nil {
            primarySelectedBlockId = selectedBlockIds.first
        }
    }

    func selectAllBlocks() {
        guard let doc = activeCanvas else { return }
        selectedConnectorId = nil
        selectedBlockIds = Set(doc.blocks.map(\.id))
        if primarySelectedBlockId == nil || !(primarySelectedBlockId.map { selectedBlockIds.contains($0) } ?? false) {
            primarySelectedBlockId = doc.blocks.first?.id
        }
    }

    /// Pure geometry helper: returns all cards whose world bounding rect intersects `worldRect`.
    nonisolated static func marqueeBlockIds(in worldRect: CGRect, blocks: [BlockNode], heights: [UUID: CGFloat]) -> Set<UUID> {
        let r = worldRect.standardized
        guard r.width > 1 || r.height > 1 else { return [] }
        var out = Set<UUID>()
        for b in blocks where TreeLayoutEngine.rect(b, heights: heights).intersects(r) {
            out.insert(b.id)
        }
        return out
    }

    func setSelectedBlocksColor(_ color: CardColor) {
        guard let cid = activeCanvasId, !selectedBlockIds.isEmpty else { return }
        controller.setCardsColor(in: cid, selectedBlockIds, color: color, includeDescendants: false)
    }

    func alignSelectedBlocks(_ mode: BlockAlignMode) {
        guard let cid = activeCanvasId, selectedBlockIds.count >= 2 else { return }
        controller.alignBlocks(in: cid, ids: selectedBlockIds, mode: mode, heights: camera.cardHeights)
    }

    func copySelectedBlocksMarkdown() {
        guard let doc = activeCanvas else { return }
        let selected = doc.blocks.filter { selectedBlockIds.contains($0.id) }.sorted { $0.createdAt < $1.createdAt }
        guard !selected.isEmpty else { return }
        let md = selected.map { CanvasExporter.markdown(for: $0) }.joined(separator: "\n\n---\n\n")
        copyToPasteboard(md, toast: "Copied \(selected.count) cards as Markdown")
    }

    func forkSelectedBlocksToNewCanvas() {
        guard let cid = activeCanvasId, let doc = documentsForFork(cid), !selectedBlockIds.isEmpty else { return }
        let picked = doc.blocks.filter { selectedBlockIds.contains($0.id) }
        guard !picked.isEmpty else { return }
        let id = controller.forkSelectionToNewCanvas(from: cid, blockIds: selectedBlockIds)
        if let id {
            selectCanvas(id)
            DispatchQueue.main.async { [weak self] in self?.fitAll(animated: false) }
            controller.showToast("Forked \(picked.count) cards to a new canvas", icon: "arrow.triangle.branch")
        }
    }

    private func documentsForFork(_ cid: UUID) -> CanvasDocument? {
        controller.documents[cid]
    }

    func mergeSelectedBlocks(instruction: String, keepOriginals: Bool, agent: AgentProvider, model: String?, effort: String?) {
        guard let cid = activeCanvasId, selectedBlockIds.count >= 2 else { return }
        if let newId = controller.mergeBlocks(in: cid, blockIds: selectedBlockIds, instruction: instruction,
                                              keepOriginals: keepOriginals, agent: agent, model: model, effort: effort,
                                              heights: camera.cardHeights) {
            selectedBlockId = newId
            centerOn(newId, animated: true)
        }
    }

    func quickCombineSelectedBlocks(keepOriginals: Bool) {
        guard let cid = activeCanvasId, selectedBlockIds.count >= 2 else { return }
        if let newId = controller.quickCombineBlocks(in: cid, blockIds: selectedBlockIds,
                                                     keepOriginals: keepOriginals, heights: camera.cardHeights) {
            selectedBlockId = newId
            centerOn(newId, animated: true)
            controller.showToast("Combined \(selectedBlockIds.count > 1 ? "selected cards" : "cards")", icon: "arrow.triangle.merge")
        }
    }

    func moveBlock(_ id: UUID, to p: CanvasPoint) {
        guard let cid = activeCanvasId else { return }
        controller.moveBlock(in: cid, id, to: p)
    }

    func resizeBlock(_ id: UUID, width: Double?, height: Double?, position: CanvasPoint?, updateWidth: Bool, updateHeight: Bool) {
        guard let cid = activeCanvasId else { return }
        controller.resizeBlock(in: cid, id, width: width, height: height, position: position,
                               updateWidth: updateWidth, updateHeight: updateHeight)
        // A width change reflows text: re-measure the auto height cleanly.
        if updateWidth || (updateHeight && height == nil) { camera.cardHeights[id] = nil }
    }

    /// Edge-only width resize (kept for the V1 API).
    func resizeBlock(_ id: UUID, width: Double?, positionX: Double? = nil) {
        guard let b = activeCanvas?.block(id) else { return }
        let pos = positionX.map { CanvasPoint(x: $0, y: b.position.y) }
        resizeBlock(id, width: width, height: nil, position: pos, updateWidth: true, updateHeight: false)
    }

    /// Double-click reset. Keeps the right edge (and/or bottom edge) anchored when the left/top
    /// handle was the one double-clicked.
    func resetBlockSize(_ id: UUID, resetWidth: Bool = true, resetHeight: Bool = true,
                        anchorRight: Bool = false, anchorBottom: Bool = false) {
        guard let b = activeCanvas?.block(id) else { return }
        var pos = b.position
        if resetWidth && anchorRight {
            pos.x += Double(TreeLayoutEngine.width(for: b) - TreeLayoutEngine.defaultCardWidth)
        }
        if resetHeight && anchorBottom, let h = TreeLayoutEngine.customHeight(for: b) {
            let auto = max(TreeLayoutEngine.cardHeight, camera.cardHeights[id] ?? TreeLayoutEngine.cardHeight)
            pos.y += Double(h - auto)
        }
        controller.recordUndo(in: activeCanvasId, label: "Reset Card Size")
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            resizeBlock(id, width: nil, height: nil, position: pos, updateWidth: resetWidth, updateHeight: resetHeight)
        }
    }

    func resetBlockWidth(_ id: UUID, anchorRight: Bool = false) {
        resetBlockSize(id, resetWidth: true, resetHeight: false, anchorRight: anchorRight)
    }

    func setCardColor(_ blockId: UUID, color: CardColor, includeDescendants: Bool = false) {
        guard let cid = activeCanvasId else { return }
        controller.setCardColor(in: cid, blockId, color: color, includeDescendants: includeDescendants)
    }

    func tidy() {
        guard let doc = activeCanvas, !doc.blocks.isEmpty else { return }
        controller.recordUndo(in: activeCanvasId, label: "Tidy Tree")
        let layout = TreeLayoutEngine.tidyLayout(doc.blocks, heights: camera.cardHeights)
        withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) {
            controller.mutateCanvas(activeCanvasId) { d in
                for i in d.blocks.indices {
                    if let p = layout[d.blocks[i].id] { d.blocks[i].position = p }
                    d.blocks[i].isManuallyPositioned = false
                }
            }
            fitAll(animated: false)
        }
    }

    func fitAll(animated: Bool = true) {
        guard let doc = activeCanvas, let bounds = TreeLayoutEngine.boundingRect(doc.blocks, heights: camera.cardHeights) else {
            setViewport(ViewportState(offsetX: camera.viewSize.width / 2 - TreeLayoutEngine.cardWidth / 2,
                                      offsetY: camera.viewSize.height / 2 - TreeLayoutEngine.cardHeight / 2, scale: 1),
                        animated: animated)
            return
        }
        setViewport(TreeLayoutEngine.fit(bounds, in: camera.viewSize), animated: animated)
        pingZoomPill()
    }

    func resetZoom() {
        let center = CGPoint(x: camera.viewSize.width / 2, y: camera.viewSize.height / 2)
        setViewport(TreeLayoutEngine.zoom(camera.viewport, to: 1.0, anchor: center), animated: true)
        pingZoomPill()
    }

    func stepZoom(_ factor: Double) {
        let anchor = CGPoint(x: camera.viewSize.width / 2, y: camera.viewSize.height / 2)
        setViewport(TreeLayoutEngine.zoom(camera.viewport, to: camera.viewport.scale * factor, anchor: anchor), animated: true)
        pingZoomPill()
    }

    func centerOn(_ id: UUID, animated: Bool) {
        guard let b = activeCanvas?.block(id) else { return }
        setViewport(TreeLayoutEngine.center(on: b, in: camera.viewSize, scale: camera.viewport.scale, heights: camera.cardHeights), animated: animated)
    }

    /// "Locate on Canvas": leave Page mode if needed, select, pan and flash the card.
    func locate(_ id: UUID) {
        guard activeCanvas?.block(id) != nil else { return }
        if isPageMode {
            if pageBlockId != id { navigatePage(to: id, forward: true) }
            return
        }
        select(id)
        centerOn(id, animated: true)
        flash(id)
    }

    func setViewport(_ v: ViewportState, animated: Bool) {
        if animated {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) { camera.viewport = v }
        } else {
            camera.viewport = v
        }
        scheduleViewportSave()
    }

    func scheduleViewportSave() {
        // Persist viewport on a debounced background save without mutating `@Published documents`.
        guard let id = activeCanvasId else { return }
        controller.scheduleViewportPersist(id)
    }

    // MARK: Page mode

    /// Canvas → Page: morph the card rect into the full viewport.
    func enterPage(_ id: UUID) {
        guard let b = activeCanvas?.block(id) else { return }
        if pageBlockId != nil { navigatePage(to: id, forward: true); return }
        select(id)
        zoom.cardRect = TreeLayoutEngine.screenRect(b, camera.viewport, heights: camera.cardHeights)
        zoom.exitCharge = 0
        zoom.morphProgress = 0
        zoom.glideForward = true
        pageBlockId = id
        zoom.isMorphing = true
        withAnimation(Self.morphSpring) {
            zoom.morphProgress = 1
        } completion: { [weak self] in
            self?.zoom.isMorphing = false
        }
    }

    /// Page → Canvas: center the canvas on the block and morph the page back into its card.
    func exitPage() {
        guard let id = pageBlockId, let b = activeCanvas?.block(id) else {
            pageBlockId = nil
            return
        }
        let scale = clamp(camera.viewport.scale, 0.6, ViewportState.maxScale)
        camera.viewport = TreeLayoutEngine.center(on: b, in: camera.viewSize, scale: scale, heights: camera.cardHeights)
        scheduleViewportSave()
        select(id)
        zoom.cardRect = TreeLayoutEngine.screenRect(b, camera.viewport, heights: camera.cardHeights)
        zoom.isMorphing = true
        withAnimation(Self.morphSpring) {
            zoom.morphProgress = 0
            zoom.exitCharge = 0
        } completion: { [weak self] in
            guard let self else { return }
            // Only finish if no new page was entered during the animation.
            if self.zoom.morphProgress == 0 { self.pageBlockId = nil }
            self.zoom.isMorphing = false
        }
    }

    /// Glide between pages (follow-up → child, breadcrumb → ancestor).
    func navigatePage(to id: UUID, forward: Bool) {
        guard id != pageBlockId, activeCanvas?.block(id) != nil else { return }
        zoom.glideForward = forward
        select(id)
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                withAnimation(Self.glideSpring) { self.pageBlockId = id }
                self.centerOn(id, animated: false)
            }
        }
    }

    /// Follow-up from inside a page: spawn the child outward and glide into it.
    func submitFollowUp(from parentId: UUID, text: String, agent: AgentProvider, model: String?, effort: String?,
                      useAuto: Bool = false, routingText: String? = nil) {
        guard let child = submitPrompt(text, parentId: parentId, agent: agent, model: model, effort: effort,
                                        useAuto: useAuto, routingText: routingText) else { return }
        navigatePage(to: child, forward: true)
    }

    /// Parallel "Ask Both" fan-out: spawns Antigravity + Claude sibling cards concurrently.
    @discardableResult
    func submitDualPrompt(_ text: String, parentId: UUID?, customPosition: CanvasPoint? = nil) -> (antigravity: UUID, claude: UUID)? {
        guard let cid = activeCanvasId else { return nil }
        let focus = focusedSelectionContextIds
        guard let ids = controller.submitDualPrompt(text, in: cid, parentId: parentId,
                                                    heights: camera.cardHeights, customPosition: customPosition,
                                                    focusedBlockIds: focus) else { return nil }
        focusedSelectionContextIds.removeAll()
        selectMultiple(Set([ids.antigravity, ids.claude]), additive: false)
        primarySelectedBlockId = ids.antigravity
        if !isPageMode { centerOn(ids.antigravity, animated: true) }
        return ids
    }

    func stepBlockRevision(_ blockId: UUID, delta: Int) {
        guard let cid = activeCanvasId, let block = controller.documents[cid]?.block(blockId) else { return }
        let target = block.currentRevisionIndex + delta
        controller.selectBlockRevision(in: cid, blockId: blockId, index: target)
    }

    func restartAndRetryBlock(_ blockId: UUID) {
        guard let cid = activeCanvasId else { return }
        controller.restartAndRetryBlock(blockId, canvasId: cid)
    }

    /// 1-click cross-agent handoff: pre-selects the opposite agent on the active composer while
    /// preserving the parent card selection so `<active_branch_lineage>` + `<tool_summary>` travel automatically.
    func prepareAgentHandoff(from blockId: UUID, to provider: AgentProvider? = nil) {
        guard let block = activeCanvas?.block(blockId), !block.status.isActive else { return }
        let target = provider ?? block.agent.opposite
        guard target != block.agent else { return }
        if !isPageMode {
            focusedSelectionContextIds.removeAll()
            select(blockId)
        }
        setCanvasDefaultAgent(target)
        agentHandoffRequest = AgentHandoffRequest(agent: target, nonce: (agentHandoffRequest?.nonce ?? 0) &+ 1)
        focusComposer()
        controller.showToast("Continuing with \(target.displayName) · diffs & tools included", icon: "arrow.triangle.2.circlepath")
    }

    /// Instant 1-click cross-agent review/implementation child card (`⌥`-click).
    func quickAgentHandoff(from blockId: UUID, to provider: AgentProvider? = nil) {
        guard let block = activeCanvas?.block(blockId), !block.status.isActive else { return }
        let target = provider ?? block.agent.opposite
        guard target != block.agent else { return }
        let prompt = target == .claude
            ? "Review the work, file diffs, and tool outputs from \(block.agent.displayName) above. Identify any bugs, edge cases, or improvements."
            : "Continue from \(block.agent.displayName)'s analysis above and implement the concrete changes in the workspace."
        let model = controller.defaultModel(for: target)
        let effort = controller.defaultEffort(for: target)
        if isPageMode {
            submitFollowUp(from: blockId, text: prompt, agent: target, model: model, effort: effort)
        } else if let id = submitPrompt(prompt, parentId: blockId, agent: target, model: model, effort: effort) {
            centerOn(id, animated: true)
        }
    }

    /// Root prompt from the empty-canvas composer: create the root and open its page as it streams.
    func submitRoot(text: String, agent: AgentProvider, model: String?, effort: String?,
                      useAuto: Bool = false, routingText: String? = nil) {
        guard let id = submitPrompt(text, parentId: nil, agent: agent, model: model, effort: effort,
                                        useAuto: useAuto, routingText: routingText) else { return }
        if let b = activeCanvas?.block(id), activeCanvas?.blocks.count == 1, !isEmbedded {
            camera.viewport = TreeLayoutEngine.center(on: b, in: camera.viewSize, scale: 1.0, heights: camera.cardHeights)
            scheduleViewportSave()
            enterPage(id)
        } else {
            centerOn(id, animated: true)
        }
    }

    /// Return key / Enter Page action for the current selection.
    func enterSelectedPage() {
        if let id = selectedBlockId { enterPage(id) }
    }

    // MARK: Exit charge (driven by PageGestureHost)

    func updateExitCharge(_ charge: CGFloat) {
        zoom.exitCharge = clamp(charge.isFinite ? charge : 0, 0, 1)
    }

    func snapBackExitCharge() {
        withAnimation(Self.snapBackSpring) { zoom.exitCharge = 0 }
    }

    func commitExitCharge() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        exitPage()
    }

    // MARK: Lineage & permissions

    func lineageIds(of id: UUID?) -> Set<UUID> {
        guard let id, let doc = activeCanvas else { return [] }
        return Set(doc.lineage(of: id).map(\.id))
    }

    /// Blocks (in this canvas) waiting on a permission the user isn't currently looking at.
    var offscreenPermissionBlocks: [UUID] {
        let ids = controller.pendingPermissions.compactMap { $0.canvasId == activeCanvasId ? $0.blockId : nil }
        var seen = Set<UUID>()
        return ids.filter { $0 != pageBlockId && seen.insert($0).inserted }
    }

    /// Permission requests waiting in other canvases.
    var otherCanvasPermissionCount: Int {
        controller.pendingPermissions.filter { $0.canvasId != activeCanvasId }.count
    }
}
