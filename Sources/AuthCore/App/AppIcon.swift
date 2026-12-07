import AppKit

/// Programmatic vector app icon: a branching-canvas glyph on a dark squircle.
public enum AppIcon {
    /// Draws the icon into a CGContext of `size × size` pixels.
    static func draw(in ctx: CGContext, size: CGFloat) {
        let s = size
        ctx.saveGState()
        ctx.clear(CGRect(x: 0, y: 0, width: s, height: s))

        // macOS Big Sur+ icon grid: 824/1024 body with 100px margin.
        let inset = s * 100 / 1024
        let body = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
        let radius = body.width * 0.225
        let squircle = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)

        // Drop shadow
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03,
                      color: CGColor(gray: 0, alpha: 0.35))
        ctx.addPath(squircle)
        ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.085, blue: 0.10, alpha: 1))
        ctx.fillPath()
        ctx.restoreGState()

        // Background gradient
        ctx.saveGState()
        ctx.addPath(squircle)
        ctx.clip()
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let bg = CGGradient(colorsSpace: space, colors: [
            CGColor(srgbRed: 0.16, green: 0.17, blue: 0.22, alpha: 1),
            CGColor(srgbRed: 0.075, green: 0.08, blue: 0.10, alpha: 1),
        ] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(bg, start: CGPoint(x: body.midX, y: body.maxY),
                               end: CGPoint(x: body.midX, y: body.minY), options: [])

        // Subtle dot grid
        let step = body.width / 12
        ctx.setFillColor(CGColor(gray: 1, alpha: 0.07))
        var gy = body.minY + step / 2
        while gy < body.maxY {
            var gx = body.minX + step / 2
            while gx < body.maxX {
                let r = max(0.6, s * 0.0045)
                ctx.fillEllipse(in: CGRect(x: gx - r, y: gy - r, width: r * 2, height: r * 2))
                gx += step
            }
            gy += step
        }

        // Branch glyph: one root card → three child cards with Bézier connectors.
        let indigo = CGColor(srgbRed: 0.55, green: 0.61, blue: 1.0, alpha: 1)
        let amber = CGColor(srgbRed: 0.88, green: 0.58, blue: 0.42, alpha: 1)
        let cardFill = CGColor(srgbRed: 0.93, green: 0.94, blue: 0.97, alpha: 1)

        let cw = body.width * 0.24, ch = body.width * 0.15
        let root = CGRect(x: body.minX + body.width * 0.12, y: body.midY - ch / 2, width: cw, height: ch)
        let childX = body.minX + body.width * 0.64
        let children = [
            CGRect(x: childX, y: body.midY + body.width * 0.20 - ch / 2, width: cw, height: ch),
            CGRect(x: childX, y: body.midY - ch / 2, width: cw, height: ch),
            CGRect(x: childX, y: body.midY - body.width * 0.20 - ch / 2, width: cw, height: ch),
        ]

        ctx.setLineCap(.round)
        ctx.setLineWidth(max(1, s * 0.014))
        for (i, c) in children.enumerated() {
            let start = CGPoint(x: root.maxX, y: root.midY)
            let end = CGPoint(x: c.minX, y: c.midY)
            let dx = (end.x - start.x) * 0.5
            ctx.setStrokeColor(i == 1 ? indigo : CGColor(gray: 1, alpha: 0.35))
            ctx.move(to: start)
            ctx.addCurve(to: end, control1: CGPoint(x: start.x + dx, y: start.y),
                         control2: CGPoint(x: end.x - dx, y: end.y))
            ctx.strokePath()
        }

        func card(_ r: CGRect, accent: CGColor, alpha: CGFloat) {
            let path = CGPath(roundedRect: r, cornerWidth: r.height * 0.22, cornerHeight: r.height * 0.22, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor(cardFill.copy(alpha: alpha)!)
            ctx.fillPath()
            // accent dot + text lines
            let d = r.height * 0.22
            ctx.setFillColor(accent)
            ctx.fillEllipse(in: CGRect(x: r.minX + r.height * 0.18, y: r.maxY - r.height * 0.18 - d, width: d, height: d))
            ctx.setFillColor(CGColor(gray: 0.35, alpha: alpha))
            let lh = max(0.8, r.height * 0.09)
            for (j, w) in [0.62, 0.78].enumerated() {
                let ly = r.minY + r.height * (0.26 + CGFloat(j) * 0.2)
                ctx.fill(CGRect(x: r.minX + r.height * 0.18, y: ly, width: r.width * CGFloat(w) - r.height * 0.18, height: lh))
            }
        }
        card(root, accent: indigo, alpha: 1)
        card(children[0], accent: amber, alpha: 0.72)
        card(children[1], accent: indigo, alpha: 1)
        card(children[2], accent: amber, alpha: 0.72)

        // Inner highlight
        ctx.addPath(squircle)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.10))
        ctx.setLineWidth(max(1, s * 0.004))
        ctx.strokePath()
        ctx.restoreGState()
        ctx.restoreGState()
    }

    static func pngData(size: Int) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let gctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        draw(in: gctx.cgContext, size: CGFloat(size))
        gctx.flushGraphics()
        return rep.representation(using: .png, properties: [:])
    }

    /// Writes a complete `.iconset` directory for `iconutil`.
    public static func writeIconset(to directory: String) throws {
        let dir = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for base in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let px = base * scale
                let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
                guard let data = pngData(size: px) else {
                    throw NSError(domain: "AppIcon", code: 1, userInfo: [NSLocalizedDescriptionKey: "render failed \(px)"])
                }
                try data.write(to: dir.appendingPathComponent(name))
            }
        }
    }

    /// In-process icon (used for the Dock when running unbundled).
    static func image(size: Int = 512) -> NSImage? {
        guard let data = pngData(size: size) else { return nil }
        return NSImage(data: data)
    }
}
