import AppKit
import SwiftUI

typealias ResizeEdge = TreeLayoutEngine.ResizeEdge

/// Crisp diagonal resize cursors drawn once (no private cursor APIs).
@MainActor
enum DiagonalCursor {
    /// ↖↘ (top-left / bottom-right corners).
    static let nwse: NSCursor = make(flipped: false)
    /// ↗↙ (top-right / bottom-left corners).
    static let nesw: NSCursor = make(flipped: true)

    static func cursor(for edges: ResizeEdge) -> NSCursor {
        if edges == .topLeft || edges == .bottomRight { return nwse }
        if edges.isCorner { return nesw }
        return edges.isHorizontal ? .resizeLeftRight : .resizeUpDown
    }

    private static func make(flipped: Bool) -> NSCursor {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let ctx = NSGraphicsContext.current?.cgContext
            ctx?.saveGState()
            if flipped {
                ctx?.translateBy(x: rect.width, y: 0)
                ctx?.scaleBy(x: -1, y: 1)
            }
            // Arrow from bottom-left (2,2) to top-right (16,16) in AppKit coordinates == ↗↙;
            // for ↖↘ we draw from top-left to bottom-right.
            let a = NSPoint(x: 3, y: 15), b = NSPoint(x: 15, y: 3)
            func arrowPath() -> NSBezierPath {
                let p = NSBezierPath()
                p.move(to: a); p.line(to: b)
                // Heads
                p.move(to: a); p.line(to: NSPoint(x: a.x + 6, y: a.y)); p.move(to: a); p.line(to: NSPoint(x: a.x, y: a.y - 6))
                p.move(to: b); p.line(to: NSPoint(x: b.x - 6, y: b.y)); p.move(to: b); p.line(to: NSPoint(x: b.x, y: b.y + 6))
                p.lineCapStyle = .round
                p.lineJoinStyle = .round
                return p
            }
            let outline = arrowPath()
            outline.lineWidth = 4
            NSColor.white.setStroke()
            outline.stroke()
            let inner = arrowPath()
            inner.lineWidth = 1.6
            NSColor.black.setStroke()
            inner.stroke()
            ctx?.restoreGState()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 9, y: 9))
    }
}

/// Invisible hit zone for one edge or corner of a card. Hover sets the cursor; drag reports
/// translation (screen points); double-click resets.
struct CardResizeHandle: View {
    let edges: ResizeEdge
    let accent: Color
    @Binding var hovered: ResizeEdge?
    @Binding var active: ResizeEdge?
    var onBegin: () -> Void
    var onChange: (CGSize) -> Void
    var onEnd: () -> Void
    var onReset: () -> Void

    var body: some View {
        let thickness: CGFloat = 10
        let corner: CGFloat = 16
        let isActive = hovered == edges || active == edges
        Color.clear
            .frame(width: edges.isCorner ? corner : (edges.isHorizontal ? thickness : nil),
                   height: edges.isCorner ? corner : (edges.isVertical ? thickness : nil))
            .frame(maxWidth: edges.isCorner || edges.isHorizontal ? nil : .infinity,
                   maxHeight: edges.isCorner || edges.isVertical ? nil : .infinity)
            .contentShape(Rectangle())
            .overlay {
                if !edges.isCorner {
                    Capsule()
                        .fill(accent)
                        .frame(width: edges.isHorizontal ? 2.5 : 36, height: edges.isVertical ? 2.5 : 36)
                        .opacity(isActive ? 0.9 : 0)
                        .animation(.easeOut(duration: 0.12), value: isActive)
                        .allowsHitTesting(false)
                }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    if hovered != edges { hovered = edges }
                    DiagonalCursor.cursor(for: edges).set()
                case .ended:
                    if hovered == edges { hovered = nil }
                    if active == nil { NSCursor.arrow.set() }
                }
            }
            .highPriorityGesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        if active == nil {
                            active = edges
                            onBegin()
                        }
                        DiagonalCursor.cursor(for: edges).set()
                        onChange(value.translation)
                    }
                    .onEnded { _ in
                        active = nil
                        onEnd()
                        if hovered == nil { NSCursor.arrow.set() }
                    }
            )
            .onTapGesture(count: 2) { onReset() }
            .help(helpText)
    }

    private var helpText: String {
        if edges.isCorner { return "Drag to resize · double-click to reset size" }
        return edges.isHorizontal ? "Drag to resize width · double-click to reset" : "Drag to resize height · double-click to auto-fit"
    }
}
