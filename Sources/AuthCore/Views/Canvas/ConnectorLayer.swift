import AppKit
import SwiftUI

/// Pure geometry, smart nearest-face auto-anchoring, cubic Bézier math, arrowheads, and hit-testing
/// for purely visual aesthetic arrows (`CanvasConnector`). Ignored by AI context and tree layout.
enum ConnectorGeometry {
    struct Curve {
        let start: CGPoint
        let c1: CGPoint
        let c2: CGPoint
        let end: CGPoint
        var midpoint: CGPoint { sample(t: 0.5) }

        func sample(t: CGFloat) -> CGPoint {
            let u = 1 - t
            let u2 = u * u, t2 = t * t
            let x = u2 * u * start.x + 3 * u2 * t * c1.x + 3 * u * t2 * c2.x + t2 * t * end.x
            let y = u2 * u * start.y + 3 * u2 * t * c1.y + 3 * u * t2 * c2.y + t2 * t * end.y
            return CGPoint(x: x, y: y)
        }
    }

    static func resolveAnchors(from fromRect: CGRect, to toRect: CGRect,
                               fromAnchor: ConnectorAnchor, toAnchor: ConnectorAnchor) -> (ConnectorAnchor, ConnectorAnchor) {
        let dx = toRect.midX - fromRect.midX
        let dy = toRect.midY - fromRect.midY
        let f: ConnectorAnchor = fromAnchor != .auto ? fromAnchor : {
            if abs(dx) >= abs(dy) { return dx >= 0 ? .right : .left }
            return dy >= 0 ? .bottom : .top
        }()
        let t: ConnectorAnchor = toAnchor != .auto ? toAnchor : {
            if abs(dx) >= abs(dy) { return dx >= 0 ? .left : .right }
            return dy >= 0 ? .top : .bottom
        }()
        return (f, t)
    }

    static func anchorPoint(on rect: CGRect, anchor: ConnectorAnchor) -> CGPoint {
        switch anchor {
        case .top: return CGPoint(x: rect.midX, y: rect.minY)
        case .bottom: return CGPoint(x: rect.midX, y: rect.maxY)
        case .left: return CGPoint(x: rect.minX, y: rect.midY)
        case .right, .auto: return CGPoint(x: rect.maxX, y: rect.midY)
        }
    }

    static func tangent(for anchor: ConnectorAnchor) -> CGVector {
        switch anchor {
        case .top: return CGVector(dx: 0, dy: -1)
        case .bottom: return CGVector(dx: 0, dy: 1)
        case .left: return CGVector(dx: -1, dy: 0)
        case .right, .auto: return CGVector(dx: 1, dy: 0)
        }
    }

    static func curve(for conn: CanvasConnector, byId: [UUID: BlockNode], heights: [UUID: CGFloat]) -> Curve? {
        guard let from = byId[conn.fromBlockId], let to = byId[conn.toBlockId] else { return nil }
        let fr = TreeLayoutEngine.rect(from, heights: heights)
        let tr = TreeLayoutEngine.rect(to, heights: heights)
        let (fa, ta) = resolveAnchors(from: fr, to: tr, fromAnchor: conn.fromAnchor, toAnchor: conn.toAnchor)
        return curve(start: anchorPoint(on: fr, anchor: fa), fromAnchor: fa,
                     end: anchorPoint(on: tr, anchor: ta), toAnchor: ta)
    }

    static func curve(start: CGPoint, fromAnchor: ConnectorAnchor, end: CGPoint, toAnchor: ConnectorAnchor) -> Curve {
        let dist = hypot(end.x - start.x, end.y - start.y)
        let handle = max(36, min(180, dist * 0.42))
        let vt = tangent(for: fromAnchor)
        let wt = tangent(for: toAnchor)
        let c1 = CGPoint(x: start.x + vt.dx * handle, y: start.y + vt.dy * handle)
        let c2 = CGPoint(x: end.x + wt.dx * handle, y: end.y + wt.dy * handle)
        return Curve(start: start, c1: c1, c2: c2, end: end)
    }

    static func arrowheadPath(curve: Curve, size: CGFloat) -> Path {
        // Tangent near t = 1 points from sample(0.94) toward curve.end (fallback c2).
        let near = curve.sample(t: 0.94)
        var vx = curve.end.x - near.x
        var vy = curve.end.y - near.y
        if hypot(vx, vy) < 0.01 {
            vx = curve.end.x - curve.c2.x
            vy = curve.end.y - curve.c2.y
        }
        let len = max(hypot(vx, vy), 0.001)
        let ux = vx / len, uy = vy / len
        let px = -uy, py = ux
        let tip = curve.end
        let back = CGPoint(x: tip.x - ux * size, y: tip.y - uy * size)
        let wing = size * 0.56
        let left = CGPoint(x: back.x + px * wing, y: back.y + py * wing)
        let right = CGPoint(x: back.x - px * wing, y: back.y - py * wing)
        var p = Path()
        p.move(to: tip)
        p.addLine(to: left)
        p.addLine(to: right)
        p.closeSubpath()
        return p
    }

    /// World-space hit test against all connector curves (24-segment polyline distance check).
    static func hitTest(worldPoint: CGPoint, connectors: [CanvasConnector], blocks: [BlockNode],
                        heights: [UUID: CGFloat], tolerance: CGFloat = 10) -> UUID? {
        guard !connectors.isEmpty else { return nil }
        let byId = Dictionary(blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var bestId: UUID?
        var bestDist = tolerance
        for conn in connectors.reversed() {
            guard let c = curve(for: conn, byId: byId, heights: heights) else { continue }
            var prev = c.start
            for step in 1...24 {
                let pt = c.sample(t: CGFloat(step) / 24)
                let d = distanceToSegment(worldPoint, prev, pt)
                if d <= bestDist {
                    bestDist = d
                    bestId = conn.id
                }
                prev = pt
            }
        }
        return bestId
    }

    static func distanceToSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let vx = b.x - a.x, vy = b.y - a.y
        let len2 = vx * vx + vy * vy
        guard len2 > 0.0001 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = clamp(((p.x - a.x) * vx + (p.y - a.y) * vy) / len2, 0, 1)
        return hypot(p.x - (a.x + t * vx), p.y - (a.y + t * vy))
    }
}

// MARK: - Canvas rendering layer

struct ConnectorLayer: View {
    let blocks: [BlockNode]
    let connectors: [CanvasConnector]
    let draft: DraftConnector?
    let viewport: ViewportState
    let selectedId: UUID?
    let heights: [UUID: CGFloat]

    var body: some View {
        let byId = Dictionary(blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let scale = max(viewport.scale, 0.05)

        ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                for conn in connectors {
                    guard let worldCurve = ConnectorGeometry.curve(for: conn, byId: byId, heights: heights) else { continue }
                    let c = toScreen(worldCurve)
                    let isSel = conn.id == selectedId
                    let color = strokeColor(conn.color, selected: isSel)
                    let lw = max(1.2, (isSel ? 2.4 : 1.8) * scale)
                    var path = Path()
                    path.move(to: c.start)
                    path.addCurve(to: c.end, control1: c.c1, control2: c.c2)

                    let style: StrokeStyle = conn.style == .dashed
                        ? StrokeStyle(lineWidth: lw, lineCap: .round, dash: [max(4, 7 * scale), max(3, 5 * scale)])
                        : StrokeStyle(lineWidth: lw, lineCap: .round)

                    if isSel {
                        ctx.stroke(path, with: .color(color.opacity(0.28)), style: StrokeStyle(lineWidth: lw + 4 * scale, lineCap: .round))
                    }
                    ctx.stroke(path, with: .color(color), style: style)
                    let head = ConnectorGeometry.arrowheadPath(curve: c, size: max(7, 10 * scale))
                    ctx.fill(head, with: .color(color))
                }

                if let draft, let from = byId[draft.fromBlockId] {
                    let fr = TreeLayoutEngine.rect(from, heights: heights)
                    let startW = ConnectorGeometry.anchorPoint(on: fr, anchor: draft.fromAnchor)
                    let (endW, toAnchor): (CGPoint, ConnectorAnchor) = {
                        if let tid = draft.hoveredTargetBlockId, let target = byId[tid] {
                            let tr = TreeLayoutEngine.rect(target, heights: heights)
                            let (_, ta) = ConnectorGeometry.resolveAnchors(from: fr, to: tr,
                                                                           fromAnchor: draft.fromAnchor, toAnchor: .auto)
                            return (ConnectorGeometry.anchorPoint(on: tr, anchor: ta), ta)
                        }
                        let dx = draft.currentWorldPoint.x - fr.midX
                        let dy = draft.currentWorldPoint.y - fr.midY
                        let autoIn: ConnectorAnchor = abs(dx) >= abs(dy) ? (dx >= 0 ? .left : .right) : (dy >= 0 ? .top : .bottom)
                        return (draft.currentWorldPoint, autoIn)
                    }()
                    let worldCurve = ConnectorGeometry.curve(start: startW, fromAnchor: draft.fromAnchor,
                                                             end: endW, toAnchor: toAnchor)
                    let c = toScreen(worldCurve)
                    let lw = max(1.5, 2.0 * scale)
                    var path = Path()
                    path.move(to: c.start)
                    path.addCurve(to: c.end, control1: c.c1, control2: c.c2)
                    ctx.stroke(path, with: .color(Theme.accent),
                               style: StrokeStyle(lineWidth: lw, lineCap: .round, dash: [max(4, 6 * scale), max(3, 4 * scale)]))
                    ctx.fill(ConnectorGeometry.arrowheadPath(curve: c, size: max(8, 11 * scale)), with: .color(Theme.accent))
                }
            }
            .allowsHitTesting(false)

            // Labels centered along each labeled connector
            ForEach(connectors) { conn in
                if let label = conn.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty,
                   let worldCurve = ConnectorGeometry.curve(for: conn, byId: byId, heights: heights) {
                    let mid = TreeLayoutEngine.worldToScreen(worldCurve.midpoint, viewport)
                    Text(label)
                        .font(.system(size: max(9.5, 11 * min(scale, 1.2)), weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Theme.cardBackground))
                        .overlay(Capsule().strokeBorder(strokeColor(conn.color, selected: conn.id == selectedId).opacity(0.6)))
                        .position(mid)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func toScreen(_ c: ConnectorGeometry.Curve) -> ConnectorGeometry.Curve {
        ConnectorGeometry.Curve(
            start: TreeLayoutEngine.worldToScreen(c.start, viewport),
            c1: TreeLayoutEngine.worldToScreen(c.c1, viewport),
            c2: TreeLayoutEngine.worldToScreen(c.c2, viewport),
            end: TreeLayoutEngine.worldToScreen(c.end, viewport)
        )
    }

    private func strokeColor(_ color: CardColor, selected: Bool) -> Color {
        if let tint = Theme.cardTint(color) { return tint.accent }
        return selected ? Theme.accent : Theme.textTertiary.opacity(0.85)
    }
}

// MARK: - Connector Floating Toolbar

struct ConnectorFloatingToolbar: View {
    @EnvironmentObject var session: WindowSession
    let connector: CanvasConnector
    @State private var showLabelPopover = false
    @State private var labelDraft = ""

    var body: some View {
        HStack(spacing: 5) {
            ForEach(CardColor.allCases) { c in
                ConnectorSwatch(color: c, isCurrent: connector.color == c) {
                    session.setConnectorColor(connector.id, c)
                }
            }
            Rectangle().fill(Theme.divider).frame(width: 1, height: 14).padding(.horizontal, 3)

            Button { session.toggleConnectorStyle(connector.id) } label: {
                Image(systemName: connector.style == .dashed ? "line.diagonal" : "ellipsis")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Theme.subtleFill))
            }
            .buttonStyle(.plain)
            .help(connector.style == .dashed ? "Switch to Solid Arrow" : "Switch to Dashed Arrow")

            Button { session.flipConnector(connector.id) } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Theme.subtleFill))
            }
            .buttonStyle(.plain)
            .help("Flip Arrow Direction")

            Button {
                labelDraft = connector.label ?? ""
                showLabelPopover.toggle()
            } label: {
                Image(systemName: "tag")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle((connector.label?.isEmpty == false) ? Theme.accent : Theme.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Theme.subtleFill))
            }
            .buttonStyle(.plain)
            .help("Edit Arrow Label")
            .popover(isPresented: $showLabelPopover, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Arrow Label")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                    TextField("e.g. leads to, vs., step 2", text: $labelDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                        .onSubmit {
                            session.setConnectorLabel(connector.id, labelDraft)
                            showLabelPopover = false
                        }
                    HStack {
                        if connector.label?.isEmpty == false {
                            Button("Clear") {
                                session.setConnectorLabel(connector.id, nil)
                                showLabelPopover = false
                            }
                            .font(.system(size: 11.5))
                        }
                        Spacer()
                        Button("Save") {
                            session.setConnectorLabel(connector.id, labelDraft)
                            showLabelPopover = false
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .padding(10)
                .frame(width: 220)
            }

            Button { session.deleteConnector(connector.id) } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.danger)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Theme.subtleFill))
            }
            .buttonStyle(.plain)
            .help("Delete Arrow (Delete)")
        }
        .padding(.horizontal, 9)
        .frame(height: 32)
        .background(Capsule().fill(.regularMaterial))
        .overlay(Capsule().strokeBorder(Theme.cardBorder))
        .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
        .fixedSize()
    }
}

private struct ConnectorSwatch: View {
    let color: CardColor
    let isCurrent: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if color == .default {
                    Circle().fill(Theme.textTertiary.opacity(0.5))
                } else {
                    Circle().fill(Theme.cardSwatch(color))
                }
                if isCurrent {
                    Circle().strokeBorder(Theme.accent, lineWidth: 2).padding(-2.5)
                }
            }
            .frame(width: 13, height: 13)
        }
        .buttonStyle(.plain)
        .help(color == .default ? "Neutral" : color.label)
    }
}
