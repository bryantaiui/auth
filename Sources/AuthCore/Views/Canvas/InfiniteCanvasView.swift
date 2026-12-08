import AppKit
import SwiftUI

/// Infinite 2D plane: dot grid, Bézier edges, variable-height full-answer cards, and bottom chat bar.
struct InfiniteCanvasView: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    @ObservedObject var camera: CanvasCamera
    let doc: CanvasDocument
    let interactive: Bool

    @State private var panOrigin: ViewportState?
    @State private var marqueeStartScreen: CGPoint?
    @State private var marqueeCurrentScreen: CGPoint?
    @State private var marqueeInitialSelection: Set<UUID> = []
    @State private var zoomGestureEnteredPage = false
    @State private var spacePanning = false

    var body: some View {
        GeometryReader { geo in
            let v = camera.viewport
            let lineage = session.lineageIds(of: session.selectedBlockId)
            let visible = visibleBlocks(in: geo.size, viewport: v)
            let childCounts = Self.computeChildCounts(for: doc.blocks)

            ZStack(alignment: .topLeading) {
                DotGridLayer(viewport: v)
                    .allowsHitTesting(false)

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
                    ForEach(visible) { block in
                        BlockCardView(
                            block: block,
                            isSelected: session.selectedBlockIds.contains(block.id),
                            isOnActivePath: lineage.contains(block.id),
                            childCount: childCounts[block.id] ?? 0,
                            workspace: doc.workspacePath,
                            isOccluded: controller.isAppOccluded,
                            isConnectTarget: session.draftConnector?.hoveredTargetBlockId == block.id,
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

                if session.selectedBlockIds.count >= 2, camera.interactingBlockId == nil, session.pageBlockId == nil {
                    let selectedBlocks = doc.blocks.filter { session.selectedBlockIds.contains($0.id) }
                    if let worldBounds = TreeLayoutEngine.boundingRect(selectedBlocks, heights: camera.cardHeights) {
                        let o = TreeLayoutEngine.worldToScreen(CGPoint(x: worldBounds.minX, y: worldBounds.minY), v)
                        let sr = CGRect(x: o.x, y: o.y, width: worldBounds.width * v.scale, height: worldBounds.height * v.scale)
                        MultiSelectFloatingToolbar(selectedIds: session.selectedBlockIds)
                            .position(x: clamp(sr.midX, 240, max(240, geo.size.width - 240)),
                                      y: clamp(sr.minY - 26, 26, max(26, geo.size.height - 80)))
                            .transition(.opacity)
                    }
                } else if session.selectedBlockIds.count == 1, let sel = session.selectedBlockId,
                          camera.interactingBlockId == nil, session.pageBlockId == nil,
                          let block = doc.block(sel) {
                    let r = TreeLayoutEngine.screenRect(block, v, heights: camera.cardHeights)
                    if r.maxY > 0, r.minY < geo.size.height + 40, r.maxX > 0, r.minX < geo.size.width {
                        CardFloatingToolbar(block: block, hasChildren: (childCounts[sel] ?? 0) > 0)
                            .position(x: clamp(r.midX, 180, max(180, geo.size.width - 180)), y: max(22, r.minY - 10 - 16))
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
                        .position(x: clamp(mid.x, 180, max(180, geo.size.width - 180)),
                                  y: clamp(mid.y - 26, 26, max(26, geo.size.height - 80)))
                        .transition(.opacity)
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
                    .background(Capsule().fill(.regularMaterial))
                    .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.5)))
                    .padding(.top, 14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }

                if session.zoomPillVisible {
                    ZoomPill(scale: v.scale) { session.resetZoom() }
                        .padding(.leading, 16)
                        .padding(.bottom, 20)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .transition(.opacity)
                }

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
            .animation(.easeOut(duration: 0.18), value: session.zoomPillVisible)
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

    private func visibleBlocks(in size: CGSize, viewport v: ViewportState) -> [BlockNode] {
        var pinned: [UUID?] = session.selectedBlockIds.map { Optional($0) }
        pinned.append(camera.interactingBlockId)
        pinned.append(session.pageBlockId)
        return InfiniteCanvasView.visibleBlocks(doc.blocks, size: size, viewport: v, heights: camera.cardHeights, pinned: pinned)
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
        if phase.contains(.began) {
            zoomGestureEnteredPage = false
            camera.beginActiveZoom()
        } else if phase.contains(.ended) || phase.contains(.cancelled) {
            zoomGestureEnteredPage = false
            camera.endActiveZoomSoon()
            return
        } else {
            camera.beginActiveZoom()
        }
        guard !zoomGestureEnteredPage else { return }
        let v = camera.viewport
        let target = v.scale * (1 + Double(magnification))
        // Pinch-in past 2.40× over (or with) a card dives into its Page.
        if target > 2.40, magnification > 0 {
            let world = TreeLayoutEngine.screenToWorld(anchor, v)
            let hovered = doc.blocks.last { TreeLayoutEngine.rect($0, heights: camera.cardHeights).contains(world) }?.id
            if let id = hovered ?? session.selectedBlockId {
                zoomGestureEnteredPage = true
                camera.endActiveZoomSoon()
                camera.viewport = TreeLayoutEngine.zoom(v, to: target, anchor: anchor)
                session.enterPage(id)
                return
            }
        }
        camera.viewport = TreeLayoutEngine.zoom(v, to: target, anchor: anchor)
        session.scheduleViewportSave()
        session.pingZoomPill()
    }

    /// Mouse users can drag the empty background to pan.
    private var backgroundPan: some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                if panOrigin == nil { panOrigin = camera.viewport }
                guard var v = panOrigin else { return }
                v.offsetX += value.translation.width
                v.offsetY += value.translation.height
                camera.viewport = v
            }
            .onEnded { _ in
                panOrigin = nil
                session.scheduleViewportSave()
            }
    }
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
                .background(Capsule().fill(.regularMaterial))
                .overlay(Capsule().strokeBorder(Theme.cardBorder))
            }

            PromptComposerView(
                placeholder: selected == nil ? "Ask anything…" : (selectedChildren > 0 ? "Branch a new follow-up from selected card…" : "Ask a follow-up from selected card…"),
                isStreaming: isStreaming,
                actionTitle: actionTitle,
                actionIcon: actionIcon,
                initialAgent: selected?.agent ?? session.composerAgent,
                compact: true,
                autofocus: false,
                syncWithCanvasAgent: true,
                respondsToFocusShortcut: !session.isPageMode,
                externalText: $session.composerDraftText,
                dockToggleTitle: session.isEmbedded ? nil : "Side Chat",
                dockToggleIcon: session.isEmbedded ? nil : "sidebar.right",
                dockToggleHelp: "Open chat in right sidebar (⌘L)",
                onToggleDock: session.isEmbedded ? nil : { session.setChatDockMode(.rightSidebar) },
                onSubmitBoth: { text in
                    _ = session.submitDualPrompt(text, parentId: selected?.id)
                },
                onSubmit: { text, agent, model, effort in
                    if let id = session.submitPrompt(text, parentId: selected?.id, agent: agent, model: model, effort: effort) {
                        session.centerOn(id, animated: true)
                    }
                },
                onStop: {
                    if let selected { session.stopBlock(selected.id) }
                }
            )
        }
        .frame(maxWidth: 680)
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .contentShape(Rectangle())
    }
}

// MARK: - Bézier edges

struct EdgeLayer: View {
    let blocks: [BlockNode]
    let viewport: ViewportState
    let highlighted: Set<UUID>
    let heights: [UUID: CGFloat]

    var body: some View {
        Canvas { ctx, _ in
            let byId = Dictionary(blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var muted = Path()
            var active = Path()
            for child in blocks {
                guard let pid = child.parentId, let parent = byId[pid] else { continue }
                let pr = TreeLayoutEngine.screenRect(parent, viewport, heights: heights)
                let cr = TreeLayoutEngine.screenRect(child, viewport, heights: heights)
                let start = CGPoint(x: pr.maxX, y: pr.minY + min(pr.height / 2, 88 * viewport.scale))
                let end = CGPoint(x: cr.minX, y: cr.minY + min(cr.height / 2, 88 * viewport.scale))
                let dx = max(40 * viewport.scale, abs(end.x - start.x) * 0.5)
                var p = Path()
                p.move(to: start)
                p.addCurve(to: end, control1: CGPoint(x: start.x + dx, y: start.y), control2: CGPoint(x: end.x - dx, y: end.y))
                if highlighted.contains(child.id) && highlighted.contains(pid) { active.addPath(p) } else { muted.addPath(p) }
            }
            let w = max(1, 1.6 * viewport.scale)
            ctx.stroke(muted, with: .color(Theme.edge), style: StrokeStyle(lineWidth: w, lineCap: .round))
            ctx.stroke(active, with: .color(Theme.edgeActive), style: StrokeStyle(lineWidth: w * 1.4, lineCap: .round))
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
                    PromptComposerView(
                        placeholder: "Ask anything…",
                        isStreaming: false,
                        actionTitle: "Ask",
                        actionIcon: "arrow.up",
                        initialAgent: session.composerAgent,
                        compact: false,
                        syncWithCanvasAgent: true,
                        respondsToFocusShortcut: !session.isPageMode,
                        externalText: $session.composerDraftText,
                        dockToggleTitle: session.isEmbedded ? nil : "Side Chat",
                        dockToggleIcon: session.isEmbedded ? nil : "sidebar.right",
                        dockToggleHelp: "Open chat in right sidebar (⌘L)",
                        onToggleDock: session.isEmbedded ? nil : { session.setChatDockMode(.rightSidebar) },
                        onSubmitBoth: { text in
                            _ = session.submitDualPrompt(text, parentId: nil)
                        },
                        onSubmit: { text, agent, model, effort in
                            session.setCanvasDefaultAgent(agent)
                            session.submitRoot(text: text, agent: agent, model: model, effort: effort)
                        },
                        onStop: {}
                    )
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
        .background(Capsule().fill(.regularMaterial))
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
