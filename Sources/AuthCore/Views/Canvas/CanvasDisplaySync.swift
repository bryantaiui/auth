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

// MARK: - GPU-Tiled Zero-CPU DotGrid (replaces 4,000-ellipse Canvas loop)

/// Draws the dot grid using a single cached 1-dot pattern tile shifted by `patternPhase`.
/// Rebuilds the tiny Retina tile only when dot spacing or Dark/Light appearance changes.
struct DotGridLayer: NSViewRepresentable {
    let viewport: ViewportState

    func makeNSView(context: Context) -> DotGridNSView { DotGridNSView() }

    func updateNSView(_ nsView: DotGridNSView, context: Context) {
        nsView.update(viewport: viewport)
    }

    final class DotGridNSView: NSView {
        private var cachedSpacing: CGFloat = -1
        private var cachedRadius: CGFloat = -1
        private var cachedAlpha: CGFloat = -1
        private var cachedIsDark: Bool?
        private var patternColor: NSColor?
        private var viewport = ViewportState()

        override var isOpaque: Bool { false }
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func update(viewport: ViewportState) {
            let changed = self.viewport.offsetX != viewport.offsetX
                || self.viewport.offsetY != viewport.offsetY
                || abs(self.viewport.scale - viewport.scale) > 0.0001
            self.viewport = viewport
            if changed { needsDisplay = true }
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            patternColor = nil
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            let s = viewport.scale.isFinite ? viewport.scale : 1.0
            let fade = s >= 0.45 ? 1.0 : max(0, (s - 0.15) / 0.30)
            guard fade > 0.01 else { return }

            var spacing = CGFloat(24 * s)
            while spacing < 12 { spacing *= 2 }
            let r = max(0.8, 1.15 * min(1.3, CGFloat(s)))
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let alpha = CGFloat(fade * 0.065)

            if patternColor == nil
                || abs(spacing - cachedSpacing) > 0.25
                || abs(r - cachedRadius) > 0.12
                || abs(alpha - cachedAlpha) > 0.01
                || cachedIsDark != isDark {
                patternColor = makeTileColor(spacing: spacing, radius: r, isDark: isDark, alpha: alpha)
                cachedSpacing = spacing
                cachedRadius = r
                cachedAlpha = alpha
                cachedIsDark = isDark
            }
            guard let patternColor, let ctx = NSGraphicsContext.current?.cgContext else { return }
            let ox = CGFloat(viewport.offsetX.truncatingRemainder(dividingBy: Double(spacing)))
            let oy = CGFloat(viewport.offsetY.truncatingRemainder(dividingBy: Double(spacing)))
            ctx.saveGState()
            ctx.setPatternPhase(CGSize(width: ox, height: bounds.height - oy))
            patternColor.setFill()
            ctx.fill(dirtyRect)
            ctx.restoreGState()
        }

        private func makeTileColor(spacing: CGFloat, radius: CGFloat, isDark: Bool, alpha: CGFloat) -> NSColor {
            // Quantize tile pixel dimensions slightly so subtle zooms don't churn pattern allocations.
            let tileSide = max(8, spacing)
            let img = NSImage(size: NSSize(width: tileSide, height: tileSide), flipped: false) { _ in
                let c = isDark ? NSColor(white: 1, alpha: alpha) : NSColor(white: 0, alpha: alpha)
                c.setFill()
                let dotRect = NSRect(x: tileSide / 2 - radius, y: tileSide / 2 - radius,
                                     width: radius * 2, height: radius * 2)
                NSBezierPath(ovalIn: dotRect).fill()
                return true
            }
            return NSColor(patternImage: img)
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
        return v
    }

    func updateNSView(_ nsView: ShadowNSView, context: Context) {
        nsView.configure(cornerRadius: cornerRadius, isSelected: isSelected)
    }

    final class ShadowNSView: NSView {
        private var cornerRadius: CGFloat = 14
        private var isSelected = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(cornerRadius: CGFloat, isSelected: Bool) {
            guard self.cornerRadius != cornerRadius || self.isSelected != isSelected || layer?.shadowPath == nil else { return }
            self.cornerRadius = cornerRadius
            self.isSelected = isSelected
            updateShadow()
        }

        override func layout() {
            super.layout()
            updateShadow()
        }

        private func updateShadow() {
            guard let layer else { return }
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
