import SwiftUI

/// High-frequency canvas camera state, isolated from `WorkspaceController` so pans/pinches only
/// re-render the canvas — never the sidebar or toolbar.
@MainActor
final class CanvasCamera: ObservableObject {
    @Published var viewport = ViewportState()
    /// Size of the canvas viewport in points (kept current by the canvas view).
    var viewSize: CGSize = CGSize(width: 1000, height: 700)
    /// False until the canvas has reported its real size once.
    var hasMeasuredSize = false
    /// Card under the pointer (used by pinch-in-to-enter); not published to avoid re-renders.
    var hoveredBlockId: UUID?
    /// Last pointer location inside the canvas (screen space).
    var lastPointer: CGPoint?
    /// Measured rendered card heights (world points) keyed by block ID for variable-height layout.
    @Published var cardHeights: [UUID: CGFloat] = [:]

    func updateCardHeight(_ id: UUID, _ height: CGFloat) {
        guard height.isFinite else { return }
        let clamped = max(TreeLayoutEngine.cardHeight, ceil(height))
        if abs((cardHeights[id] ?? 0) - clamped) > 2 {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if abs((self.cardHeights[id] ?? 0) - clamped) > 2 {
                    self.cardHeights[id] = clamped
                }
            }
        }
    }
}

/// Canvas ↔ Page morph and the anti-accidental-exit charge.
@MainActor
final class ZoomState: ObservableObject {
    /// 0 = page drawn at the source card rect, 1 = full viewport.
    @Published var morphProgress: CGFloat = 0
    /// Screen-space card rect the page morphs from/to.
    @Published var cardRect: CGRect = .zero
    /// Rubber-band pinch-out charge ∈ [0, 1].
    @Published var exitCharge: CGFloat = 0
    /// Direction of the page glide (true: new page enters from the right).
    @Published var glideForward = true
    /// True while the exit/enter morph is animating.
    @Published var isMorphing = false
}
