import AppKit
import SwiftUI

/// Window-local trackpad monitor bound to a view's bounds. SwiftUI's `MagnifyGesture` and
/// `ScrollView` fight on macOS, so raw `scrollWheel` / `magnify` events are intercepted here.
/// The view itself is transparent to clicks (`hitTest` → nil).
final class TrackpadMonitorView: NSView {
    struct Handlers {
        /// Return true if the scroll event was consumed.
        var scroll: ((NSEvent, CGPoint) -> Bool)?
        /// Return true if the magnify event was consumed.
        var magnify: ((NSEvent, CGPoint) -> Bool)?
        var pointer: ((CGPoint?) -> Void)?
    }

    var handlers = Handlers()
    var isEnabled = true
    /// When true, scrolls over an embedded NSScrollView (text editors, code blocks) are left alone.
    var yieldsToScrollViews = true
    private var monitor: Any?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { install() } else { uninstall() }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    private func install() {
        guard monitor == nil else { return }
        window?.acceptsMouseMovedEvents = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .mouseMoved]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event) ? nil : event
        }
    }

    private func uninstall() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard isEnabled, let window, event.window === window, !isHiddenOrHasHiddenAncestor else { return false }
        let p = convert(event.locationInWindow, from: nil)
        let inside = bounds.contains(p)
        switch event.type {
        case .mouseMoved:
            handlers.pointer?(inside ? p : nil)
            return false
        case .scrollWheel:
            guard inside else { return false }
            if yieldsToScrollViews, isOverScrollView(event) { return false }
            return handlers.scroll?(event, p) ?? false
        case .magnify:
            guard inside else { return false }
            return handlers.magnify?(event, p) ?? false
        default:
            return false
        }
    }

    private func isOverScrollView(_ event: NSEvent) -> Bool {
        guard let content = window?.contentView else { return false }
        let pt = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        var v = content.hitTest(pt)
        while let view = v {
            if view === self { return false }
            if view is NSScrollView { return true }
            v = view.superview
        }
        return false
    }
}

/// Canvas Mode: two-finger scroll pans, pinch zooms anchored at the pointer.
struct CanvasGestureHost: NSViewRepresentable {
    var isEnabled: Bool
    var onPan: (CGSize) -> Void
    var onZoom: (_ magnification: CGFloat, _ anchor: CGPoint, _ phase: NSEvent.Phase) -> Void
    var onPointer: (CGPoint?) -> Void

    func makeNSView(context: Context) -> TrackpadMonitorView {
        let v = TrackpadMonitorView()
        update(v)
        return v
    }

    func updateNSView(_ nsView: TrackpadMonitorView, context: Context) { update(nsView) }

    private func update(_ v: TrackpadMonitorView) {
        v.isEnabled = isEnabled
        v.yieldsToScrollViews = true
        let onPan = onPan, onZoom = onZoom
        v.handlers = .init(
            scroll: { event, point in
                if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
                    // Mouse-wheel zoom for non-trackpad users.
                    let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8
                    onZoom(dy / 300, point, .changed)
                    return true
                }
                let mult: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
                onPan(CGSize(width: event.scrollingDeltaX * mult, height: event.scrollingDeltaY * mult))
                return true
            },
            magnify: { event, point in
                onZoom(event.magnification, point, event.phase)
                return true
            },
            pointer: onPointer
        )
    }
}

/// Lets the custom top bar drag the window (and double-click to zoom), like a real titlebar.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
                if action == "Minimize" { window?.performMiniaturize(nil) } else if action != "None" { window?.performZoom(nil) }
                return
            }
            window?.performDrag(with: event)
        }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}
