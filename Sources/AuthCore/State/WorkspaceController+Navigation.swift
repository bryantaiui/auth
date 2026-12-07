import AppKit
import SwiftUI

extension WorkspaceController {
    static let morphSpring = Animation.spring(response: 0.34, dampingFraction: 0.88)
    static let glideSpring = Animation.spring(response: 0.30, dampingFraction: 0.88)
    static let snapBackSpring = Animation.spring(response: 0.24, dampingFraction: 0.82)

    // MARK: Selection & cards

    func select(_ id: UUID?) {
        if selectedBlockId != id { selectedBlockId = id }
    }

    func moveBlock(_ id: UUID, to p: CanvasPoint) {
        mutateCanvas(activeCanvasId, touch: false) { doc in
            guard let i = doc.index(of: id) else { return }
            doc.blocks[i].position = p
            doc.blocks[i].isManuallyPositioned = true
        }
    }

    /// Live card resize from an edge drag. `width == nil` resets to the default width.
    /// Moving `position.x` (left-edge drag) marks the card as manually positioned.
    func resizeBlock(_ id: UUID, width: Double?, positionX: Double? = nil) {
        mutateCanvas(activeCanvasId, touch: false) { doc in
            guard let i = doc.index(of: id) else { return }
            if let w = width, w.isFinite {
                let clamped = Double(clamp(CGFloat(w), TreeLayoutEngine.minCardWidth, TreeLayoutEngine.maxCardWidth))
                doc.blocks[i].customWidth = abs(clamped - Double(TreeLayoutEngine.defaultCardWidth)) < 0.5 ? nil : clamped
            } else {
                doc.blocks[i].customWidth = nil
            }
            if let x = positionX, x.isFinite, abs(x - doc.blocks[i].position.x) > 0.01 {
                doc.blocks[i].position.x = x
                doc.blocks[i].isManuallyPositioned = true
            }
        }
    }

    /// Double-click on a resize edge: animate back to the default width, keeping the right edge
    /// where it is when the left edge was the one double-clicked.
    func resetBlockWidth(_ id: UUID, anchorRight: Bool = false) {
        guard let b = activeCanvas?.block(id) else { return }
        let oldW = TreeLayoutEngine.width(for: b)
        let newX = anchorRight ? b.position.x + Double(oldW - TreeLayoutEngine.defaultCardWidth) : nil
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            resizeBlock(id, width: nil, positionX: newX)
        }
    }

    func setCardColor(_ blockId: UUID, color: CardColor, includeDescendants: Bool = false) {
        guard let doc = activeCanvas, doc.block(blockId) != nil else { return }
        let ids = includeDescendants ? doc.subtreeIds(of: blockId) : [blockId]
        withAnimation(.easeOut(duration: 0.18)) {
            mutateCanvas(activeCanvasId, touch: false) { d in
                for i in d.blocks.indices where ids.contains(d.blocks[i].id) { d.blocks[i].cardColor = color }
            }
        }
    }

    func tidy() {
        guard let doc = activeCanvas, !doc.blocks.isEmpty else { return }
        let layout = TreeLayoutEngine.tidyLayout(doc.blocks, heights: camera.cardHeights)
        withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) {
            mutateCanvas(activeCanvasId) { d in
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
    }

    func resetZoom() {
        let center = CGPoint(x: camera.viewSize.width / 2, y: camera.viewSize.height / 2)
        setViewport(TreeLayoutEngine.zoom(camera.viewport, to: 1.0, anchor: center), animated: true)
    }

    func centerOn(_ id: UUID, animated: Bool) {
        guard let b = activeCanvas?.block(id) else { return }
        setViewport(TreeLayoutEngine.center(on: b, in: camera.viewSize, scale: camera.viewport.scale, heights: camera.cardHeights), animated: animated)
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
        guard let id = activeCanvasId else { return }
        scheduleSave(id)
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
        // Let the outgoing page re-render with the new direction before it is removed.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                withAnimation(Self.glideSpring) { self.pageBlockId = id }
                self.centerOn(id, animated: false)
            }
        }
    }

    /// Follow-up from inside a page: spawn the child outward and glide into it.
    func submitFollowUp(from parentId: UUID, text: String, agent: AgentProvider, model: String?, effort: String?) {
        guard let child = submitPrompt(text, parentId: parentId, agent: agent, model: model, effort: effort) else { return }
        navigatePage(to: child, forward: true)
    }

    /// Root prompt from the empty-canvas composer: create the root and open its page as it streams.
    func submitRoot(text: String, agent: AgentProvider, model: String?, effort: String?) {
        guard let id = submitPrompt(text, parentId: nil, agent: agent, model: model, effort: effort) else { return }
        if let b = activeCanvas?.block(id), activeCanvas?.blocks.count == 1 {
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
        zoom.exitCharge = clamp(charge, 0, 1)
    }

    func snapBackExitCharge() {
        withAnimation(Self.snapBackSpring) { zoom.exitCharge = 0 }
    }

    func commitExitCharge() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        exitPage()
    }

    // MARK: Lineage (for highlighting & breadcrumbs)

    func lineageIds(of id: UUID?) -> Set<UUID> {
        guard let id, let doc = activeCanvas else { return [] }
        return Set(doc.lineage(of: id).map(\.id))
    }
}
