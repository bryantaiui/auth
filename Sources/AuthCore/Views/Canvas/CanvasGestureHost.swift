import AppKit
import SwiftUI

/// Window-local trackpad monitor bound to a view's bounds. SwiftUI's `MagnifyGesture` and
/// `ScrollView` fight on macOS, so raw `scrollWheel` / `magnify` events are intercepted here and
/// coalesced at display refresh rate (120Hz ProMotion / 60Hz). No `.mouseMoved` monitor is installed
/// so idle mouse movement uses 0.0% CPU.
final class TrackpadMonitorView: NSView {
    struct Handlers {
        /// Return true if the scroll event was consumed.
        var scroll: ((NSEvent, CGPoint) -> Bool)?
        /// Return true if the magnify event was consumed.
        var magnify: ((NSEvent, CGPoint) -> Bool)?
        var spaceChanged: ((Bool) -> Void)?
        var middleDrag: ((CGSize) -> Void)?
    }

    var handlers = Handlers()
    var isEnabled = true
    /// When true, scrolls over an embedded NSScrollView (text editors, code blocks) are left alone.
    var yieldsToScrollViews = true
    let coalescer = DisplayLinkCoalescer()

    private var monitor: Any?
    private var middlePanLast: CGPoint?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            coalescer.attach(to: self)
            install()
        } else {
            coalescer.detach()
            uninstall()
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    private func install() {
        guard monitor == nil else { return }
        // Only listen for active scroll/magnify/middle-drag/spacebar — zero idle `.mouseMoved` wakeups.
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.scrollWheel, .magnify, .otherMouseDown, .otherMouseDragged, .otherMouseUp, .keyDown, .keyUp]
        ) { [weak self] event in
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
        case .scrollWheel:
            guard inside else { return false }
            if yieldsToScrollViews, isOverScrollView(event) { return false }
            return handlers.scroll?(event, p) ?? false
        case .magnify:
            guard inside else { return false }
            return handlers.magnify?(event, p) ?? false
        case .otherMouseDown where event.buttonNumber == 2:
            guard inside else { return false }
            middlePanLast = p
            return true
        case .otherMouseDragged where event.buttonNumber == 2:
            guard let prev = middlePanLast else { return false }
            let delta = CGSize(width: p.x - prev.x, height: p.y - prev.y)
            middlePanLast = p
            handlers.middleDrag?(delta)
            return true
        case .otherMouseUp where event.buttonNumber == 2:
            let was = middlePanLast != nil
            middlePanLast = nil
            return was
        case .keyDown where event.keyCode == 49 && !event.isARepeat: // Spacebar down
            if !(window.firstResponder is NSTextView) {
                handlers.spaceChanged?(true)
            }
            return false
        case .keyUp where event.keyCode == 49:
            handlers.spaceChanged?(false)
            return false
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

/// Canvas Mode: two-finger scroll pans and pinch zooms anchored at the pointer,
/// coalesced at ProMotion 120Hz via `DisplayLinkCoalescer`.
struct CanvasGestureHost: NSViewRepresentable {
    var isEnabled: Bool
    var onPan: (CGSize) -> Void
    var onZoom: (_ magnification: CGFloat, _ anchor: CGPoint, _ phase: NSEvent.Phase) -> Void
    var onSpaceChanged: (Bool) -> Void = { _ in }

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
        v.coalescer.onFlush = { pan, mag, anchor, phase in
            if pan != .zero { onPan(pan) }
            if let mag { onZoom(mag, anchor, phase) }
        }
        v.handlers = .init(
            scroll: { event, point in
                if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
                    // Mouse-wheel zoom for non-trackpad users.
                    let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8
                    v.coalescer.enqueueZoom(magnification: dy / 300, anchor: point, phase: .changed)
                    return true
                }
                let mult: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
                v.coalescer.enqueuePan(CGSize(width: event.scrollingDeltaX * mult, height: event.scrollingDeltaY * mult))
                return true
            },
            magnify: { event, point in
                v.coalescer.enqueueZoom(magnification: event.magnification, anchor: point, phase: event.phase)
                return true
            },
            spaceChanged: onSpaceChanged,
            middleDrag: { delta in
                v.coalescer.enqueuePan(delta)
            }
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

// MARK: - Hard hit-test clip (bug 2f)

/// `NSHostingView` whose hit-testing stops at its own bounds. SwiftUI's `.clipped()` only clips drawing,
/// so canvas cards panned under the top bar or sidebars could otherwise steal their clicks.
final class HitClippedHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        return super.hitTest(point)
    }

    /// Pure geometry check used by the self-test (same rule as `hitTest`).
    static func accepts(_ localPoint: NSPoint, in bounds: NSRect) -> Bool { bounds.contains(localPoint) }
}

struct HitClippedView<Content: View>: NSViewRepresentable {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    func makeNSView(context: Context) -> HitClippedHostingView<Content> {
        let v = HitClippedHostingView(rootView: content)
        v.sizingOptions = []
        v.translatesAutoresizingMaskIntoConstraints = true
        v.layer?.masksToBounds = true
        return v
    }

    func updateNSView(_ nsView: HitClippedHostingView<Content>, context: Context) {
        nsView.rootView = content
    }
}
