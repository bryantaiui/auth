import SwiftUI

/// High-frequency canvas camera state, isolated from `WorkspaceController` and from individual
/// `BlockCardView`s so pans/pinches run at locked 120Hz ProMotion without re-evaluating cards.
@MainActor
final class CanvasCamera: ObservableObject {
    @Published var viewport = ViewportState()
    /// True during active pinch-zoom; settles 120ms after the gesture ends.
    @Published var isActivelyZooming = false
    /// Size of the canvas viewport in points (kept current by the canvas view).
    var viewSize: CGSize = CGSize(width: 1000, height: 700)
    /// False until the canvas has reported its real size once.
    var hasMeasuredSize = false
    /// Card under the pointer (used by pinch-in-to-enter); not published to avoid re-renders.
    var hoveredBlockId: UUID?
    /// Last pointer location inside the canvas (screen space).
    var lastPointer: CGPoint?
    /// Card currently being dragged or resized (never culled; hides the floating toolbar).
    @Published var interactingBlockId: UUID?
    /// Measured rendered card heights (world points) keyed by block ID for variable-height layout.
    @Published var cardHeights: [UUID: CGFloat] = [:]

    private var zoomSettleWork: DispatchWorkItem?

    func beginActiveZoom() {
        if !isActivelyZooming { isActivelyZooming = true }
        zoomSettleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.isActivelyZooming = false }
        }
        zoomSettleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
    }

    func endActiveZoomSoon() {
        zoomSettleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.isActivelyZooming = false }
        }
        zoomSettleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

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
