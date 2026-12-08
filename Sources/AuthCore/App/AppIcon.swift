import AppKit

/// Programmatic vector & asset app icon: folded crimson-ribbon "A" on a crisp white squircle.
public enum AppIcon {
    static func logoAssetURL() -> URL? {
        if let url = Bundle.main.url(forResource: "auth-logo", withExtension: "jpg") {
            return url
        }
        let cwdURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Assets/auth-logo.jpg")
        if FileManager.default.fileExists(atPath: cwdURL.path) {
            return cwdURL
        }
        return nil
    }

    static func loadLogoCGImage() -> CGImage? {
        guard let url = logoAssetURL(),
              let data = try? Data(contentsOf: url),
              let rep = NSBitmapImageRep(data: data) else { return nil }
        return rep.cgImage
    }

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
                      color: CGColor(gray: 0, alpha: 0.30))
        ctx.addPath(squircle)
        ctx.setFillColor(CGColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1))
        ctx.fillPath()
        ctx.restoreGState()

        // Clipped squircle body
        ctx.saveGState()
        ctx.addPath(squircle)
        ctx.clip()

        if let cgImage = loadLogoCGImage() {
            // Trim the source JPEG's dark outer frame & rounded corners cleanly inside the squircle.
            let cropRect = body.insetBy(dx: -body.width * 0.048, dy: -body.height * 0.048)
            ctx.interpolationQuality = .high
            ctx.draw(cgImage, in: cropRect)
        } else {
            drawFallbackRibbonLogo(in: ctx, body: body, size: s)
        }

        // Subtle inner highlight
        ctx.addPath(squircle)
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.08))
        ctx.setLineWidth(max(1, s * 0.004))
        ctx.strokePath()
        ctx.restoreGState()
        ctx.restoreGState()
    }

    private static func drawFallbackRibbonLogo(in ctx: CGContext, body: CGRect, size s: CGFloat) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let bg = CGGradient(colorsSpace: space, colors: [
            CGColor(srgbRed: 0.98, green: 0.98, blue: 0.99, alpha: 1),
            CGColor(srgbRed: 0.92, green: 0.92, blue: 0.94, alpha: 1),
        ] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(bg, start: CGPoint(x: body.midX, y: body.maxY),
                               end: CGPoint(x: body.midX, y: body.minY), options: [])

        // Folded crimson ribbon "A" silhouette.
        let crimson = CGColor(srgbRed: 0.85, green: 0.14, blue: 0.14, alpha: 1)
        let darkCrimson = CGColor(srgbRed: 0.64, green: 0.09, blue: 0.09, alpha: 1)

        func pt(_ nx: CGFloat, _ ny: CGFloat) -> CGPoint {
            CGPoint(x: body.minX + body.width * nx, y: body.minY + body.height * ny)
        }

        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let ribbonWidth = body.width * 0.13

        // Main A legs
        let legs = CGMutablePath()
        legs.move(to: pt(0.22, 0.22))
        legs.addLine(to: pt(0.45, 0.80))
        legs.addQuadCurve(to: pt(0.55, 0.80), control: pt(0.50, 0.84))
        legs.addLine(to: pt(0.78, 0.22))
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.02, color: CGColor(gray: 0, alpha: 0.22))
        ctx.setStrokeColor(crimson)
        ctx.setLineWidth(ribbonWidth)
        ctx.addPath(legs)
        ctx.strokePath()
        ctx.restoreGState()

        // Crossed loop ribbon
        let loop = CGMutablePath()
        loop.move(to: pt(0.20, 0.24))
        loop.addCurve(to: pt(0.84, 0.44), control1: pt(0.36, 0.20), control2: pt(0.74, 0.30))
        loop.addCurve(to: pt(0.50, 0.56), control1: pt(0.90, 0.54), control2: pt(0.68, 0.60))
        loop.addCurve(to: pt(0.16, 0.44), control1: pt(0.32, 0.52), control2: pt(0.10, 0.54))
        loop.addCurve(to: pt(0.80, 0.24), control1: pt(0.24, 0.30), control2: pt(0.64, 0.20))

        ctx.saveGState()
        ctx.setStrokeColor(darkCrimson)
        ctx.setLineWidth(ribbonWidth * 0.92)
        ctx.addPath(loop)
        ctx.strokePath()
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
