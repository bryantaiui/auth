import AppKit
import Combine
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
    private var isPanningCanvas = false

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
            handlers = Handlers()
            coalescer.onFlush = nil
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
        isPanningCanvas = false
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard isEnabled, let window, event.window === window, !isHiddenOrHasHiddenAncestor else { return false }
        let p = convert(event.locationInWindow, from: nil)
        let inside = bounds.contains(p)
        switch event.type {
        case .scrollWheel:
            guard inside else { return false }
            if event.phase.contains(.began) {
                isPanningCanvas = !(yieldsToScrollViews && isOverScrollView(event))
            }
            if event.phase.isEmpty && event.momentumPhase.isEmpty {
                isPanningCanvas = false
                if yieldsToScrollViews, isOverScrollView(event) { return false }
                return handlers.scroll?(event, p) ?? false
            }
            let shouldConsume = isPanningCanvas || !(yieldsToScrollViews && isOverScrollView(event))
            if event.phase.contains(.cancelled)
                || event.momentumPhase.contains(.ended)
                || event.momentumPhase.contains(.cancelled) {
                isPanningCanvas = false
            }
            guard shouldConsume else { return false }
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
            if let sv = view as? NSScrollView {
                // Composer text editors always handle their own scrolling.
                if sv.documentView is NSTextView { return true }
                // Yield only when the scroll view actually overflows vertically (custom-height cards / chat).
                let docH = sv.documentView?.frame.height ?? 0
                let clipH = sv.contentView.bounds.height
                if docH > clipH + 1 { return true }
            }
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

    final class Coordinator {
        var onPan: (CGSize) -> Void
        var onZoom: (_ magnification: CGFloat, _ anchor: CGPoint, _ phase: NSEvent.Phase) -> Void
        var onSpaceChanged: (Bool) -> Void

        init(
            onPan: @escaping (CGSize) -> Void,
            onZoom: @escaping (CGFloat, CGPoint, NSEvent.Phase) -> Void,
            onSpaceChanged: @escaping (Bool) -> Void
        ) {
            self.onPan = onPan
            self.onZoom = onZoom
            self.onSpaceChanged = onSpaceChanged
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onPan: onPan, onZoom: onZoom, onSpaceChanged: onSpaceChanged)
    }

    func makeNSView(context: Context) -> TrackpadMonitorView {
        let v = TrackpadMonitorView()
        update(v, coordinator: context.coordinator)
        return v
    }

    func updateNSView(_ nsView: TrackpadMonitorView, context: Context) {
        update(nsView, coordinator: context.coordinator)
    }

    private func update(_ v: TrackpadMonitorView, coordinator: Coordinator) {
        coordinator.onPan = onPan
        coordinator.onZoom = onZoom
        coordinator.onSpaceChanged = onSpaceChanged
        v.isEnabled = isEnabled
        v.yieldsToScrollViews = true
        guard v.coalescer.onFlush == nil || v.handlers.scroll == nil else { return }
        v.coalescer.onFlush = { [weak coordinator] pan, mag, anchor, phase in
            guard let coordinator else { return }
            if pan != .zero { coordinator.onPan(pan) }
            if let mag { coordinator.onZoom(mag, anchor, phase) }
        }
        v.handlers = .init(
            scroll: { [weak coalescer = v.coalescer] event, point in
                guard let coalescer else { return false }
                if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
                    // Mouse-wheel zoom for non-trackpad users.
                    let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8
                    coalescer.enqueueZoom(magnification: dy / 300, anchor: point, phase: .changed)
                    return true
                }
                let mult: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
                coalescer.enqueuePan(CGSize(width: event.scrollingDeltaX * mult, height: event.scrollingDeltaY * mult))
                return true
            },
            magnify: { [weak coalescer = v.coalescer] event, point in
                guard let coalescer else { return false }
                coalescer.enqueueZoom(magnification: event.magnification, anchor: point, phase: event.phase)
                return true
            },
            spaceChanged: { [weak coordinator] down in
                coordinator?.onSpaceChanged(down)
            },
            middleDrag: { [weak coalescer = v.coalescer] delta in
                coalescer?.enqueuePan(delta)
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
    private var isActivelyZooming = false
    private var zoomSub: AnyCancellable?
    private weak var observedCamera: CanvasCamera?
    private var lastBoostedScale: Double = 1.0
    private var lastWalkTimestamp: CFTimeInterval = 0

    func bind(camera: CanvasCamera?) {
        guard observedCamera !== camera else { return }
        observedCamera = camera
        zoomSub?.cancel()
        guard let camera else {
            isActivelyZooming = false
            return
        }
        isActivelyZooming = camera.isActivelyZooming
        zoomSub = camera.$isActivelyZooming
            .removeDuplicates()
            .sink { [weak self] active in
                guard let self else { return }
                let wasActive = self.isActivelyZooming
                self.isActivelyZooming = active
                if !active, wasActive {
                    self.boostScaledLayers(force: true)
                }
            }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        return super.hitTest(point)
    }

    override func layout() {
        super.layout()
        // Wait until pinch zoom settles before re-rasterizing high-DPI backing bitmaps so 120Hz gestures stay GPU-only.
        if !isActivelyZooming {
            boostScaledLayers(force: false)
        }
    }

    func boostScaledLayers(force: Bool = true) {
        guard let root = layer else { return }
        let camScale = observedCamera?.viewport.scale ?? 1.0
        // Skip redundant full-tree traversals at <= 1.05x once already at native backing scale,
        // and throttle repeated pan-triggered walks when scale hasn't changed.
        if !force {
            if camScale <= 1.05 && lastBoostedScale <= 1.05 { return }
            let now = CACurrentMediaTime()
            if abs(camScale - lastBoostedScale) < 0.01 && (now - lastWalkTimestamp) < 0.15 { return }
        }
        lastBoostedScale = camScale
        lastWalkTimestamp = CACurrentMediaTime()
        let baseScale = window?.backingScaleFactor ?? 2.0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        Self.walkLayerTree(root, parentScale: 1.0, backingScale: baseScale)
        CATransaction.commit()
    }

    private static func walkLayerTree(_ l: CALayer, parentScale: CGFloat, backingScale: CGFloat) {
        if l.value(forKey: "authSkipScaleBoost") as? Bool == true { return }
        let sx = hypot(l.transform.m11, l.transform.m12)
        let sy = hypot(l.transform.m21, l.transform.m22)
        let localScale = max(sx, sy)
        let effective = parentScale * (localScale > 0.001 ? localScale : 1.0)
        let w = l.bounds.width, h = l.bounds.height
        let maxDim = max(w, h)
        let area = max(0, w * h)
        let desired = targetContentsScale(effectiveScale: effective, backingScale: backingScale, maxLayerDimension: maxDim, layerArea: area)
        if abs(l.contentsScale - desired) > 0.05 {
            l.contentsScale = desired
            l.setNeedsDisplay()
        }
        let subSx = hypot(l.sublayerTransform.m11, l.sublayerTransform.m12)
        let subSy = hypot(l.sublayerTransform.m21, l.sublayerTransform.m22)
        let subScale = max(subSx, subSy)
        let childParent = effective * (subScale > 0.001 ? subScale : 1.0)
        for sub in l.sublayers ?? [] {
            walkLayerTree(sub, parentScale: childParent, backingScale: backingScale)
        }
    }

    static func targetContentsScale(effectiveScale: CGFloat, backingScale: CGFloat, maxLayerDimension: CGFloat, layerArea: CGFloat = 0) -> CGFloat {
        guard effectiveScale > 1.05 else { return backingScale }
        // Cap boost at 2.0x backingScale (4.0x on Retina) and <= 4M total pixels to keep VRAM tight at 120Hz.
        let quantized = min(2.0, ceil(effectiveScale * 4.0) / 4.0)
        let desired = backingScale * quantized
        var cap = desired
        if maxLayerDimension > 0, maxLayerDimension.isFinite {
            cap = min(cap, max(backingScale, floor(8192.0 / maxLayerDimension)))
        }
        if layerArea > 0, layerArea.isFinite {
            cap = min(cap, max(backingScale, floor(sqrt(4_000_000.0 / layerArea))))
        }
        return min(desired, cap)
    }

    /// Pure geometry check used by the self-test (same rule as `hitTest`).
    static func accepts(_ localPoint: NSPoint, in bounds: NSRect) -> Bool { bounds.contains(localPoint) }
}

struct HitClippedView<Content: View>: NSViewRepresentable {
    var camera: CanvasCamera? = nil
    let content: Content

    init(camera: CanvasCamera? = nil, @ViewBuilder content: () -> Content) {
        self.camera = camera
        self.content = content()
    }

    func makeNSView(context: Context) -> HitClippedHostingView<Content> {
        let v = HitClippedHostingView(rootView: content)
        v.sizingOptions = []
        v.translatesAutoresizingMaskIntoConstraints = true
        v.layer?.masksToBounds = true
        v.bind(camera: camera)
        return v
    }

    func updateNSView(_ nsView: HitClippedHostingView<Content>, context: Context) {
        nsView.bind(camera: camera)
        nsView.rootView = content
    }
}
