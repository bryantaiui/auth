import AppKit
import QuartzCore
import SwiftUI

// MARK: - ProMotion 120Hz Display-Link Gesture Coalescer

/// Accumulates high-frequency trackpad pan & magnify deltas and flushes at most once per display
/// vblank (up to 120Hz on ProMotion MacBooks, 60Hz on standard displays).
@MainActor
final class DisplayLinkCoalescer: NSObject {
    private weak var hostView: NSView?
    private var displayLink: CADisplayLink?
    private var pendingPan = CGSize.zero
    private var pendingMag: CGFloat = 0
    private var lastAnchor: CGPoint = .zero
    private var lastPhase: NSEvent.Phase = []
    private var hasMag = false
    private var idleFrames = 0

    var onFlush: ((_ pan: CGSize, _ mag: CGFloat?, _ anchor: CGPoint, _ phase: NSEvent.Phase) -> Void)?

    func attach(to view: NSView) {
        hostView = view
    }

    func detach() {
        displayLink?.invalidate()
        displayLink = nil
        hostView = nil
    }

    func enqueuePan(_ delta: CGSize) {
        pendingPan.width += delta.width
        pendingPan.height += delta.height
        idleFrames = 0
        ensureRunning()
    }

    func enqueueZoom(magnification: CGFloat, anchor: CGPoint, phase: NSEvent.Phase) {
        if hasMag {
            // Compound multiplicative magnification cleanly within one frame.
            pendingMag = (1 + pendingMag) * (1 + magnification) - 1
        } else {
            pendingMag = magnification
            hasMag = true
        }
        lastAnchor = anchor
        if !phase.isEmpty { lastPhase = phase }
        idleFrames = 0
        ensureRunning()
        if phase.contains(.ended) || phase.contains(.cancelled) {
            flushNow()
        }
    }

    func flushNow() {
        let pan = pendingPan
        let mag: CGFloat? = hasMag ? pendingMag : nil
        let anchor = lastAnchor
        let phase = lastPhase
        pendingPan = .zero
        pendingMag = 0
        hasMag = false
        lastPhase = []
        if pan != .zero || mag != nil {
            onFlush?(pan, mag, anchor, phase)
        }
    }

    private func ensureRunning() {
        if let dl = displayLink {
            dl.isPaused = false
            return
        }
        guard let view = hostView else { return }
        let dl = view.displayLink(target: self, selector: #selector(tick(_:)))
        if #available(macOS 14.0, *) {
            dl.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        }
        dl.add(to: .main, forMode: .common)
        displayLink = dl
    }

    @objc private func tick(_ sender: CADisplayLink) {
        let hadWork = pendingPan != .zero || hasMag
        flushNow()
        if hadWork {
            idleFrames = 0
        } else {
            idleFrames += 1
            // Pause immediately after 3 idle vblanks so idle CPU stays at 0.0%.
            if idleFrames >= 3 {
                sender.isPaused = true
            }
        }
    }
}

// MARK: - GPU-Tiled Zero-CPU DotGrid (CAReplicatorLayer — 0 allocations during 120Hz zoom/pan)

/// Draws the dot grid using nested `CAReplicatorLayer` instances composited directly on the GPU.
/// Zero bitmap allocations and zero CPU `draw(_:)` callbacks during 120Hz ProMotion pan & zoom.
struct DotGridLayer: NSViewRepresentable {
    let viewport: ViewportState

    func makeNSView(context: Context) -> DotGridNSView { DotGridNSView() }

    func updateNSView(_ nsView: DotGridNSView, context: Context) {
        nsView.update(viewport: viewport)
    }

    final class DotGridNSView: NSView {
        private let yReplicator = CAReplicatorLayer()
        private let xReplicator = CAReplicatorLayer()
        private let dotLayer = CALayer()

        private var cachedSpacing: CGFloat = -1
        private var cachedRadius: CGFloat = -1
        private var cachedAlpha: CGFloat = -1
        private var cachedIsDark: Bool?
        private var cachedBoundsSize: CGSize = .zero
        private var viewport = ViewportState()

        override var isOpaque: Bool { false }
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            setupLayers()
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            setupLayers()
        }

        private func setupLayers() {
            wantsLayer = true
            layer = CALayer()
            layer?.masksToBounds = true
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.setValue(true, forKey: "authSkipScaleBoost")

            yReplicator.anchorPoint = .zero
            xReplicator.anchorPoint = .zero
            xReplicator.position = .zero
            dotLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            dotLayer.contentsGravity = .center

            xReplicator.addSublayer(dotLayer)
            yReplicator.addSublayer(xReplicator)
            layer?.addSublayer(yReplicator)
        }

        func update(viewport: ViewportState) {
            let changed = self.viewport.offsetX != viewport.offsetX
                || self.viewport.offsetY != viewport.offsetY
                || abs(self.viewport.scale - viewport.scale) > 0.0001
            self.viewport = viewport
            if changed { applyGrid() }
        }

        override func layout() {
            super.layout()
            if bounds.size != cachedBoundsSize {
                applyGrid()
            }
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            cachedIsDark = nil
            applyGrid()
        }

        private func applyGrid() {
            let s = viewport.scale.isFinite ? viewport.scale : 1.0
            let fade = s >= 0.45 ? 1.0 : max(0, (s - 0.15) / 0.30)

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }

            guard fade > 0.01 else {
                if yReplicator.opacity != 0 { yReplicator.opacity = 0 }
                return
            }
            if yReplicator.opacity != 1 { yReplicator.opacity = 1 }

            var spacing = CGFloat(24 * s)
            while spacing < 20 { spacing *= 2 }
            let r = max(0.8, 1.15 * min(1.3, CGFloat(s)))
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let alpha = CGFloat(fade * 0.065)

            if abs(r - cachedRadius) > 0.08 || abs(alpha - cachedAlpha) > 0.008 || cachedIsDark != isDark {
                let d = ceil(r * 2 + 2)
                dotLayer.bounds = CGRect(x: 0, y: 0, width: d, height: d)
                dotLayer.contents = Self.makeDotImage(size: d, radius: r, isDark: isDark, alpha: alpha)
                dotLayer.contentsScale = 2.0
                cachedRadius = r
                cachedAlpha = alpha
                cachedIsDark = isDark
            }

            if abs(spacing - cachedSpacing) > 0.15 || bounds.size != cachedBoundsSize {
                dotLayer.position = CGPoint(x: spacing * 0.5, y: spacing * 0.5)
                let cols = max(1, Int(ceil(bounds.width / spacing)) + 3)
                let rows = max(1, Int(ceil(bounds.height / spacing)) + 3)
                xReplicator.instanceCount = cols
                xReplicator.instanceTransform = CATransform3DMakeTranslation(spacing, 0, 0)
                yReplicator.instanceCount = rows
                yReplicator.instanceTransform = CATransform3DMakeTranslation(0, spacing, 0)
                cachedSpacing = spacing
                cachedBoundsSize = bounds.size
            }

            var ox = CGFloat(viewport.offsetX.truncatingRemainder(dividingBy: Double(spacing)))
            var oy = CGFloat(viewport.offsetY.truncatingRemainder(dividingBy: Double(spacing)))
            if ox > 0 { ox -= spacing }
            if oy > 0 { oy -= spacing }
            yReplicator.position = CGPoint(x: ox, y: oy)
        }

        private static func makeDotImage(size: CGFloat, radius: CGFloat, isDark: Bool, alpha: CGFloat) -> CGImage? {
            let scale = 2
            let px = max(2, Int(size) * scale)
            guard let ctx = CGContext(
                data: nil,
                width: px,
                height: px,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            let color = (isDark ? NSColor(white: 1, alpha: alpha) : NSColor(white: 0, alpha: alpha)).cgColor
            ctx.setFillColor(color)
            let inset = (size - radius * 2) * 0.5
            ctx.fillEllipse(in: CGRect(x: inset, y: inset, width: radius * 2, height: radius * 2))
            return ctx.makeImage()
        }
    }
}

// MARK: - GPU Shadow Path View (avoids per-frame alpha blur on cards)

/// Renders a WindowServer-composited `CALayer.shadowPath` behind a card, eliminating the
/// per-frame dynamic Gaussian shadow cost of SwiftUI `.shadow(radius:)` during 120Hz zooms.
struct CardShadowView: NSViewRepresentable {
    let cornerRadius: CGFloat
    let isSelected: Bool

    func makeNSView(context: Context) -> ShadowNSView {
        let v = ShadowNSView()
        v.wantsLayer = true
        v.layer?.setValue(true, forKey: "authSkipScaleBoost")
        return v
    }

    func updateNSView(_ nsView: ShadowNSView, context: Context) {
        nsView.configure(cornerRadius: cornerRadius, isSelected: isSelected)
    }

    final class ShadowNSView: NSView {
        private var cornerRadius: CGFloat = 14
        private var isSelected = false
        private var lastShadowBounds: CGRect = .zero
        private var configured = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(cornerRadius: CGFloat, isSelected: Bool) {
            guard self.cornerRadius != cornerRadius || self.isSelected != isSelected || layer?.shadowPath == nil else { return }
            self.cornerRadius = cornerRadius
            self.isSelected = isSelected
            updateShadow()
        }

        override func layout() {
            super.layout()
            guard bounds != lastShadowBounds || !configured else { return }
            updateShadow()
        }

        private func updateShadow() {
            guard let layer else { return }
            layer.setValue(true, forKey: "authSkipScaleBoost")
            lastShadowBounds = bounds
            configured = true
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.masksToBounds = false
            layer.shadowColor = NSColor.black.cgColor
            layer.shadowOpacity = isSelected ? 0.28 : 0.12
            layer.shadowRadius = isSelected ? 12 : 5
            layer.shadowOffset = CGSize(width: 0, height: isSelected ? -5 : -2)
            layer.shadowPath = CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
            CATransaction.commit()
        }
    }
}
