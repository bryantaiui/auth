import AppKit
import SwiftUI

/// Anti-accidental-exit pinch detent for Page Mode.
///
/// - Two-finger scrolling is never touched (it belongs to the page's NSScrollView).
/// - Only pinch-*out* (negative magnification) charges the exit; pinch-in is ignored.
/// - Deadzone −0.08, full charge at −0.42, haptic + commit at charge 1, spring snap-back on release.
struct PageExitDetent: Equatable {
    static let deadzone: CGFloat = 0.08
    static let span: CGFloat = 0.34      // −0.08 … −0.42

    private(set) var cumulative: CGFloat = 0
    private(set) var committed = false

    var charge: CGFloat { clamp((-cumulative - Self.deadzone) / Self.span, 0, 1) }

    enum Output: Equatable { case none, charge(CGFloat), commit, snapBack }

    mutating func feed(magnification m: CGFloat, phase: NSEvent.Phase) -> Output {
        guard m.isFinite else { return .none }
        if phase.contains(.began) {
            cumulative = 0
            committed = false
        }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            defer { cumulative = 0; committed = false }
            return committed ? .none : .snapBack
        }
        guard !committed else { return .none }
        cumulative = min(0, cumulative + m) // pinch-in never builds charge
        if charge >= 1 {
            committed = true
            return .commit
        }
        return .charge(charge)
    }
}

struct PageGestureHost: NSViewRepresentable {
    var isEnabled: Bool
    var onCharge: (CGFloat) -> Void
    var onCommit: () -> Void
    var onSnapBack: () -> Void

    final class Coordinator {
        var detent = PageExitDetent()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> TrackpadMonitorView {
        let v = TrackpadMonitorView()
        update(v, context.coordinator)
        return v
    }

    func updateNSView(_ nsView: TrackpadMonitorView, context: Context) { update(nsView, context.coordinator) }

    private func update(_ v: TrackpadMonitorView, _ coordinator: Coordinator) {
        v.isEnabled = isEnabled
        let onCharge = onCharge, onCommit = onCommit, onSnapBack = onSnapBack
        v.handlers = .init(
            scroll: nil, // scrolling always reaches the page's scroll view
            magnify: { event, _ in
                switch coordinator.detent.feed(magnification: event.magnification, phase: event.phase) {
                case .charge(let c): onCharge(c)
                case .commit: onCommit()
                case .snapBack: onSnapBack()
                case .none: break
                }
                return true
            },
            pointer: nil
        )
    }
}
