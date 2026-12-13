import AppKit
import SwiftUI

/// Infinite 2D plane: dot grid, Bézier edges, variable-height full-answer cards, and bottom chat bar.
struct InfiniteCanvasView: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    let camera: CanvasCamera
    let doc: CanvasDocument
    let interactive: Bool
    var isBackgroundedByPage: Bool = false

    @State private var panOrigin: ViewportState?
    @State private var marqueeStartScreen: CGPoint?
    @State private var marqueeCurrentScreen: CGPoint?
    @State private var marqueeInitialSelection: Set<UUID> = []
    @State private var spacePanning = false

    var body: some View {
        GeometryReader { geo in
            let lineage = session.lineageIds(of: session.selectedBlockId)
            let childCounts = Self.computeChildCounts(for: doc.blocks)

            ZStack(alignment: .topLeading) {
                CanvasBackgroundInteractView(
                    isEnabled: interactive,
                    spaceHeld: spacePanning,
                    onClick: { screenPt, mods in
                        handleBackgroundClick(at: screenPt, modifiers: mods)
                    },
                    onDoubleClick: { screenPt in
                        if !spacePanning {
                            session.openInlineDraft(atScreenPoint: screenPt)
                        }
                    },
                    onSpacePanChanged: { delta in
                        if panOrigin == nil { panOrigin = camera.viewport }
                        guard var base = panOrigin else { return }
                        base.offsetX += delta.width
                        base.offsetY += delta.height
                        camera.viewport = base
                    },
                    onSpacePanEnded: {
                        panOrigin = nil
                        session.scheduleViewportSave()
                    },
                    onMarqueeChanged: { startPt, currentPt, additive in
                        if marqueeStartScreen == nil {
                            marqueeInitialSelection = additive ? session.selectedBlockIds : []
                        }
                        marqueeStartScreen = startPt
                        marqueeCurrentScreen = currentPt
                        updateMarqueeSelection(start: startPt, current: currentPt, additive: additive)
                    },
                    onMarqueeEnded: {
                        marqueeStartScreen = nil
                        marqueeCurrentScreen = nil
                        marqueeInitialSelection.removeAll()
                    }
                )

                CanvasWorldStage(
                    camera: camera,
                    doc: doc,
                    viewSize: geo.size,
                    lineage: lineage,
                    childCounts: childCounts,
                    spacePanning: spacePanning,
                    isBackgroundedByPage: isBackgroundedByPage,
                    marqueeStartScreen: marqueeStartScreen,
                    marqueeCurrentScreen: marqueeCurrentScreen
                )

                if doc.blocks.isEmpty {
                    EmptyCanvasComposer()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !session.isChatDockedVisible {
                    CanvasBottomComposer(doc: doc, childCounts: childCounts)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .background(Theme.canvasBackground)
            .background(
                CanvasGestureHost(isEnabled: interactive,
                                  onPan: { pan(by: $0) },
                                  onZoom: { zoom(by: $0, at: $1, phase: $2) },
                                  onSpaceChanged: { spacePanning = $0 })
            )
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                guard !files.isEmpty else { return false }
                session.attachDroppedFiles(files)
                return true
            }
            .onAppear { updateSize(geo.size) }
            .onChange(of: geo.size) { _, s in updateSize(s) }
        }
    }

    // MARK: Viewport math

    private func updateSize(_ size: CGSize) {
        let old = camera.viewSize
        camera.viewSize = size
        guard camera.hasMeasuredSize else { camera.hasMeasuredSize = true; return }
        // Keep the visual center stable when the window/sidebar resizes.
        if old.width > 1, old.height > 1, old != size {
            var v = camera.viewport
            v.offsetX += (size.width - old.width) / 2
            v.offsetY += (size.height - old.height) / 2
            camera.viewport = v
        }
    }

    /// Culling with a generous world-space margin. Selected, active (streaming) and dragged/resized cards are never culled.
    static func visibleBlocks(_ blocks: [BlockNode], size: CGSize, viewport v: ViewportState, heights: [UUID: CGFloat],
                              pinned: [UUID?]) -> [BlockNode] {
        let scale = v.scale.isFinite ? v.scale : 1
        let margin = CGFloat(max(600, 400 / max(scale, 0.25)))
        let worldMin = TreeLayoutEngine.screenToWorld(.zero, v)
        let worldMax = TreeLayoutEngine.screenToWorld(CGPoint(x: size.width, y: size.height), v)
        let world = CGRect(x: worldMin.x, y: worldMin.y, width: worldMax.x - worldMin.x, height: worldMax.y - worldMin.y)
            .insetBy(dx: -margin, dy: -margin)
        let keep = Set(pinned.compactMap { $0 })
        guard world.width.isFinite, world.height.isFinite else { return blocks }
        return blocks.filter {
            keep.contains($0.id) || $0.status.isActive || world.intersects(TreeLayoutEngine.rect($0, heights: heights))
        }
    }

    private func handleBackgroundClick(at screenPoint: CGPoint, modifiers: NSEvent.ModifierFlags) {
        if session.connectingFromBlockId != nil {
            session.cancelConnectModes()
            return
        }
        if let draft = session.inlineDraft {
            if draft.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                session.cancelInlineDraft()
            }
            return
        }
        let worldPt = TreeLayoutEngine.screenToWorld(screenPoint, camera.viewport)
        let tol = CGFloat(12 / max(camera.viewport.scale, 0.2))
        if let connId = ConnectorGeometry.hitTest(worldPoint: worldPt, connectors: doc.connectors,
                                                  blocks: doc.blocks, heights: camera.cardHeights, tolerance: tol) {
            session.selectedBlockId = nil
            session.selectedConnectorId = connId
            return
        }
        if !modifiers.contains(.command) && !modifiers.contains(.shift) {
            session.select(nil)
            session.selectedConnectorId = nil
        }
    }

    private func updateMarqueeSelection(start: CGPoint, current: CGPoint, additive: Bool) {
        let v = camera.viewport
        let w1 = TreeLayoutEngine.screenToWorld(start, v)
        let w2 = TreeLayoutEngine.screenToWorld(current, v)
        let worldRect = CGRect(x: min(w1.x, w2.x), y: min(w1.y, w2.y),
                               width: abs(w2.x - w1.x), height: abs(w2.y - w1.y))
        let hit = WindowSession.marqueeBlockIds(in: worldRect, blocks: doc.blocks, heights: camera.cardHeights)
        let next = additive ? marqueeInitialSelection.union(hit) : hit
        if next != session.selectedBlockIds {
            session.selectMultiple(next, additive: false)
        }
    }

    private static func computeChildCounts(for blocks: [BlockNode]) -> [UUID: Int] {
        var counts: [UUID: Int] = [:]
        counts.reserveCapacity(blocks.count)
        for b in blocks {
            if let pid = b.parentId { counts[pid, default: 0] += 1 }
        }
        return counts
    }

    private func pan(by delta: CGSize) {
        guard interactive else { return }
        var v = camera.viewport
        v.offsetX += delta.width
        v.offsetY += delta.height
        camera.viewport = v
        session.scheduleViewportSave()
    }

    private func zoom(by magnification: CGFloat, at anchor: CGPoint, phase: NSEvent.Phase) {
        guard interactive else { return }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            camera.endActiveZoomSoon()
            return
        }
        camera.beginActiveZoom()
        let v = camera.viewport
        let target = v.scale * (1 + Double(magnification))
        camera.viewport = TreeLayoutEngine.zoom(v, to: target, anchor: anchor)
        session.scheduleViewportSave()
        session.pingZoomPill()
    }
}

// MARK: - Isolated 120Hz Viewport Stage (leaves composers & background chrome static during zoom/pan)

private struct CanvasWorldStage: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    @ObservedObject var camera: CanvasCamera
    let doc: CanvasDocument
    let viewSize: CGSize
    let lineage: Set<UUID>
    let childCounts: [UUID: Int]
    let spacePanning: Bool
    let isBackgroundedByPage: Bool
    let marqueeStartScreen: CGPoint?
    let marqueeCurrentScreen: CGPoint?

    var body: some View {
        let v = camera.viewport
        let pinned: [UUID?] = session.selectedBlockIds.map { Optional($0) }
            + [camera.interactingBlockId, session.pageBlockId]
        let visible = InfiniteCanvasView.visibleBlocks(doc.blocks, size: viewSize, viewport: v,
                                                       heights: camera.cardHeights, pinned: pinned)
        let lowDetail = v.scale < 0.35

        ZStack(alignment: .topLeading) {
            DotGridLayer(viewport: v)
                .allowsHitTesting(false)

            EdgeLayer(blocks: doc.blocks, viewport: v, highlighted: lineage, heights: camera.cardHeights)
                .allowsHitTesting(false)

            ConnectorLayer(blocks: doc.blocks,
                           connectors: doc.connectors,
                           draft: session.draftConnector,
                           viewport: v,
                           selectedId: session.selectedConnectorId,
                           heights: camera.cardHeights)

            // Single world-transform container: cards render at 1.0× world coordinates and never
            // re-evaluate during 120Hz ProMotion pan/zoom gestures.
            ZStack(alignment: .topLeading) {
                if let frames = doc.extras?.frames, !frames.isEmpty {
                    CanvasFrameOverlays(frames: frames, blocks: doc.blocks, heights: camera.cardHeights)
                        .equatable()
                }
                ForEach(visible) { block in
                    BlockCardView(
                        controller: controller,
                        session: session,
                        block: block,
                        isSelected: session.selectedBlockIds.contains(block.id),
                        isOnActivePath: lineage.contains(block.id),
                        childCount: childCounts[block.id] ?? 0,
                        workspace: doc.workspacePath,
                        isOccluded: controller.isAppOccluded,
                        isConnectTarget: session.draftConnector?.hoveredTargetBlockId == block.id,
                        isLowDetail: lowDetail,
                        isHiddenByPage: isBackgroundedByPage,
                        interactionScale: { camera.viewport.scale },
                        currentHeights: { camera.cardHeights },
                        onHeightMeasured: { id, h in camera.updateCardHeight(id, h) },
                        onInteractChange: { camera.interactingBlockId = $0 },
                        onHoverChange: { id, inside in
                            if inside { camera.hoveredBlockId = id }
                            else if camera.hoveredBlockId == id { camera.hoveredBlockId = nil }
                        }
                    )
                    .equatable()
                    .offset(x: block.position.x, y: block.position.y)
                }

                if let draft = session.inlineDraft {
                    InlineCanvasComposer(draft: draft)
                        .offset(x: draft.worldPosition.x, y: draft.worldPosition.y)
                }
            }
            .coordinateSpace(name: "canvas-world")
            .frame(width: 0, height: 0, alignment: .topLeading)
            .scaleEffect(v.scale, anchor: .topLeading)
            .offset(x: v.offsetX, y: v.offsetY)

            if let s = marqueeStartScreen, let c = marqueeCurrentScreen {
                MarqueeSelectionOverlay(start: s, current: c)
                    .allowsHitTesting(false)
            }

            if !camera.isActivelyZooming {
                if session.selectedBlockIds.count >= 2, camera.interactingBlockId == nil, session.pageBlockId == nil {
                    let selectedBlocks = doc.blocks.filter { session.selectedBlockIds.contains($0.id) }
                    if let worldBounds = TreeLayoutEngine.boundingRect(selectedBlocks, heights: camera.cardHeights) {
                        let o = TreeLayoutEngine.worldToScreen(CGPoint(x: worldBounds.minX, y: worldBounds.minY), v)
                        let sr = CGRect(x: o.x, y: o.y, width: worldBounds.width * v.scale, height: worldBounds.height * v.scale)
                        MultiSelectFloatingToolbar(selectedIds: session.selectedBlockIds)
                            .position(x: clamp(sr.midX, 240, max(240, viewSize.width - 240)),
                                      y: clamp(sr.minY - 26, 26, max(26, viewSize.height - 80)))
                            .transition(.opacity)
                    }
                } else if session.selectedBlockIds.count == 1, let sel = session.selectedBlockId,
                          camera.interactingBlockId == nil, session.pageBlockId == nil,
                          let block = doc.block(sel) {
                    let r = TreeLayoutEngine.screenRect(block, v, heights: camera.cardHeights)
                    if r.maxY > 0, r.minY < viewSize.height + 40, r.maxX > 0, r.minX < viewSize.width {
                        CardFloatingToolbar(controller: controller, session: session, block: block, hasChildren: (childCounts[sel] ?? 0) > 0)
                            .equatable()
                            .position(x: clamp(r.midX, 180, max(180, viewSize.width - 180)), y: max(22, r.minY - 10 - 16))
                            .transition(.opacity)
                    }
                } else if let connId = session.selectedConnectorId,
                          session.pageBlockId == nil,
                          let conn = doc.connectors.first(where: { $0.id == connId }),
                          let curve = ConnectorGeometry.curve(for: conn,
                                                              byId: Dictionary(doc.blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }),
                                                              heights: camera.cardHeights) {
                    let mid = TreeLayoutEngine.worldToScreen(curve.midpoint, v)
                    ConnectorFloatingToolbar(connector: conn)
                        .position(x: clamp(mid.x, 180, max(180, viewSize.width - 180)),
                                  y: clamp(mid.y - 26, 26, max(26, viewSize.height - 80)))
                        .transition(.opacity)
                }
            }

            if session.connectingFromBlockId != nil {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.accent)
                    Text("Click another card to draw a visual arrow · Esc to cancel")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                    Button { session.cancelConnectModes() } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Capsule().fill(Theme.popoverBackground.opacity(0.94)))
                .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.5)))
                .padding(.top, 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }

            ZoomPillOverlay(zoomHUD: session.zoomHUD, scale: v.scale) {
                session.resetZoom()
            }
        }
        .allowsHitTesting(!spacePanning)
    }
}

private struct ZoomPillOverlay: View {
    @ObservedObject var zoomHUD: ZoomHUDState
    let scale: Double
    let onReset: () -> Void

    var body: some View {
        Group {
            if zoomHUD.visible {
                ZoomPill(scale: scale, onReset: onReset)
                    .padding(.leading, 16)
                    .padding(.bottom, 20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: zoomHUD.visible)
    }
}

struct ObservedComposerDraft<Content: View>: View {
    @ObservedObject var draft: ComposerDraftStore
    @ViewBuilder let content: (Binding<String>) -> Content
    var body: some View { content($draft.text) }
}

// MARK: - Persistent bottom chat bar (Canvas Mode)

struct CanvasBottomComposer: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    let doc: CanvasDocument
    let childCounts: [UUID: Int]

    var body: some View {
        let selected = session.selectedBlockId.flatMap { doc.block($0) }
        let selectedChildren = selected.map { childCounts[$0.id] ?? 0 } ?? 0
        let isStreaming = selected?.status.isActive ?? false
        let actionTitle: String = {
            if selected == nil { return "Send" }
            return selectedChildren > 0 ? "Branch" : "Send"
        }()
        let actionIcon: String = {
            if selected == nil { return "arrow.up" }
            return selectedChildren > 0 ? "arrow.triangle.branch" : "arrow.up"
        }()

        let canvasPermissions = controller.permissions(forCanvas: doc.id)

        VStack(alignment: .leading, spacing: 6) {
            if !canvasPermissions.isEmpty {
                VStack(spacing: 8) {
                    ForEach(canvasPermissions) { req in
                        PermissionBannerView(request: req, workspace: doc.workspacePath) { option in
                            controller.resolvePermission(req.id, optionId: option)
                        }
                    }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if !session.focusedSelectionContextIds.isEmpty || selected != nil {
                HStack(spacing: 6) {
                    if !session.focusedSelectionContextIds.isEmpty {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                        Text("Asking about \(session.focusedSelectionContextIds.count) selected cards")
                            .font(Theme.font(11, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Button { session.focusedSelectionContextIds.removeAll() } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .buttonStyle(.plain)
                        .help("Clear focused cards")
                    } else if let selected {
                        Image(systemName: selectedChildren > 0 ? "arrow.triangle.branch" : "arrow.turn.down.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                        Text(selectedChildren > 0 ? "Branching from:" : "Replying to:")
                            .font(Theme.font(11, weight: .medium))
                            .foregroundStyle(Theme.textTertiary)
                        Text(MarkdownParser.plainPreview(selected.promptText, limit: 48))
                            .font(Theme.font(11, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        Button { session.select(nil) } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .buttonStyle(.plain)
                        .help("Clear selection")
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Capsule().fill(Theme.popoverBackground.opacity(0.94)))
                .overlay(Capsule().strokeBorder(Theme.cardBorder))
            }

            ObservedComposerDraft(draft: session.composerDraft) { textBinding in
                PromptComposerView(
                    placeholder: selected == nil ? "Ask anything…" : (selectedChildren > 0 ? "Branch a new follow-up from selected card…" : "Ask a follow-up from selected card…"),
                    isStreaming: isStreaming,
                    actionTitle: actionTitle,
                    actionIcon: actionIcon,
                    initialAgent: selected?.agent ?? session.composerAgent,
                    compact: true,
                    autofocus: false,
                    routingParentId: selected?.id,
                    respondsToFocusShortcut: !session.isPageMode,
                    externalText: textBinding,
                    dockToggleTitle: session.isEmbedded ? nil : "Side Chat",
                    dockToggleIcon: session.isEmbedded ? nil : "sidebar.right",
                    dockToggleHelp: "Open chat in right sidebar (⌘L)",
                    onToggleDock: session.isEmbedded ? nil : { session.setChatDockMode(.rightSidebar) },
                    onSubmitBoth: { text in
                        _ = session.submitDualPrompt(text, parentId: selected?.id)
                    },
                    onSubmit: { text, choice, raw in
                        if let id = session.submitPrompt(text, parentId: selected?.id, agent: choice?.provider ?? session.composerAgent, model: choice?.model, effort: choice?.effort,
                                               useAuto: choice == nil, routingText: raw) {
                            session.centerOn(id, animated: true)
                        }
                    },
                    onStop: {
                        if let selected { session.stopBlock(selected.id) }
                    }
                )
            }
        }
        .frame(maxWidth: 680)
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .contentShape(Rectangle())
    }
}

// MARK: - GPU-Transformed Bézier edges (`CAShapeLayer` in world space — zero path rebuild on 120Hz pan/zoom)

struct EdgeLayer: NSViewRepresentable {
    let blocks: [BlockNode]
    let viewport: ViewportState
    let highlighted: Set<UUID>
    let heights: [UUID: CGFloat]

    func makeNSView(context: Context) -> EdgeNSView { EdgeNSView() }

    func updateNSView(_ nsView: EdgeNSView, context: Context) {
        nsView.update(blocks: blocks, viewport: viewport, highlighted: highlighted, heights: heights)
    }

    final class EdgeNSView: NSView {
        private struct EdgeSpec: Equatable {
            let id: UUID
            let fromPos: CanvasPoint
            let toPos: CanvasPoint
            let fromWidth: Double?
            let fromCustomHeight: Double?
            let toWidth: Double?
            let toCustomHeight: Double?
            let measuredFromH: CGFloat?
            let measuredToH: CGFloat?
            let isActive: Bool
        }

        private let worldLayer = CALayer()
        private let mutedLayer = CAShapeLayer()
        private let activeLayer = CAShapeLayer()
        private var lastSpecs: [EdgeSpec] = []
        private var lastFingerprint: Int = 0
        private var lastBlockCount: Int = -1
        private var cachedIsDark: Bool?

        override var isOpaque: Bool { false }
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            setup()
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            setup()
        }

        private func setup() {
            wantsLayer = true
            layer = CALayer()
            layer?.masksToBounds = false
            layer?.setValue(true, forKey: "authSkipScaleBoost")

            worldLayer.anchorPoint = .zero
            worldLayer.position = .zero

            mutedLayer.fillColor = nil
            mutedLayer.lineCap = .round
            activeLayer.fillColor = nil
            activeLayer.lineCap = .round

            worldLayer.addSublayer(mutedLayer)
            worldLayer.addSublayer(activeLayer)
            layer?.addSublayer(worldLayer)
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            cachedIsDark = nil
            applyColorsIfNeeded()
        }

        func update(blocks: [BlockNode], viewport: ViewportState, highlighted: Set<UUID>, heights: [UUID: CGFloat]) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }

            applyColorsIfNeeded()

            let s = max(viewport.scale.isFinite ? viewport.scale : 1.0, 0.05)
            worldLayer.transform = CATransform3DScale(
                CATransform3DMakeTranslation(viewport.offsetX, viewport.offsetY, 0),
                s, s, 1
            )

            let screenW = max(1.0, 1.6 * s)
            mutedLayer.lineWidth = screenW / s
            activeLayer.lineWidth = (screenW * 1.4) / s

            let backing = window?.backingScaleFactor ?? 2.0
            let shapeScale = backing * min(2.0, max(1.0, ceil(s * 2.0) / 2.0))
            if abs(mutedLayer.contentsScale - shapeScale) > 0.2 {
                mutedLayer.contentsScale = shapeScale
                activeLayer.contentsScale = shapeScale
            }

            var hasher = Hasher()
            hasher.combine(blocks.count)
            for b in blocks {
                hasher.combine(b.id)
                hasher.combine(b.parentId)
                hasher.combine(b.position.x.bitPattern)
                hasher.combine(b.position.y.bitPattern)
                hasher.combine(b.customWidth?.bitPattern ?? 0)
                hasher.combine(b.customHeight?.bitPattern ?? 0)
                hasher.combine(heights[b.id]?.bitPattern ?? 0)
            }
            hasher.combine(highlighted)
            let fp = hasher.finalize()
            guard fp != lastFingerprint || blocks.count != lastBlockCount else { return }
            lastFingerprint = fp
            lastBlockCount = blocks.count

            let byId = Dictionary(blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var specs: [EdgeSpec] = []
            specs.reserveCapacity(blocks.count)
            for child in blocks {
                guard let pid = child.parentId, let parent = byId[pid] else { continue }
                specs.append(EdgeSpec(
                    id: child.id,
                    fromPos: parent.position,
                    toPos: child.position,
                    fromWidth: parent.customWidth,
                    fromCustomHeight: parent.customHeight,
                    toWidth: child.customWidth,
                    toCustomHeight: child.customHeight,
                    measuredFromH: heights[parent.id],
                    measuredToH: heights[child.id],
                    isActive: highlighted.contains(child.id) && highlighted.contains(pid)
                ))
            }

            guard specs != lastSpecs else { return }
            lastSpecs = specs

            let muted = CGMutablePath()
            let active = CGMutablePath()
            for child in blocks {
                guard let pid = child.parentId, let parent = byId[pid] else { continue }
                let pr = TreeLayoutEngine.rect(parent, heights: heights)
                let cr = TreeLayoutEngine.rect(child, heights: heights)
                let start = CGPoint(x: pr.maxX, y: pr.minY + min(pr.height / 2, 88))
                let end = CGPoint(x: cr.minX, y: cr.minY + min(cr.height / 2, 88))
                let dx = max(40, abs(end.x - start.x) * 0.5)
                let target = (highlighted.contains(child.id) && highlighted.contains(pid)) ? active : muted
                target.move(to: start)
                target.addCurve(to: end,
                                control1: CGPoint(x: start.x + dx, y: start.y),
                                control2: CGPoint(x: end.x - dx, y: end.y))
            }
            mutedLayer.path = muted
            activeLayer.path = active
        }

        private func applyColorsIfNeeded() {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            guard cachedIsDark != isDark else { return }
            cachedIsDark = isDark
            mutedLayer.strokeColor = (isDark ? NSColor(white: 1, alpha: 0.16) : NSColor(white: 0, alpha: 0.18)).cgColor
            activeLayer.strokeColor = NSColor(hex: isDark ? 0xE53935 : 0xC62020, alpha: 0.72).cgColor
        }
    }
}

// MARK: - Empty canvas onboarding (Antigravity-inspired hero + bottom-docked composer)

struct EmptyCanvasComposer: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession

    private static var greetingText: String {
        let full = NSFullUserName().trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = full.split(separator: " ").first, !first.isEmpty {
            return "Welcome back, \(first). Where should we pick up?"
        }
        return "Where should we pick up?"
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 18) {
                AuthLogoMark(size: 56, style: .subtleMonochrome)
                Text(Self.greetingText)
                    .font(Theme.font(24, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
            }
            .allowsHitTesting(false)
            Spacer()

            if !session.isChatDockedVisible && session.inlineDraft == nil {
                VStack(alignment: .leading, spacing: 8) {
                    WorkspaceAttachHint()
                        .padding(.horizontal, 6)
                    ObservedComposerDraft(draft: session.composerDraft) { textBinding in
                        PromptComposerView(
                            placeholder: "Ask anything…",
                            isStreaming: false,
                            actionTitle: "Ask",
                            actionIcon: "arrow.up",
                            initialAgent: session.composerAgent,
                            compact: false,
                            respondsToFocusShortcut: !session.isPageMode,
                            externalText: textBinding,
                            dockToggleTitle: session.isEmbedded ? nil : "Side Chat",
                            dockToggleIcon: session.isEmbedded ? nil : "sidebar.right",
                            dockToggleHelp: "Open chat in right sidebar (⌘L)",
                            onToggleDock: session.isEmbedded ? nil : { session.setChatDockMode(.rightSidebar) },
                            onSubmitBoth: { text in
                                _ = session.submitDualPrompt(text, parentId: nil)
                            },
                            onSubmit: { text, choice, raw in
                                session.submitRoot(text: text, agent: choice?.provider ?? session.composerAgent, model: choice?.model, effort: choice?.effort,
                                               useAuto: choice == nil, routingText: raw)
                            },
                            onStop: {}
                        )
                    }
                }
                .frame(maxWidth: 680)
                .padding(.horizontal, 24)
                .padding(.bottom, 20)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct WorkspaceAttachHint: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    @State private var open = false
    @State private var hovering = false

    var body: some View {
        let path = session.activeCanvas?.workspacePath
        Button {
            if path != nil { open.toggle() } else { session.chooseWorkspaceFolder() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: path == nil ? "folder" : "folder.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                Text(path.map { ($0 as NSString).lastPathComponent } ?? "No Project")
                    .font(Theme.font(12, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering || open ? Theme.popoverHover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(path ?? "Attach a project folder (⌘O)")
        .authPopover(isPresented: $open, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 2) {
                if let path {
                    Text(path)
                        .font(Theme.font(11))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                }
                PopoverRow(title: "Choose Project Folder…", trailingText: "⌘O", action: {
                    open = false
                    session.chooseWorkspaceFolder()
                }) {
                    Image(systemName: "folder.badge.gearshape").frame(width: 16).foregroundStyle(Theme.textSecondary)
                }
                if let id = session.activeCanvasId, path != nil {
                    PopoverRow(title: "Reveal in Finder", action: {
                        open = false
                        controller.revealWorkspace(id)
                    }) {
                        Image(systemName: "finder").frame(width: 16).foregroundStyle(Theme.textSecondary)
                    }
                    PopoverDivider()
                    PopoverRow(title: "Detach Folder", action: {
                        open = false
                        session.detachWorkspace()
                    }) {
                        Image(systemName: "folder.badge.minus").frame(width: 16).foregroundStyle(Theme.danger)
                    }
                }
            }
            .frame(width: 240)
        }
    }
}

// MARK: - Auto-fading zoom pill

struct ZoomPill: View {
    let scale: Double
    let onReset: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text("\(Int((scale * 100).rounded()))%")
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.textPrimary)
            Text("·").foregroundStyle(Theme.textTertiary)
            Button("Reset", action: onReset)
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.accent)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Capsule().fill(Theme.popoverBackground.opacity(0.94)))
        .overlay(Capsule().strokeBorder(Theme.cardBorder))
        .fixedSize()
    }
}

// MARK: - Marquee Selection Box + AppKit Background Pointer Handler

struct MarqueeSelectionOverlay: View {
    let start: CGPoint
    let current: CGPoint

    var body: some View {
        let rect = CGRect(x: min(start.x, current.x), y: min(start.y, current.y),
                          width: abs(current.x - start.x), height: abs(current.y - start.y))
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(Theme.accent.opacity(0.11))
            .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(Theme.accent.opacity(0.8), lineWidth: 1.25))
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
    }
}

/// Captures 1-finger background clicks/double-clicks and drag marquee boxes with zero gesture conflict.
struct CanvasBackgroundInteractView: NSViewRepresentable {
    var isEnabled: Bool
    var spaceHeld: Bool
    var onClick: (CGPoint, NSEvent.ModifierFlags) -> Void
    var onDoubleClick: (CGPoint) -> Void
    var onSpacePanChanged: (CGSize) -> Void
    var onSpacePanEnded: () -> Void
    var onMarqueeChanged: (CGPoint, CGPoint, Bool) -> Void
    var onMarqueeEnded: () -> Void

    func makeNSView(context: Context) -> InteractNSView { InteractNSView() }

    func updateNSView(_ nsView: InteractNSView, context: Context) {
        nsView.isEnabled = isEnabled
        nsView.spaceHeld = spaceHeld
        nsView.onClick = onClick
        nsView.onDoubleClick = onDoubleClick
        nsView.onSpacePanChanged = onSpacePanChanged
        nsView.onSpacePanEnded = onSpacePanEnded
        nsView.onMarqueeChanged = onMarqueeChanged
        nsView.onMarqueeEnded = onMarqueeEnded
    }

    final class InteractNSView: NSView {
        var isEnabled = true
        var spaceHeld = false
        var onClick: ((CGPoint, NSEvent.ModifierFlags) -> Void)?
        var onDoubleClick: ((CGPoint) -> Void)?
        var onSpacePanChanged: ((CGSize) -> Void)?
        var onSpacePanEnded: (() -> Void)?
        var onMarqueeChanged: ((CGPoint, CGPoint, Bool) -> Void)?
        var onMarqueeEnded: (() -> Void)?

        private var downPoint: CGPoint?
        private var didDrag = false
        private var isSpacePanningDrag = false
        private var isAdditive = false

        override var isFlipped: Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard isEnabled else { return }
            let p = convert(event.locationInWindow, from: nil)
            if event.clickCount == 2 && !spaceHeld {
                downPoint = nil
                onDoubleClick?(p)
                return
            }
            if event.clickCount > 2 {
                downPoint = nil
                return
            }
            downPoint = p
            didDrag = false
            isSpacePanningDrag = spaceHeld
            isAdditive = event.modifierFlags.contains(.command) || event.modifierFlags.contains(.shift)
        }

        override func mouseDragged(with event: NSEvent) {
            guard isEnabled, let start = downPoint else { return }
            let p = convert(event.locationInWindow, from: nil)
            let dx = p.x - start.x, dy = p.y - start.y
            if !didDrag && hypot(dx, dy) < 3 { return }
            didDrag = true
            if isSpacePanningDrag {
                onSpacePanChanged?(CGSize(width: dx, height: dy))
            } else {
                onMarqueeChanged?(start, p, isAdditive)
            }
        }

        override func mouseUp(with event: NSEvent) {
            guard isEnabled, downPoint != nil else { return }
            let p = convert(event.locationInWindow, from: nil)
            if didDrag {
                if isSpacePanningDrag { onSpacePanEnded?() } else { onMarqueeEnded?() }
            } else {
                onClick?(p, event.modifierFlags)
            }
            downPoint = nil
            didDrag = false
            isSpacePanningDrag = false
        }
    }
}
