import AppKit
import Foundation

extension SelfTestRunner {
    static func runPhase3(_ t: Context) {
        t.begin("Phase 3 — incremental outward placement (15-node multi-branch tree)")
        var blocks: [BlockNode] = []
        var clock = Date(timeIntervalSince1970: 1_000)
        func add(parent: BlockNode?) -> BlockNode {
            clock = clock.addingTimeInterval(1)
            let pos = parent.map { TreeLayoutEngine.positionForNewChild(of: $0, in: blocks) }
                ?? TreeLayoutEngine.positionForNewRoot(in: blocks)
            var b = BlockNode(parentId: parent?.id, position: pos, agent: .antigravity, promptText: "n\(blocks.count)")
            b.createdAt = clock
            blocks.append(b)
            return b
        }
        let root = add(parent: nil)
        let a = add(parent: root), b = add(parent: root), c = add(parent: root)
        let a1 = add(parent: a); _ = add(parent: a)
        _ = add(parent: b); _ = add(parent: b); _ = add(parent: b)
        let c1 = add(parent: c)
        _ = add(parent: a1); _ = add(parent: a1)
        _ = add(parent: c1); _ = add(parent: root); _ = add(parent: c1)
        t.check(blocks.count == 15, "built 15 nodes")
        t.check(!TreeLayoutEngine.hasOverlaps(blocks), "zero overlapping card rects after incremental spawns")
        t.check(blocks.filter { $0.parentId == root.id }.allSatisfy { $0.position.x == root.position.x + Double(TreeLayoutEngine.strideX) },
                "children step right by strideX = \(Int(TreeLayoutEngine.strideX))")
        t.check(a.position.y == root.position.y, "first child aligns with parent row")
        t.check(b.position.y == root.position.y + Double(TreeLayoutEngine.strideY) && c.position.y == root.position.y - Double(TreeLayoutEngine.strideY),
                "siblings fan outward alternating below/above (±strideY)")

        t.begin("Phase 3 — manual drag preservation")
        var dragged = blocks
        // Drag a leaf card exactly onto the slot `a`'s next child would have used.
        let movedId = blocks.last!.id
        let moveTo = TreeLayoutEngine.positionForNewChild(of: a, in: blocks)
        if let i = dragged.firstIndex(where: { $0.id == movedId }) {
            dragged[i].position = moveTo
            dragged[i].isManuallyPositioned = true
        }
        let before = dragged
        for _ in 0..<4 {
            let parent = dragged.first { $0.id == a.id }!
            var n = BlockNode(parentId: parent.id, position: TreeLayoutEngine.positionForNewChild(of: parent, in: dragged),
                              agent: .claude, promptText: "x")
            n.createdAt = Date()
            dragged.append(n)
        }
        t.check(dragged.first { $0.id == movedId }?.position == moveTo, "manually positioned block never moves")
        t.check(zip(before, dragged).allSatisfy { $0.position == $1.position }, "no existing block moves on incremental spawn")
        t.check(!TreeLayoutEngine.hasOverlaps(dragged), "new children avoid the dragged card (collision check)")

        t.begin("Phase 3 — Tidy tree layout")
        var tidy = blocks
        var r2 = BlockNode(position: CanvasPoint(x: 5000, y: 5000), agent: .claude, promptText: "second root")
        r2.createdAt = clock.addingTimeInterval(100)
        tidy.append(r2)
        var r2c = BlockNode(parentId: r2.id, position: .zero, agent: .claude, promptText: "r2 child")
        r2c.createdAt = clock.addingTimeInterval(101)
        tidy.append(r2c)
        let layout = TreeLayoutEngine.tidyLayout(tidy)
        for i in tidy.indices { tidy[i].position = layout[tidy[i].id]!; tidy[i].isManuallyPositioned = false }
        t.check(layout.count == tidy.count, "every node placed")
        t.check(!TreeLayoutEngine.hasOverlaps(tidy), "tidy layout has zero overlaps")
        let doc = { () -> CanvasDocument in var d = CanvasDocument(); d.blocks = tidy; return d }()
        let depthOK = tidy.allSatisfy { CGFloat($0.position.x) == CGFloat(doc.lineage(of: $0.id).count - 1) * TreeLayoutEngine.strideX }
        t.check(depthOK, "x = depth × strideX for every node")
        let centered = tidy.allSatisfy { p in
            let kids = doc.children(of: p.id)
            guard let f = kids.first, let l = kids.last else { return true }
            let mid = (f.position.y + l.position.y) / 2
            return abs(mid - p.position.y) < 0.001
        }
        t.check(centered, "children stack vertically centered on their parent")
        let tree1Bottom = tidy.filter { doc.lineage(of: $0.id).first?.id == root.id }.map { $0.position.y + Double(TreeLayoutEngine.cardHeight) }.max()!
        let r2y = tidy.first { $0.id == r2.id }!.position.y
        let r2Top = tidy.filter { doc.lineage(of: $0.id).first?.id == r2.id }.map(\.position.y).min()!
        t.check(r2Top - tree1Bottom >= 48 * 2.5 - 0.001, "disconnected roots separated by ≥ verticalGap × 2.5")
        t.check(r2y > 0, "second root stacks below the first")

        t.begin("Phase 3 — viewport math (Fit All, zoom-at-cursor)")
        let size = CGSize(width: 1100, height: 760)
        let bounds = TreeLayoutEngine.boundingRect(tidy)!
        let fit = TreeLayoutEngine.fit(bounds, in: size)
        let allVisible = tidy.allSatisfy {
            let r = TreeLayoutEngine.screenRect($0, fit)
            return r.minX >= 79.9 && r.minY >= -0.1 && r.maxX <= size.width - 79.9 && r.maxY <= size.height + 0.1
        }
        t.check(allVisible && fit.scale <= 1.0 && fit.scale >= ViewportState.minScale, "Fit All shows every card (scale \(String(format: "%.2f", fit.scale)))")
        let small = TreeLayoutEngine.fit(TreeLayoutEngine.rect(root), in: size)
        t.check(small.scale == 1.0, "Fit All never magnifies a single card past 100%")
        var v = ViewportState(offsetX: 37, offsetY: -12, scale: 0.8)
        let anchor = CGPoint(x: 400, y: 300)
        let worldBefore = TreeLayoutEngine.screenToWorld(anchor, v)
        v = TreeLayoutEngine.zoom(v, to: 1.3, anchor: anchor)
        let worldAfter = TreeLayoutEngine.screenToWorld(anchor, v)
        t.check(abs(worldBefore.x - worldAfter.x) < 1e-9 && abs(worldBefore.y - worldAfter.y) < 1e-9,
                "pinch zoom keeps the world point under the cursor fixed")
        t.check(TreeLayoutEngine.zoom(v, to: 9, anchor: anchor).scale == 3.0 && TreeLayoutEngine.zoom(v, to: 0.01, anchor: anchor).scale == 0.10,
                "scale clamped to 0.10 … 3.00")

        t.begin("Phase 3 — variable-height cards")
        let tallHeights: [UUID: CGFloat] = [a.id: 520, b.id: 340]
        let tallTidy = TreeLayoutEngine.tidyLayout(blocks, heights: tallHeights)
        var tallBlocks = blocks
        for i in tallBlocks.indices { tallBlocks[i].position = tallTidy[tallBlocks[i].id]! }
        t.check(!TreeLayoutEngine.hasOverlaps(tallBlocks, heights: tallHeights),
                "tidyLayout has zero overlaps with tall full-answer cards")
        let tallRoot = tallBlocks.first { $0.id == a.id }!
        let tallChildPos = TreeLayoutEngine.positionForNewChild(of: tallRoot, in: tallBlocks, heights: tallHeights)
        let tallChild = BlockNode(parentId: tallRoot.id, position: tallChildPos, agent: .claude, promptText: "tall child")
        t.check(!TreeLayoutEngine.hasOverlaps(tallBlocks + [tallChild], heights: tallHeights),
                "positionForNewChild avoids overlaps with tall cards")

        t.begin("Phase A — variable-width cards (edge resize)")
        let gap = Double(TreeLayoutEngine.horizontalGap)
        var w0 = BlockNode(position: .zero, agent: .antigravity, promptText: "w")
        t.check(TreeLayoutEngine.width(for: w0) == 360, "default card width is 360")
        w0.customWidth = 10
        t.check(TreeLayoutEngine.width(for: w0) == TreeLayoutEngine.minCardWidth, "width clamps up to the minimum (160)")
        w0.customWidth = 5000
        t.check(TreeLayoutEngine.width(for: w0) == 5000, "width supports unlimited positive sizes (5000)")
        w0.customWidth = .infinity
        t.check(TreeLayoutEngine.width(for: w0) == 360, "non-finite width falls back to default")

        let right = TreeLayoutEngine.resized(originX: 100, originWidth: 360, deltaX: 100, scale: 0.5, leftEdge: false)
        t.check(right.width == 560 && right.x == 100, "right-edge drag: +100pt at 50% zoom → +200 world width, x fixed")
        let left = TreeLayoutEngine.resized(originX: 100, originWidth: 360, deltaX: -50, scale: 1, leftEdge: true)
        t.check(left.width == 410 && left.x == 50 && left.x + Double(left.width) == 460, "left-edge drag keeps the right edge anchored")
        let tooNarrow = TreeLayoutEngine.resized(originX: 0, originWidth: 360, deltaX: 400, scale: 1, leftEdge: true)
        t.check(tooNarrow.width == TreeLayoutEngine.minCardWidth && tooNarrow.x == Double(360 - TreeLayoutEngine.minCardWidth), "left-edge drag clamps at the minimum and stays anchored")
        t.check(TreeLayoutEngine.resized(originX: 0, originWidth: 360, deltaX: .nan, scale: .nan, leftEdge: false).width == 360,
                "NaN drag deltas are ignored")

        var wide = blocks
        let rootIdx = wide.firstIndex { $0.id == root.id }!
        wide[rootIdx].customWidth = 700
        let wideRoot = wide[rootIdx]
        let wideChildPos = TreeLayoutEngine.positionForNewChild(of: wideRoot, in: wide)
        t.check(wideChildPos.x == wideRoot.position.x + 700 + gap, "new child of a widened card starts past its real right edge")
        let screen = TreeLayoutEngine.screenRect(wideRoot, ViewportState(offsetX: 0, offsetY: 0, scale: 0.5))
        t.check(screen.width == 350, "screenRect uses the custom width × scale")

        // Mixed widths + heights: tidy must produce zero overlaps and x = parent.x + parentWidth + gap.
        var mixed = blocks
        let widths: [Double?] = [700, 280, nil, 840, 300, nil, 520, nil, 280, 600, nil, 840, 300, nil, 450]
        for i in mixed.indices { mixed[i].customWidth = widths[i % widths.count] }
        let mixedHeights: [UUID: CGFloat] = Dictionary(uniqueKeysWithValues: mixed.enumerated().map { ($1.id, CGFloat(180 + ($0 * 53) % 400)) })
        let mixedLayout = TreeLayoutEngine.tidyLayout(mixed, heights: mixedHeights)
        for i in mixed.indices { mixed[i].position = mixedLayout[mixed[i].id]! }
        t.check(!TreeLayoutEngine.hasOverlaps(mixed, heights: mixedHeights), "tidy: zero overlaps with mixed widths and heights")
        let mixedDoc = { () -> CanvasDocument in var d = CanvasDocument(); d.blocks = mixed; return d }()
        let edgeOK = mixed.allSatisfy { b in
            guard let p = mixedDoc.block(b.parentId) else { return b.position.x == 0 }
            return abs(b.position.x - (p.position.x + Double(TreeLayoutEngine.width(for: p)) + gap)) < 0.001
        }
        t.check(edgeOK, "tidy: every child's x = parent.x + parent width + horizontalGap")
        // Each new card (still at default height) must never overlap an existing card at its current height.
        var incremental: [BlockNode] = []
        var spawnOverlap = false
        for (i, b) in blocks.enumerated() {
            var n = b
            n.customWidth = widths[i % widths.count]
            if let p = incremental.first(where: { $0.id == b.parentId }) {
                n.position = TreeLayoutEngine.positionForNewChild(of: p, in: incremental, heights: mixedHeights,
                                                                  childWidth: TreeLayoutEngine.width(for: n))
            } else {
                n.position = TreeLayoutEngine.positionForNewRoot(in: incremental, heights: mixedHeights)
            }
            let newRect = TreeLayoutEngine.rect(n)
            if incremental.contains(where: { TreeLayoutEngine.rect($0, heights: mixedHeights).intersects(newRect) }) { spawnOverlap = true }
            incremental.append(n)
        }
        t.check(!spawnOverlap, "incremental spawns next to wide/tall cards never overlap existing cards")

        t.begin("Phase 4 — pinch-out resistance detent & PageMorph crash guard")
        let overshootCases: [(CGFloat, CGFloat, CGRect, CGRect)] = [
            (-0.08, -0.05, CGRect(x: 100, y: 100, width: 360, height: 180), CGRect(x: 0, y: 0, width: 1200, height: 800)),
            (0, 0, .zero, .zero),
            (.nan, .nan, .zero, CGRect(x: 0, y: 0, width: 1000, height: 700)),
            (1.15, -0.2, CGRect(x: 50, y: 50, width: 360, height: 420), CGRect(x: 0, y: 0, width: 1200, height: 800)),
        ]
        for (idx, tc) in overshootCases.enumerated() {
            let g = PageMorph.compute(progress: tc.0, charge: tc.1, from: tc.2, to: tc.3)
            let ok = g.contentScale.isFinite && g.contentScale > 0
                && g.chargeScale.isFinite && g.chargeScale > 0
                && g.rect.width.isFinite && g.rect.width > 0
                && g.rect.height.isFinite && g.rect.height > 0
                && g.radius.isFinite && g.radius >= 0
                && g.opacity.isFinite
            t.check(ok, "PageMorph.compute case \(idx + 1) produces finite positive transforms")
        }
        var d = PageExitDetent()
        _ = d.feed(magnification: 0, phase: .began)
        t.check(d.feed(magnification: -0.05, phase: .changed) == .charge(0), "deadzone: −0.05 builds no charge")
        t.check(d.feed(magnification: 0.5, phase: .changed) == .charge(0), "pinch-in is ignored in Page Mode")
        if case .charge(let c) = d.feed(magnification: -0.25, phase: .changed) {
            t.check(c > 0.4 && c < 0.6, "partial pinch-out charges the rubber band (\(String(format: "%.2f", c)))")
        } else { t.check(false, "partial pinch should charge") }
        t.check(d.feed(magnification: 0, phase: .ended) == .snapBack, "releasing below threshold snaps back (no exit)")
        _ = d.feed(magnification: 0, phase: .began)
        var outputs: [PageExitDetent.Output] = []
        for _ in 0..<12 { outputs.append(d.feed(magnification: -0.05, phase: .changed)) }
        t.check(outputs.filter { $0 == .commit }.count == 1, "sustained pinch-out commits exactly once at −0.42")
        t.check(d.feed(magnification: 0, phase: .ended) == PageExitDetent.Output.none, "no snap-back after a commit")

        t.begin("Phase 5 — workspace auto-approval policy")
        let ws = t.tempDirectory("ws")
        defer { try? FileManager.default.removeItem(at: ws) }
        let w = ws.path
        t.check(WorkspaceController.shouldAutoApprove(kind: "edit", locations: ["\(w)/src/a.swift"], workspace: w), "edit inside workspace → auto")
        t.check(WorkspaceController.shouldAutoApprove(kind: "edit", locations: ["src/new/file.txt"], workspace: w), "relative path resolves inside → auto")
        t.check(!WorkspaceController.shouldAutoApprove(kind: "edit", locations: ["\(w)/../escape.txt"], workspace: w), "`..` escape → ask")
        t.check(!WorkspaceController.shouldAutoApprove(kind: "edit", locations: ["/etc/hosts"], workspace: w), "outside path → ask")
        t.check(!WorkspaceController.shouldAutoApprove(kind: "edit", locations: ["\(w)x/a"], workspace: w), "sibling dir with same prefix → ask")
        t.check(!WorkspaceController.shouldAutoApprove(kind: "delete", locations: ["\(w)/a"], workspace: w), "delete always asks")
        t.check(WorkspaceController.shouldAutoApprove(kind: "read", locations: [], workspace: w), "read without locations → auto")
        t.check(!WorkspaceController.shouldAutoApprove(kind: "execute", locations: [], workspace: w), "execute without locations → ask")
        let viaPrivate = w.hasPrefix("/var/") ? "/private" + w : w
        t.check(WorkspaceController.shouldAutoApprove(kind: "edit", locations: ["\(viaPrivate)/b.txt"], workspace: w), "symlinked (/private) spelling still inside")

        t.begin("Phase 5 — tool call stream merging")
        var rec = ToolCallRecord(id: "c1", title: "Tool", kind: nil, status: "pending")
        WorkspaceController.merge(into: &rec, from: JSONValue.parse(Data(#"""
        {"sessionUpdate":"tool_call","toolCallId":"c1","title":"File hello.txt","kind":"edit","status":"in_progress","locations":[{"path":"/w/hello.txt"}]}
        """#.utf8))!)
        t.check(rec.title == "File hello.txt" && rec.kind == "edit" && rec.locations == ["/w/hello.txt"], "tool_call fields applied")
        WorkspaceController.merge(into: &rec, from: JSONValue.parse(Data(#"""
        {"sessionUpdate":"tool_call_update","toolCallId":"c1","status":"completed","content":[{"type":"diff","path":"/w/hello.txt","oldText":"a","newText":"hi"},{"type":"content","content":{"type":"text","text":"Wrote 2 bytes"}}]}
        """#.utf8))!)
        t.check(rec.status == "completed" && rec.diffs.count == 1 && rec.diffs[0].newText == "hi", "tool_call_update stores diff")
        t.check(rec.outputText == "Wrote 2 bytes" && rec.title == "File hello.txt", "content text extracted; nil fields don't clobber")
        WorkspaceController.merge(into: &rec, from: JSONValue.parse(Data(#"{"toolCallId":"c1","status":"completed"}"#.utf8))!)
        t.check(rec.diffs.count == 1 && rec.outputText == "Wrote 2 bytes", "updates without content keep existing content")
        let diffLines = DiffView.lines(old: "a\nb\nc", new: "a\nB\nc\nd", isNewFile: false)
        t.check(diffLines.map(\.kind) == [.context, .removed, .added, .context, .added], "unified line diff ordering")
    }
}
