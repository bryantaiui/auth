import AppKit
import CoreGraphics
import CoreText
import Foundation

/// Pure-Swift CoreText/CoreGraphics 2D TeX box-model typesetter backed by macOS's preinstalled
/// `STIXTwoMath` + `STIXTwoText` fonts. Produces crisp 2× Retina `NSImage`s with exact
/// `(width, ascent, descent)` baseline metrics for both display blocks and inline equations.
enum MathTypesetter {
    struct Box {
        let width: CGFloat
        let ascent: CGFloat
        let descent: CGFloat
        let draw: (CGContext, CGPoint) -> Void // origin = (left, baselineY) in CG y-up coordinates

        var totalHeight: CGFloat { ascent + descent }
        static let zero = Box(width: 0, ascent: 0, descent: 0) { _, _ in }
    }

    private static let relationChars: Set<String> = [
        "=", "≠", "<", ">", "≤", "≥", "≈", "≡", "∼", "≃", "≅", "∝",
        "∈", "∉", "⊂", "⊆", "⊃", "⊇", "→", "←", "↔", "⇒", "⇐", "⇔", "↦"
    ]
    private static let binaryOps: Set<String> = ["+", "−", "×", "·", "÷", "±", "∓", "∪", "∩", "⊕", "⊗", "∧", "∨"]
    private static let bigOpSet: Set<String> = ["∑", "∏", "∫", "∬", "∭", "∮", "⋃", "⋂", "⨁", "⨂", "⋁", "⋀"]

    // MARK: Entry Points

    static func render(tex: String, fontSize: CGFloat, display: Bool, isDark: Bool) -> MarkdownRenderCache.MathImageBox {
        let key = "\(display ? 1 : 0)|\(Int((fontSize * 10).rounded()))|\(isDark ? 1 : 0)|\(tex)"
        if let cached = MarkdownRenderCache.shared.cachedMath(key: key) { return cached }

        let ast = MathParser.parse(tex)
        let color = isDark ? NSColor(hex: 0xECEEF2) : NSColor(hex: 0x1D1E22)
        let box = layout(ast, size: fontSize, display: display, color: color)

        let padX: CGFloat = 1.5
        let padY: CGFloat = 1.5
        let w = max(2, ceil(box.width + padX * 2))
        let asc = max(1, box.ascent + padY)
        let desc = max(1, box.descent + padY)
        let h = max(2, ceil(asc + desc))

        let scale: CGFloat = 3.0
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(w * scale), pixelsHigh: Int(h * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )
        let image = NSImage(size: NSSize(width: w, height: h))
        if let rep, let ctx = NSGraphicsContext(bitmapImageRep: rep)?.cgContext {
            ctx.scaleBy(x: scale, y: scale)
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.setAllowsFontSmoothing(true)
            box.draw(ctx, CGPoint(x: padX, y: desc))
            image.addRepresentation(rep)
        }

        let result = MarkdownRenderCache.MathImageBox(image: image, size: NSSize(width: w, height: h), ascent: asc, descent: desc)
        MarkdownRenderCache.shared.storeMath(result, forKey: key)
        return result
    }

    // MARK: Font Resolution (STIX Two Math + STIX Two Text)

    private static let fontLock = NSLock()
    nonisolated(unsafe) private static var ctFontCache: [UInt64: CTFont] = [:]

    private static func ctFont(style: MathFontStyle, size: CGFloat, preferMath: Bool = false) -> CTFont {
        let styleTag: UInt64 = {
            if preferMath { return 10 }
            switch style {
            case .italic: return 1
            case .bold: return 2
            case .upright, .text: return 3
            }
        }()
        let key = (UInt64(bitPattern: Int64((size * 20).rounded())) << 8) | styleTag
        fontLock.lock()
        if let cached = ctFontCache[key] {
            fontLock.unlock()
            return cached
        }
        fontLock.unlock()

        let names: [String] = {
            if preferMath { return ["STIXTwoMath-Regular", "STIXGeneral", "TimesNewRomanPSMT"] }
            switch style {
            case .italic: return ["STIXTwoText-Italic", "STIXGeneralItalic", "TimesNewRomanPS-ItalicMT", "Georgia-Italic"]
            case .bold: return ["STIXTwoText-Bold", "STIXGeneralBold", "TimesNewRomanPS-BoldMT", "Georgia-Bold"]
            case .upright, .text: return ["STIXTwoText", "STIXGeneral", "TimesNewRomanPSMT", "Georgia"]
            }
        }()
        var resolved: CTFont?
        for name in names {
            let f = CTFontCreateWithName(name as CFString, size, nil)
            if (CTFontCopyPostScriptName(f) as String).lowercased().contains(name.split(separator: "-").first!.lowercased()) {
                resolved = f
                break
            }
        }
        let final = resolved ?? CTFontCreateWithName("STIXTwoMath-Regular" as CFString, size, nil)
        fontLock.lock()
        ctFontCache[key] = final
        fontLock.unlock()
        return final
    }

    // MARK: Box Model Layout

    static func layout(_ node: MathNode, size: CGFloat, display: Bool, color: NSColor) -> Box {
        let axis = size * 0.25
        switch node {
        case .empty:
            return .zero

        case .space(let em):
            return Box(width: max(0, em * size), ascent: 0, descent: 0) { _, _ in }

        case .symbol(let raw, let style):
            return layoutSymbol(raw, style: style, size: size, display: display, color: color)

        case .row(let nodes):
            return layoutRow(nodes, size: size, display: display, color: color)

        case .fraction(let num, let den, let barThickness):
            let childScale: CGFloat = display ? 0.88 : 0.78
            let childSize = max(8.0, size * childScale)
            let nb = layout(num, size: childSize, display: false, color: color)
            let db = layout(den, size: childSize, display: false, color: color)
            let gap = size * 0.14
            let thick = barThickness > 0 ? max(0.7, size * 0.055 * barThickness) : 0
            let hPad = size * 0.12
            let w = max(nb.width, db.width) + hPad * 2
            let asc = axis + thick / 2 + gap + nb.totalHeight
            let desc = max(0, (db.totalHeight + gap + thick / 2) - axis)
            return Box(width: w, ascent: asc, descent: desc) { ctx, origin in
                let centerX = origin.x + w / 2
                let barY = origin.y + axis
                nb.draw(ctx, CGPoint(x: centerX - nb.width / 2, y: barY + thick / 2 + gap + nb.descent))
                if thick > 0 {
                    ctx.saveGState()
                    ctx.setStrokeColor(color.cgColor)
                    ctx.setLineWidth(thick)
                    ctx.setLineCap(.round)
                    ctx.move(to: CGPoint(x: origin.x + hPad * 0.4, y: barY))
                    ctx.addLine(to: CGPoint(x: origin.x + w - hPad * 0.4, y: barY))
                    ctx.strokePath()
                    ctx.restoreGState()
                }
                db.draw(ctx, CGPoint(x: centerX - db.width / 2, y: barY - thick / 2 - gap - db.ascent))
            }

        case .script(let base, let sup, let sub, let limitsStyle):
            let bb = layout(base, size: size, display: display, color: color)
            let scriptSize = max(7.5, size * 0.68)
            let sb = sup.map { layout($0, size: scriptSize, display: false, color: color) }
            let ub = sub.map { layout($0, size: scriptSize, display: false, color: color) }

            if limitsStyle && display {
                let vGap = size * 0.11
                let maxW = max(bb.width, max(sb?.width ?? 0, ub?.width ?? 0))
                let asc = bb.ascent + (sb.map { vGap + $0.totalHeight } ?? 0)
                let desc = bb.descent + (ub.map { vGap + $0.totalHeight } ?? 0)
                return Box(width: maxW + size * 0.08, ascent: asc, descent: desc) { ctx, origin in
                    let midX = origin.x + maxW / 2
                    bb.draw(ctx, CGPoint(x: midX - bb.width / 2, y: origin.y))
                    if let sb {
                        sb.draw(ctx, CGPoint(x: midX - sb.width / 2, y: origin.y + bb.ascent + vGap + sb.descent))
                    }
                    if let ub {
                        ub.draw(ctx, CGPoint(x: midX - ub.width / 2, y: origin.y - bb.descent - vGap - ub.ascent))
                    }
                }
            }

            // Standard side superscript / subscript
            let xOff = bb.width + size * 0.04
            let supY = sb.map { max(bb.ascent * 0.56, axis + $0.descent + size * 0.06) } ?? 0
            let subY = ub.map { -max(bb.descent + size * 0.14, $0.ascent * 0.52) } ?? 0
            let scriptW = max(sb?.width ?? 0, ub?.width ?? 0)
            let asc = max(bb.ascent, sb.map { supY + $0.ascent } ?? 0)
            let desc = max(bb.descent, ub.map { -subY + $0.descent } ?? 0)
            return Box(width: xOff + scriptW + size * 0.04, ascent: asc, descent: desc) { ctx, origin in
                bb.draw(ctx, origin)
                if let sb { sb.draw(ctx, CGPoint(x: origin.x + xOff, y: origin.y + supY)) }
                if let ub { ub.draw(ctx, CGPoint(x: origin.x + xOff, y: origin.y + subY)) }
            }

        case .radical(let index, let radicand):
            let rb = layout(radicand, size: size, display: display, color: color)
            let indexSize = max(7.0, size * 0.56)
            let ib = index.map { layout($0, size: indexSize, display: false, color: color) }
            let barThick = max(0.8, size * 0.055)
            let topGap = size * 0.14
            let hookW = size * 0.52
            let indexShift = ib.map { max(0, $0.width - hookW * 0.35) } ?? 0
            let bodyStartX = indexShift + hookW
            let rightPad = size * 0.10
            let asc = max(rb.ascent + topGap + barThick, ib.map { (rb.ascent * 0.45) + $0.totalHeight } ?? 0)
            let desc = max(rb.descent, size * 0.16)
            return Box(width: bodyStartX + rb.width + rightPad, ascent: asc, descent: desc) { ctx, origin in
                if let ib {
                    ib.draw(ctx, CGPoint(x: origin.x + indexShift * 0.25,
                                         y: origin.y + rb.ascent * 0.45 + ib.descent))
                }
                rb.draw(ctx, CGPoint(x: origin.x + bodyStartX, y: origin.y))

                let topY = origin.y + rb.ascent + topGap
                let botY = origin.y - desc * 0.85
                let midY = origin.y + rb.ascent * 0.25
                ctx.saveGState()
                ctx.setStrokeColor(color.cgColor)
                ctx.setLineWidth(barThick)
                ctx.setLineJoin(.round)
                ctx.setLineCap(.round)
                ctx.move(to: CGPoint(x: origin.x + indexShift + hookW * 0.05, y: midY))
                ctx.addLine(to: CGPoint(x: origin.x + indexShift + hookW * 0.30, y: midY + size * 0.05))
                ctx.addLine(to: CGPoint(x: origin.x + indexShift + hookW * 0.58, y: botY))
                ctx.addLine(to: CGPoint(x: origin.x + bodyStartX - size * 0.04, y: topY))
                ctx.addLine(to: CGPoint(x: origin.x + bodyStartX + rb.width + rightPad * 0.6, y: topY))
                ctx.strokePath()
                ctx.restoreGState()
            }

        case .delimited(let left, let body, let right):
            let bb = layout(body, size: size, display: display, color: color)
            let tall = bb.totalHeight > size * 1.35
            if !tall {
                var nodes: [MathNode] = []
                if !left.isEmpty { nodes.append(.symbol(left, style: .upright)) }
                nodes.append(body)
                if !right.isEmpty { nodes.append(.symbol(right, style: .upright)) }
                return layoutRow(nodes, size: size, display: display, color: color)
            }
            let padV = size * 0.12
            let dAsc = bb.ascent + padV
            let dDesc = bb.descent + padV
            let lw = left.isEmpty ? 0 : delimiterWidth(left, size: size, height: dAsc + dDesc)
            let rw = right.isEmpty ? 0 : delimiterWidth(right, size: size, height: dAsc + dDesc)
            let gap = size * 0.08
            let bodyX = lw + (lw > 0 ? gap : 0)
            let totalW = bodyX + bb.width + (rw > 0 ? gap + rw : 0)
            return Box(width: totalW, ascent: dAsc, descent: dDesc) { ctx, origin in
                if !left.isEmpty {
                    drawStretchyDelimiter(left, ctx: ctx, rect: CGRect(x: origin.x, y: origin.y - dDesc, width: lw, height: dAsc + dDesc),
                                          size: size, color: color)
                }
                bb.draw(ctx, CGPoint(x: origin.x + bodyX, y: origin.y))
                if !right.isEmpty {
                    drawStretchyDelimiter(right, ctx: ctx, rect: CGRect(x: origin.x + bodyX + bb.width + gap, y: origin.y - dDesc,
                                                                        width: rw, height: dAsc + dDesc),
                                          size: size, color: color)
                }
            }

        case .matrix(let kind, let rows):
            let cellSize = kind == .aligned || kind == .gathered ? size : max(8.5, size * 0.90)
            let colCount = rows.map(\.count).max() ?? 1
            let laidOut: [[Box]] = rows.map { r in
                (0..<colCount).map { cIdx in
                    cIdx < r.count ? layout(r[cIdx], size: cellSize, display: display && (kind == .aligned || kind == .gathered), color: color) : .zero
                }
            }
            var colW = Array(repeating: CGFloat(0), count: colCount)
            for r in laidOut { for (cIdx, box) in r.enumerated() { colW[cIdx] = max(colW[cIdx], box.width) } }
            let colGap = kind == .aligned ? size * 0.25 : size * 0.55
            let rowGap = size * 0.28
            let rowAsc = laidOut.map { r in max(cellSize * 0.72, r.map(\.ascent).max() ?? cellSize * 0.72) }
            let rowDesc = laidOut.map { r in max(cellSize * 0.24, r.map(\.descent).max() ?? cellSize * 0.24) }
            let totalContentH = zip(rowAsc, rowDesc).reduce(0) { $0 + $1.0 + $1.1 } + CGFloat(max(0, rows.count - 1)) * rowGap
            let totalContentW = colW.reduce(0, +) + CGFloat(max(0, colCount - 1)) * colGap

            let (dl, dr) = kind.delimiters
            let lw = dl.isEmpty ? 0 : delimiterWidth(dl, size: size, height: totalContentH + size * 0.2)
            let rw = dr.isEmpty ? 0 : delimiterWidth(dr, size: size, height: totalContentH + size * 0.2)
            let padX: CGFloat = size * 0.14
            let contentX = lw + (lw > 0 ? padX : 0)
            let totalW = contentX + totalContentW + (rw > 0 ? padX + rw : 0)
            let mAsc = totalContentH / 2 + axis
            let mDesc = totalContentH - mAsc

            return Box(width: totalW, ascent: mAsc, descent: mDesc) { ctx, origin in
                if !dl.isEmpty {
                    drawStretchyDelimiter(dl, ctx: ctx, rect: CGRect(x: origin.x, y: origin.y - mDesc - size * 0.06,
                                                                      width: lw, height: totalContentH + size * 0.12),
                                          size: size, color: color)
                }
                var topY = origin.y + mAsc
                for rIdx in laidOut.indices {
                    let baselineY = topY - rowAsc[rIdx]
                    var x = origin.x + contentX
                    for cIdx in 0..<colCount {
                        let cell = laidOut[rIdx][cIdx]
                        let alignX: CGFloat
                        if kind == .aligned {
                            // Align `=` columns neatly: odd columns right-aligned, even columns left-aligned.
                            alignX = (cIdx % 2 == 0) ? (x + colW[cIdx] - cell.width) : x
                        } else if kind == .cases {
                            alignX = x
                        } else {
                            alignX = x + (colW[cIdx] - cell.width) / 2
                        }
                        cell.draw(ctx, CGPoint(x: alignX, y: baselineY))
                        x += colW[cIdx] + colGap
                    }
                    topY -= (rowAsc[rIdx] + rowDesc[rIdx] + rowGap)
                }
                if !dr.isEmpty {
                    drawStretchyDelimiter(dr, ctx: ctx, rect: CGRect(x: origin.x + contentX + totalContentW + padX,
                                                                      y: origin.y - mDesc - size * 0.06,
                                                                      width: rw, height: totalContentH + size * 0.12),
                                          size: size, color: color)
                }
            }

        case .accent(let kind, let body):
            let bb = layout(body, size: size, display: display, color: color)
            let strokeW = max(0.8, size * 0.06)
            let gap = size * 0.10
            let accentH: CGFloat = (kind == .hat || kind == .tilde || kind == .vec) ? size * 0.24 : (kind == .dot || kind == .ddot ? size * 0.18 : strokeW)
            let extraTop = kind == .underline ? 0 : (gap + accentH)
            let extraBot = kind == .underline ? (gap + strokeW) : 0
            return Box(width: bb.width, ascent: bb.ascent + extraTop, descent: bb.descent + extraBot) { ctx, origin in
                bb.draw(ctx, origin)
                let yTop = origin.y + bb.ascent + gap
                let yBot = origin.y - bb.descent - gap
                ctx.saveGState()
                ctx.setStrokeColor(color.cgColor)
                ctx.setFillColor(color.cgColor)
                ctx.setLineWidth(strokeW)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                switch kind {
                case .bar, .overline:
                    ctx.move(to: CGPoint(x: origin.x, y: yTop))
                    ctx.addLine(to: CGPoint(x: origin.x + bb.width, y: yTop))
                    ctx.strokePath()
                case .underline:
                    ctx.move(to: CGPoint(x: origin.x, y: yBot))
                    ctx.addLine(to: CGPoint(x: origin.x + bb.width, y: yBot))
                    ctx.strokePath()
                case .vec:
                    let y = yTop + size * 0.08
                    let x0 = origin.x + size * 0.04
                    let x1 = max(x0 + size * 0.25, origin.x + bb.width - size * 0.04)
                    ctx.move(to: CGPoint(x: x0, y: y))
                    ctx.addLine(to: CGPoint(x: x1, y: y))
                    ctx.move(to: CGPoint(x: x1 - size * 0.15, y: y + size * 0.11))
                    ctx.addLine(to: CGPoint(x: x1, y: y))
                    ctx.addLine(to: CGPoint(x: x1 - size * 0.15, y: y - size * 0.11))
                    ctx.strokePath()
                case .hat:
                    let y0 = yTop
                    let mid = origin.x + bb.width / 2
                    let span = max(size * 0.22, bb.width * 0.44)
                    ctx.move(to: CGPoint(x: mid - span, y: y0))
                    ctx.addLine(to: CGPoint(x: mid, y: y0 + size * 0.18))
                    ctx.addLine(to: CGPoint(x: mid + span, y: y0))
                    ctx.strokePath()
                case .tilde:
                    let y0 = yTop + size * 0.06
                    let span = max(size * 0.22, bb.width * 0.45)
                    let mid = origin.x + bb.width / 2
                    ctx.move(to: CGPoint(x: mid - span, y: y0))
                    ctx.addCurve(to: CGPoint(x: mid + span, y: y0),
                                 control1: CGPoint(x: mid - span * 0.35, y: y0 + size * 0.20),
                                 control2: CGPoint(x: mid + span * 0.35, y: y0 - size * 0.20))
                    ctx.strokePath()
                case .dot:
                    let r = max(1.0, size * 0.075)
                    ctx.fillEllipse(in: CGRect(x: origin.x + bb.width / 2 - r, y: yTop, width: r * 2, height: r * 2))
                case .ddot:
                    let r = max(0.9, size * 0.065)
                    let mid = origin.x + bb.width / 2
                    ctx.fillEllipse(in: CGRect(x: mid - r * 2.4, y: yTop, width: r * 2, height: r * 2))
                    ctx.fillEllipse(in: CGRect(x: mid + r * 0.4, y: yTop, width: r * 2, height: r * 2))
                }
                ctx.restoreGState()
            }
        }
    }

    // MARK: Symbol & Row helpers

    private static func layoutSymbol(_ raw: String, style: MathFontStyle, size: CGFloat, display: Bool, color: NSColor) -> Box {
        guard !raw.isEmpty else { return .zero }
        let isBigOp = bigOpSet.contains(raw)
        let effSize = (isBigOp && display) ? size * 1.48 : (isBigOp ? size * 1.15 : size)
        let preferMath = isBigOp || raw.unicodeScalars.contains { $0.value >= 0x2190 }
        let font = ctFont(style: style, size: effSize, preferMath: preferMath)
        let attr = NSAttributedString(string: raw, attributes: [.font: font, .foregroundColor: color])
        let line = CTLineCreateWithAttributedString(attr)
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let yShift: CGFloat = isBigOp ? ((size * 0.25) - (ascent - descent) / 2) : 0
        return Box(width: width, ascent: max(0, ascent + yShift), descent: max(0, descent - yShift)) { ctx, origin in
            ctx.saveGState()
            ctx.textPosition = CGPoint(x: origin.x, y: origin.y + yShift)
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }
    }

    private static func layoutRow(_ nodes: [MathNode], size: CGFloat, display: Bool, color: NSColor) -> Box {
        var boxes: [(node: MathNode, box: Box)] = []
        for n in nodes {
            let b = layout(n, size: size, display: display, color: color)
            if b.width > 0 || b.totalHeight > 0 { boxes.append((n, b)) }
        }
        guard !boxes.isEmpty else { return .zero }

        var positions: [CGFloat] = []
        var x: CGFloat = 0
        var asc: CGFloat = 0
        var desc: CGFloat = 0

        for idx in boxes.indices {
            let cur = boxes[idx]
            if idx > 0 {
                let prev = boxes[idx - 1].node
                x += interSpacing(prev: prev, cur: cur.node, size: size)
            }
            positions.append(x)
            x += cur.box.width
            asc = max(asc, cur.box.ascent)
            desc = max(desc, cur.box.descent)
        }
        return Box(width: x, ascent: asc, descent: desc) { ctx, origin in
            for (idx, item) in boxes.enumerated() {
                item.box.draw(ctx, CGPoint(x: origin.x + positions[idx], y: origin.y))
            }
        }
    }

    private static func interSpacing(prev: MathNode, cur: MathNode, size: CGFloat) -> CGFloat {
        if case .symbol(let s, _) = cur {
            if relationChars.contains(s) { return size * 0.24 }
            if binaryOps.contains(s) {
                if case .symbol(let p, _) = prev, relationChars.contains(p) || p == "(" || p == "[" || p == "{" {
                    return 0
                }
                return size * 0.18
            }
        }
        if case .symbol(let s, _) = prev {
            if relationChars.contains(s) { return size * 0.24 }
            if binaryOps.contains(s) { return size * 0.18 }
            if s == "," || s == ";" { return size * 0.14 }
            if bigOpSet.contains(s) { return size * 0.16 }
        }
        return size * 0.02
    }

    // MARK: Stretchy Vector Delimiters

    private static func delimiterWidth(_ delim: String, size: CGFloat, height: CGFloat) -> CGFloat {
        let extra = min(size * 0.35, height * 0.08)
        switch delim {
        case "{", "}": return size * 0.42 + extra * 0.4
        case "‖": return size * 0.36
        case "|": return size * 0.22
        case "⟨", "⟩": return size * 0.38 + extra * 0.4
        default: return size * 0.32 + extra * 0.35
        }
    }

    private static func drawStretchyDelimiter(_ delim: String, ctx: CGContext, rect: CGRect, size: CGFloat, color: NSColor) {
        let w = rect.width, h = rect.height
        let x0 = rect.minX, x1 = rect.maxX
        let y0 = rect.minY, y1 = rect.maxY, ym = rect.midY
        let lw = max(0.95, min(2.2, size * 0.068))

        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(lw)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch delim {
        case "(":
            ctx.move(to: CGPoint(x: x1 - w * 0.15, y: y1))
            ctx.addCurve(to: CGPoint(x: x1 - w * 0.15, y: y0),
                         control1: CGPoint(x: x0 + w * 0.05, y: y1 - h * 0.25),
                         control2: CGPoint(x: x0 + w * 0.05, y: y0 + h * 0.25))
        case ")":
            ctx.move(to: CGPoint(x: x0 + w * 0.15, y: y1))
            ctx.addCurve(to: CGPoint(x: x0 + w * 0.15, y: y0),
                         control1: CGPoint(x: x1 - w * 0.05, y: y1 - h * 0.25),
                         control2: CGPoint(x: x1 - w * 0.05, y: y0 + h * 0.25))
        case "[":
            let arm = min(w * 0.65, size * 0.35)
            ctx.move(to: CGPoint(x: x0 + w * 0.3 + arm, y: y1))
            ctx.addLine(to: CGPoint(x: x0 + w * 0.3, y: y1))
            ctx.addLine(to: CGPoint(x: x0 + w * 0.3, y: y0))
            ctx.addLine(to: CGPoint(x: x0 + w * 0.3 + arm, y: y0))
        case "]":
            let arm = min(w * 0.65, size * 0.35)
            ctx.move(to: CGPoint(x: x1 - w * 0.3 - arm, y: y1))
            ctx.addLine(to: CGPoint(x: x1 - w * 0.3, y: y1))
            ctx.addLine(to: CGPoint(x: x1 - w * 0.3, y: y0))
            ctx.addLine(to: CGPoint(x: x1 - w * 0.3 - arm, y: y0))
        case "{":
            let xm = rect.midX
            let r = min(size * 0.32, h * 0.15)
            ctx.move(to: CGPoint(x: x1 - w * 0.12, y: y1))
            ctx.addQuadCurve(to: CGPoint(x: xm, y: y1 - r), control: CGPoint(x: xm, y: y1))
            ctx.addLine(to: CGPoint(x: xm, y: ym + r))
            ctx.addQuadCurve(to: CGPoint(x: x0 + w * 0.10, y: ym), control: CGPoint(x: xm, y: ym))
            ctx.addQuadCurve(to: CGPoint(x: xm, y: ym - r), control: CGPoint(x: xm, y: ym))
            ctx.addLine(to: CGPoint(x: xm, y: y0 + r))
            ctx.addQuadCurve(to: CGPoint(x: x1 - w * 0.12, y: y0), control: CGPoint(x: xm, y: y0))
        case "}":
            let xm = rect.midX
            let r = min(size * 0.32, h * 0.15)
            ctx.move(to: CGPoint(x: x0 + w * 0.12, y: y1))
            ctx.addQuadCurve(to: CGPoint(x: xm, y: y1 - r), control: CGPoint(x: xm, y: y1))
            ctx.addLine(to: CGPoint(x: xm, y: ym + r))
            ctx.addQuadCurve(to: CGPoint(x: x1 - w * 0.10, y: ym), control: CGPoint(x: xm, y: ym))
            ctx.addQuadCurve(to: CGPoint(x: xm, y: ym - r), control: CGPoint(x: xm, y: ym))
            ctx.addLine(to: CGPoint(x: xm, y: y0 + r))
            ctx.addQuadCurve(to: CGPoint(x: x0 + w * 0.12, y: y0), control: CGPoint(x: xm, y: y0))
        case "|":
            ctx.move(to: CGPoint(x: rect.midX, y: y1))
            ctx.addLine(to: CGPoint(x: rect.midX, y: y0))
        case "‖":
            let d = max(2.2, lw * 1.9)
            ctx.move(to: CGPoint(x: rect.midX - d / 2, y: y1))
            ctx.addLine(to: CGPoint(x: rect.midX - d / 2, y: y0))
            ctx.move(to: CGPoint(x: rect.midX + d / 2, y: y1))
            ctx.addLine(to: CGPoint(x: rect.midX + d / 2, y: y0))
        case "⟨":
            ctx.move(to: CGPoint(x: x1 - w * 0.15, y: y1))
            ctx.addLine(to: CGPoint(x: x0 + w * 0.15, y: ym))
            ctx.addLine(to: CGPoint(x: x1 - w * 0.15, y: y0))
        case "⟩":
            ctx.move(to: CGPoint(x: x0 + w * 0.15, y: y1))
            ctx.addLine(to: CGPoint(x: x1 - w * 0.15, y: ym))
            ctx.addLine(to: CGPoint(x: x0 + w * 0.15, y: y0))
        default:
            ctx.move(to: CGPoint(x: rect.midX, y: y1))
            ctx.addLine(to: CGPoint(x: rect.midX, y: y0))
        }
        ctx.strokePath()
        ctx.restoreGState()
    }
}
