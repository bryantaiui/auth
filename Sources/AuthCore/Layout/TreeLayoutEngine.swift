import CoreGraphics
import Foundation

/// Pure, deterministic 2D outward-branching layout. Block `position` is the card's top-left corner
/// in world coordinates. Screen = world × scale + offset.
enum TreeLayoutEngine {
    static let cardWidth: CGFloat = 360
    static let defaultCardWidth: CGFloat = cardWidth
    static let minCardWidth: CGFloat = 160
    static let cardHeight: CGFloat = 180
    static let minCardHeight: CGFloat = 96
    /// Only a finite safety ceiling against CGFloat.infinity / CoreGraphics overflow — effectively unlimited.
    static let finiteSanityLimit: CGFloat = 100_000
    static let horizontalGap: CGFloat = 120
    static let verticalGap: CGFloat = 48
    static let strideX: CGFloat = cardWidth + horizontalGap   // 480
    static let strideY: CGFloat = cardHeight + verticalGap    // 228
    static let collisionPadding: CGFloat = 24
    static let rootSeparation: CGFloat = verticalGap * 2.5

    static var cardSize: CGSize { CGSize(width: cardWidth, height: cardHeight) }

    /// Layout height: the user's fixed height (unbounded positive ≥ minCardHeight) when set,
    /// else the measured full-content height (never below the default card height).
    static func height(for block: BlockNode, heights: [UUID: CGFloat] = [:]) -> CGFloat {
        if let custom = customHeight(for: block) { return custom }
        guard let h = heights[block.id], h.isFinite else { return cardHeight }
        return max(cardHeight, h)
    }

    /// The clamped fixed height (only lower-bounded + finite sanity cap), or nil when auto-fit.
    static func customHeight(for block: BlockNode) -> CGFloat? {
        guard let h = block.customHeight, h.isFinite else { return nil }
        return clamp(CGFloat(h), minCardHeight, finiteSanityLimit)
    }

    /// Rendered card width: user's custom width (unlimited positive ≥ minCardWidth), else default 360.
    static func width(for block: BlockNode) -> CGFloat {
        guard let w = block.customWidth, w.isFinite else { return defaultCardWidth }
        return clamp(CGFloat(w), minCardWidth, finiteSanityLimit)
    }

    static func rect(at p: CanvasPoint, height: CGFloat = cardHeight, width: CGFloat = cardWidth) -> CGRect {
        CGRect(x: p.x, y: p.y, width: width, height: max(minCardHeight, height.isFinite ? height : cardHeight))
    }

    static func rect(_ b: BlockNode, heights: [UUID: CGFloat] = [:]) -> CGRect {
        rect(at: b.position, height: height(for: b, heights: heights), width: width(for: b))
    }

    /// Edge-drag resize. Right edge: x fixed. Left edge: the right edge stays anchored.
    /// Returns the new (clamped) width and x.
    static func resized(originX: Double, originWidth: CGFloat, deltaX: CGFloat, scale: Double, leftEdge: Bool) -> (width: CGFloat, x: Double) {
        let s = max(scale.isFinite ? scale : 1, 0.01)
        let d = deltaX.isFinite ? deltaX / CGFloat(s) : 0
        let w = clamp(leftEdge ? originWidth - d : originWidth + d, minCardWidth, finiteSanityLimit)
        let x = leftEdge ? originX + Double(originWidth - w) : originX
        return (w, x)
    }

    /// Which borders a 2D resize drag moves. Corners combine a horizontal and a vertical edge.
    struct ResizeEdge: OptionSet, Hashable, Sendable {
        let rawValue: Int
        static let left = ResizeEdge(rawValue: 1 << 0)
        static let right = ResizeEdge(rawValue: 1 << 1)
        static let top = ResizeEdge(rawValue: 1 << 2)
        static let bottom = ResizeEdge(rawValue: 1 << 3)
        static let topLeft: ResizeEdge = [.top, .left]
        static let topRight: ResizeEdge = [.top, .right]
        static let bottomLeft: ResizeEdge = [.bottom, .left]
        static let bottomRight: ResizeEdge = [.bottom, .right]

        static let all: [ResizeEdge] = [.left, .right, .top, .bottom, .topLeft, .topRight, .bottomLeft, .bottomRight]
        var isCorner: Bool { (contains(.left) || contains(.right)) && (contains(.top) || contains(.bottom)) }
        var isHorizontal: Bool { contains(.left) || contains(.right) }
        var isVertical: Bool { contains(.top) || contains(.bottom) }
    }

    /// Free 2D resize from any edge or corner. `delta` is the screen-space drag translation.
    /// Left/top drags keep the opposite (right/bottom) edge anchored. Sizes clamp to the card limits.
    static func resized2D(origin: CanvasPoint, originSize: CGSize, delta: CGSize, scale: Double,
                          edges: ResizeEdge) -> (size: CGSize, origin: CanvasPoint) {
        let s = CGFloat(max(scale.isFinite ? scale : 1, 0.01))
        let dx = delta.width.isFinite ? delta.width / s : 0
        let dy = delta.height.isFinite ? delta.height / s : 0
        let ow = originSize.width.isFinite ? originSize.width : defaultCardWidth
        let oh = originSize.height.isFinite ? originSize.height : cardHeight
        var w = ow, h = oh
        if edges.contains(.right) { w = ow + dx } else if edges.contains(.left) { w = ow - dx }
        if edges.contains(.bottom) { h = oh + dy } else if edges.contains(.top) { h = oh - dy }
        w = clamp(w, minCardWidth, finiteSanityLimit)
        h = clamp(h, minCardHeight, finiteSanityLimit)
        var o = origin
        if edges.contains(.left) && !edges.contains(.right) { o.x = origin.x + Double(ow - w) }
        if edges.contains(.top) && !edges.contains(.bottom) { o.y = origin.y + Double(oh - h) }
        return (CGSize(width: w, height: h), o)
    }

    // MARK: Incremental placement

    /// Position for a new child of `parent`, never moving existing (incl. manually placed) blocks.
    static func positionForNewChild(of parent: BlockNode, in blocks: [BlockNode], heights: [UUID: CGFloat] = [:],
                                    childWidth: CGFloat = defaultCardWidth) -> CanvasPoint {
        let x = parent.position.x + Double(width(for: parent) + horizontalGap)
        let siblings = blocks.filter { $0.parentId == parent.id }
        let usedYs = siblings.map(\.position.y)
        let parentH = height(for: parent, heights: heights)
        let stepSize = max(strideY, parentH + verticalGap)

        func isUsed(_ y: Double) -> Bool { usedYs.contains { abs($0 - y) < 1 } }
        func isClear(_ y: Double) -> Bool {
            let r = rect(at: CanvasPoint(x: x, y: y), width: childWidth).insetBy(dx: -collisionPadding, dy: -collisionPadding)
            return !blocks.contains { r.intersects(rect($0, heights: heights)) }
        }

        // Outward slot sequence: 0, +1, −1, +2, −2, … × stepSize around the parent's row.
        let base = parent.position.y
        for k in 0..<400 {
            let step = k == 0 ? 0 : (k % 2 == 1 ? (k + 1) / 2 : -(k / 2))
            let y = base + Double(step) * Double(stepSize)
            if k == 0 && !siblings.isEmpty { continue }
            if !isUsed(y) && isClear(y) { return CanvasPoint(x: x, y: y) }
        }
        // Fallback: directly below everything in this column.
        let column = blocks.filter { rect($0, heights: heights).intersects(CGRect(x: x, y: -1e9, width: Double(childWidth), height: 2e9)) }
        let bottom = column.map { Double(rect($0, heights: heights).maxY) }.max() ?? base
        return CanvasPoint(x: x, y: bottom + Double(verticalGap + collisionPadding))
    }

    /// Position for an additional independent root, below everything on the canvas.
    static func positionForNewRoot(in blocks: [BlockNode], heights: [UUID: CGFloat] = [:]) -> CanvasPoint {
        guard !blocks.isEmpty else { return .zero }
        let roots = blocks.filter { $0.parentId == nil }
        let minX = roots.map(\.position.x).min() ?? 0
        let bottom = blocks.map { Double(rect($0, heights: heights).maxY) }.max() ?? 0
        return CanvasPoint(x: minX, y: bottom + Double(rootSeparation))
    }

    /// Two non-overlapping positions for parallel "Ask Both" sibling cards (Antigravity + Claude).
    static func positionsForDualPair(parent: BlockNode?, in blocks: [BlockNode], heights: [UUID: CGFloat] = [:]) -> (CanvasPoint, CanvasPoint) {
        if let parent {
            let p1 = positionForNewChild(of: parent, in: blocks, heights: heights)
            let virtual = BlockNode(parentId: parent.id, position: p1, agent: .antigravity, promptText: "")
            let p2 = positionForNewChild(of: parent, in: blocks + [virtual], heights: heights)
            return (p1, p2)
        }
        let p1 = positionForNewRoot(in: blocks, heights: heights)
        let candidateX = p1.x + Double(defaultCardWidth + 48)
        let candidateRect = rect(at: CanvasPoint(x: candidateX, y: p1.y)).insetBy(dx: -collisionPadding, dy: -collisionPadding)
        if !blocks.contains(where: { candidateRect.intersects(rect($0, heights: heights)) }) {
            return (p1, CanvasPoint(x: candidateX, y: p1.y))
        }
        let virtual = BlockNode(position: p1, agent: .antigravity, promptText: "")
        let p2 = positionForNewRoot(in: blocks + [virtual], heights: heights)
        return (p1, p2)
    }

    // MARK: Tidy tree

    /// Subtree-height tidy layout for every root tree. Children are ordered by creation time.
    static func tidyLayout(_ blocks: [BlockNode], heights: [UUID: CGFloat] = [:]) -> [UUID: CanvasPoint] {
        let ids = Set(blocks.map(\.id))
        var byId: [UUID: BlockNode] = [:]
        var childrenOf: [UUID: [BlockNode]] = [:]
        var roots: [BlockNode] = []
        for b in blocks {
            byId[b.id] = b
            if let p = b.parentId, ids.contains(p) { childrenOf[p, default: []].append(b) } else { roots.append(b) }
        }
        for k in childrenOf.keys { childrenOf[k]!.sort { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) } }
        roots.sort { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }

        func nodeHeight(_ id: UUID) -> CGFloat {
            guard let b = byId[id] else { return cardHeight }
            return height(for: b, heights: heights)
        }

        var subtreeHeights: [UUID: CGFloat] = [:]
        func subtreeHeight(_ id: UUID, _ guardSet: inout Set<UUID>) -> CGFloat {
            if let h = subtreeHeights[id] { return h }
            let nh = nodeHeight(id)
            guard guardSet.insert(id).inserted else { return nh }
            let kids = childrenOf[id] ?? []
            let h: CGFloat
            if kids.isEmpty {
                h = nh
            } else {
                h = max(nh, kids.reduce(0) { $0 + subtreeHeight($1.id, &guardSet) } + verticalGap * CGFloat(kids.count - 1))
            }
            subtreeHeights[id] = h
            return h
        }

        var result: [UUID: CanvasPoint] = [:]
        func nodeWidth(_ id: UUID) -> CGFloat {
            byId[id].map { width(for: $0) } ?? defaultCardWidth
        }

        // x is derived from the parent's actual right edge, so a widened card never overlaps its children.
        // Sibling subtrees occupy disjoint vertical bands, so differing widths can't cause overlaps either.
        func place(_ id: UUID, x: CGFloat, centerY: CGFloat) {
            guard result[id] == nil else { return }
            let nh = nodeHeight(id)
            result[id] = CanvasPoint(x: Double(x), y: Double(centerY - nh / 2))
            let childX = x + nodeWidth(id) + horizontalGap
            let kids = childrenOf[id] ?? []
            guard !kids.isEmpty else { return }
            let total = kids.reduce(0) { $0 + (subtreeHeights[$1.id] ?? nodeHeight($1.id)) } + verticalGap * CGFloat(kids.count - 1)
            var top = centerY - total / 2
            for k in kids {
                let h = subtreeHeights[k.id] ?? nodeHeight(k.id)
                place(k.id, x: childX, centerY: top + h / 2)
                top += h + verticalGap
            }
            // Post-order: center the parent between its first and last child's centers, clamped within its band.
            if let firstChild = kids.first, let lastChild = kids.last,
               let fp = result[firstChild.id], let lp = result[lastChild.id] {
                let firstMid = CGFloat(fp.y) + nodeHeight(firstChild.id) / 2
                let lastMid = CGFloat(lp.y) + nodeHeight(lastChild.id) / 2
                let bandH = subtreeHeights[id] ?? nh
                let bandTop = centerY - bandH / 2
                let bandBottom = centerY + bandH / 2
                let idealY = (firstMid + lastMid) / 2 - nh / 2
                let clampedY = clamp(idealY, bandTop, max(bandTop, bandBottom - nh))
                result[id] = CanvasPoint(x: result[id]!.x, y: Double(clampedY))
            }
        }

        var cursorTop: CGFloat = 0
        for r in roots {
            var g = Set<UUID>()
            let h = subtreeHeight(r.id, &g)
            place(r.id, x: 0, centerY: cursorTop + h / 2)
            cursorTop += h + rootSeparation
        }
        // Anchor the first root at y = 0 so the layout is stable around the origin.
        if let first = roots.first, let p = result[first.id] {
            let dy = -p.y
            for (k, v) in result { result[k] = CanvasPoint(x: v.x, y: v.y + dy) }
        }
        return result
    }

    // MARK: Geometry

    static func boundingRect(_ blocks: [BlockNode], heights: [UUID: CGFloat] = [:]) -> CGRect? {
        guard let first = blocks.first else { return nil }
        return blocks.dropFirst().reduce(rect(first, heights: heights)) { $0.union(rect($1, heights: heights)) }
    }

    static func hasOverlaps(_ blocks: [BlockNode], heights: [UUID: CGFloat] = [:]) -> Bool {
        for i in blocks.indices {
            for j in blocks.indices where j > i {
                if rect(blocks[i], heights: heights).intersects(rect(blocks[j], heights: heights)) { return true }
            }
        }
        return false
    }

    static func worldToScreen(_ p: CGPoint, _ v: ViewportState) -> CGPoint {
        CGPoint(x: p.x * v.scale + v.offsetX, y: p.y * v.scale + v.offsetY)
    }

    static func screenToWorld(_ p: CGPoint, _ v: ViewportState) -> CGPoint {
        CGPoint(x: (p.x - v.offsetX) / v.scale, y: (p.y - v.offsetY) / v.scale)
    }

    static func screenRect(_ b: BlockNode, _ v: ViewportState, heights: [UUID: CGFloat] = [:]) -> CGRect {
        let o = worldToScreen(CGPoint(x: b.position.x, y: b.position.y), v)
        let h = height(for: b, heights: heights)
        return CGRect(x: o.x, y: o.y, width: width(for: b) * v.scale, height: h * v.scale)
    }

    /// Zoom keeping the world point under `anchor` (screen) fixed.
    static func zoom(_ v: ViewportState, to newScale: Double, anchor: CGPoint) -> ViewportState {
        let s = clamp(newScale, ViewportState.minScale, ViewportState.maxScale)
        let world = screenToWorld(anchor, v)
        var out = v
        out.scale = s
        out.offsetX = anchor.x - world.x * s
        out.offsetY = anchor.y - world.y * s
        return out
    }

    /// Viewport that fits `bounds` into `size` with padding (scale capped at 1.0).
    static func fit(_ bounds: CGRect, in size: CGSize, padding: CGFloat = 80) -> ViewportState {
        guard size.width > 1, size.height > 1 else { return ViewportState() }
        let availW = max(1, size.width - padding * 2)
        let availH = max(1, size.height - padding * 2)
        let s = clamp(min(availW / bounds.width, availH / bounds.height, 1.0), ViewportState.minScale, ViewportState.maxScale)
        return ViewportState(offsetX: size.width / 2 - bounds.midX * s,
                             offsetY: size.height / 2 - bounds.midY * s, scale: s)
    }

    /// Viewport that centers `block` at the current (or given) scale.
    static func center(on b: BlockNode, in size: CGSize, scale: Double, heights: [UUID: CGFloat] = [:]) -> ViewportState {
        let r = rect(b, heights: heights)
        return ViewportState(offsetX: size.width / 2 - r.midX * scale, offsetY: size.height / 2 - r.midY * scale, scale: scale)
    }
}
