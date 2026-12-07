import AppKit
import SwiftUI

/// Infinite 2D plane: dot grid, Bézier edges, variable-height full-answer cards, and bottom chat bar.
struct InfiniteCanvasView: View {
    @EnvironmentObject var controller: WorkspaceController
    @ObservedObject var camera: CanvasCamera
    let doc: CanvasDocument
    let interactive: Bool

    @State private var panOrigin: ViewportState?
    @State private var zoomGestureEnteredPage = false

    var body: some View {
        GeometryReader { geo in
            let v = camera.viewport
            let lineage = controller.lineageIds(of: controller.selectedBlockId)
            let visible = visibleBlocks(in: geo.size, viewport: v)
            let childCounts = Dictionary(grouping: doc.blocks.compactMap(\.parentId), by: { $0 }).mapValues(\.count)

            ZStack(alignment: .topLeading) {
                DotGrid(viewport: v)
                    .contentShape(Rectangle())
                    .gesture(backgroundPan)
                    .onTapGesture { controller.select(nil) }

                EdgeLayer(blocks: doc.blocks, viewport: v, highlighted: lineage, heights: camera.cardHeights)
                    .allowsHitTesting(false)

                ForEach(visible) { block in
                    BlockCardView(camera: camera,
                                  block: block,
                                  isSelected: controller.selectedBlockId == block.id,
                                  isOnActivePath: lineage.contains(block.id),
                                  childCount: childCounts[block.id] ?? 0,
                                  scale: v.scale)
                        .scaleEffect(v.scale, anchor: .topLeading)
                        .offset(x: block.position.x * v.scale + v.offsetX,
                                y: block.position.y * v.scale + v.offsetY)
                }

                if doc.blocks.isEmpty {
                    EmptyCanvasComposer()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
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
                                  onPointer: { camera.lastPointer = $0 })
            )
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
        let margin: CGFloat = 240
        let worldMin = TreeLayoutEngine.screenToWorld(CGPoint(x: -margin, y: -margin), v)
        let worldMax = TreeLayoutEngine.screenToWorld(CGPoint(x: size.width + margin, y: size.height + margin), v)
        let world = CGRect(x: worldMin.x, y: worldMin.y, width: worldMax.x - worldMin.x, height: worldMax.y - worldMin.y)
        return doc.blocks.filter { world.intersects(TreeLayoutEngine.rect($0, heights: camera.cardHeights)) }
    }

    private func pan(by delta: CGSize) {
        guard interactive else { return }
        var v = camera.viewport
        v.offsetX += delta.width
        v.offsetY += delta.height
        camera.viewport = v
        controller.scheduleViewportSave()
    }

    private func zoom(by magnification: CGFloat, at anchor: CGPoint, phase: NSEvent.Phase) {
        guard interactive else { return }
        if phase.contains(.began) { zoomGestureEnteredPage = false }
        if phase.contains(.ended) || phase.contains(.cancelled) { zoomGestureEnteredPage = false; return }
        guard !zoomGestureEnteredPage else { return }
        let v = camera.viewport
        let target = v.scale * (1 + Double(magnification))
        // Pinch-in past 1.65× over (or with) a card dives into its Page.
        if target > 1.65, magnification > 0 {
            let world = TreeLayoutEngine.screenToWorld(anchor, v)
            let hovered = doc.blocks.last { TreeLayoutEngine.rect($0, heights: camera.cardHeights).contains(world) }?.id
            if let id = hovered ?? controller.selectedBlockId {
                zoomGestureEnteredPage = true
                camera.viewport = TreeLayoutEngine.zoom(v, to: target, anchor: anchor)
                controller.enterPage(id)
                return
            }
        }
        camera.viewport = TreeLayoutEngine.zoom(v, to: target, anchor: anchor)
        controller.scheduleViewportSave()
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
                controller.scheduleViewportSave()
            }
    }
}

// MARK: - Persistent bottom chat bar (Canvas Mode)

struct CanvasBottomComposer: View {
    @EnvironmentObject var controller: WorkspaceController
    let doc: CanvasDocument
    let childCounts: [UUID: Int]

    var body: some View {
        let selected = controller.selectedBlockId.flatMap { doc.block($0) }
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

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let selected {
                    Image(systemName: selectedChildren > 0 ? "arrow.triangle.branch" : "arrow.turn.down.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    Text(selectedChildren > 0 ? "Branching from:" : "Replying to:")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                    Text(MarkdownParser.plainPreview(selected.promptText, limit: 48))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Button { controller.select(nil) } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear selection to start a new thread on this canvas")
                } else {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                    Text("New thread on canvas (click any card to reply/branch from it)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Capsule().fill(.regularMaterial))
            .overlay(Capsule().strokeBorder(Theme.cardBorder))

            PromptComposerView(
                placeholder: selected == nil ? "Start a new thread with Antigravity or Claude…" : (selectedChildren > 0 ? "Branch a new follow-up from selected card…" : "Ask a follow-up from selected card…"),
                isStreaming: isStreaming,
                actionTitle: actionTitle,
                actionIcon: actionIcon,
                initialAgent: selected?.agent ?? controller.composerAgent,
                compact: true,
                autofocus: false,
                syncWithCanvasAgent: true,
                respondsToFocusShortcut: !controller.isPageMode,
                onSubmit: { text, agent, model, effort in
                    if let id = controller.submitPrompt(text, parentId: selected?.id, agent: agent, model: model, effort: effort) {
                        controller.centerOn(id, animated: true)
                    }
                },
                onStop: {
                    if let selected { controller.stopBlock(selected.id) }
                }
            )
        }
        .frame(maxWidth: 680)
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .contentShape(Rectangle())
    }
}

// MARK: - Dot grid

struct DotGrid: View {
    let viewport: ViewportState

    var body: some View {
        Canvas(rendersAsynchronously: false) { ctx, size in
            let s = viewport.scale
            let fade = s >= 0.45 ? 1.0 : max(0, (s - 0.25) / 0.20)
            guard fade > 0.01 else { return }
            var spacing = 24 * s
            while spacing < 14 { spacing *= 2 }
            let r = max(0.8, 1.1 * min(1.2, s))
            let ox = viewport.offsetX.truncatingRemainder(dividingBy: spacing)
            let oy = viewport.offsetY.truncatingRemainder(dividingBy: spacing)
            var path = Path()
            var y = oy - spacing
            while y < size.height + spacing {
                var x = ox - spacing
                while x < size.width + spacing {
                    path.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
                    x += spacing
                }
                y += spacing
            }
            ctx.opacity = fade
            ctx.fill(path, with: .color(Theme.dotGrid))
        }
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

// MARK: - Empty canvas onboarding

struct EmptyCanvasComposer: View {
    @EnvironmentObject var controller: WorkspaceController

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                AntigravityIcon(size: 26)
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(Theme.textTertiary)
                ClaudeIcon(size: 24)
            }
            Text("Start a new line of thought")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text("Every answer becomes a block. Follow-ups branch outward — never into one endless scroll.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
            PromptComposerView(placeholder: "Ask Antigravity or Claude anything…", isStreaming: false,
                               actionTitle: "Ask", actionIcon: "arrow.up",
                               initialAgent: controller.composerAgent,
                               syncWithCanvasAgent: true,
                               respondsToFocusShortcut: !controller.isPageMode,
                               onSubmit: { text, agent, model, effort in
                                   controller.setCanvasDefaultAgent(agent)
                                   controller.submitRoot(text: text, agent: agent, model: model, effort: effort)
                               }, onStop: {})
                .frame(width: 600)
            WorkspaceAttachHint()
        }
        .padding(32)
    }
}

struct WorkspaceAttachHint: View {
    @EnvironmentObject var controller: WorkspaceController

    var body: some View {
        if let path = controller.activeCanvas?.workspacePath {
            Label("Coding in \((path as NSString).lastPathComponent)", systemImage: "folder.fill")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
        } else {
            Button { controller.chooseWorkspaceFolder() } label: {
                Label("Attach a project folder for coding (optional)", systemImage: "folder.badge.plus")
                    .font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.textSecondary)
        }
    }
}
