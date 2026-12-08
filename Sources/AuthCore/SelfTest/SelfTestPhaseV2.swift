import AppKit
import Foundation

/// `Auth --self-test v2`: V2 upgrade gates (resize, culling, hit clip, full-canvas context, isolation,
/// pin/archive, export, fork, Data panel, preference migration, multi-session).
extension SelfTestRunner {
    static func runPhaseV2(_ t: Context) {
        v2Resize(t)
        v2Culling(t)
        v2HitClip(t)
        v2Context(t)
        v2Persistence(t)
        v2ExportFork(t)
        v2Sniffer(t)
        v2DataItems(t)
        v2Preferences(t)
        v2Sessions(t)
    }

    private static func onMain(_ body: @MainActor () -> Void) {
        DispatchQueue.main.sync { MainActor.assumeIsolated { body() } }
    }

    private static func completedBlock(_ prompt: String, _ answer: String, parent: UUID? = nil, at t: TimeInterval = 0,
                                       agent: AgentProvider = .antigravity) -> BlockNode {
        var b = BlockNode(parentId: parent, position: CanvasPoint(x: 0, y: 0), agent: agent, promptText: prompt)
        b.responseMarkdown = answer
        b.status = .completed
        b.createdAt = Date(timeIntervalSince1970: 1_700_000_000 + t)
        return b
    }

    // MARK: 1a — 2D resize & custom height

    static func v2Resize(_ t: Context) {
        t.begin("V2 · 2D card resize (8 edges) + customHeight")
        typealias E = TreeLayoutEngine.ResizeEdge
        let o = CanvasPoint(x: 100, y: 200)
        let size = CGSize(width: 400, height: 300)
        let d = CGSize(width: 50, height: 40)
        func r(_ e: E, _ delta: CGSize = d, scale: Double = 1) -> (size: CGSize, origin: CanvasPoint) {
            TreeLayoutEngine.resized2D(origin: o, originSize: size, delta: delta, scale: scale, edges: e)
        }
        t.check(r(.right).size == CGSize(width: 450, height: 300) && r(.right).origin == o, "right: width grows, origin fixed")
        t.check(r(.left).size.width == 350 && r(.left).origin.x == 150 && r(.left).origin.y == 200, "left: right edge anchored")
        t.check(r(.bottom).size == CGSize(width: 400, height: 340) && r(.bottom).origin == o, "bottom: height grows, origin fixed")
        t.check(r(.top).size.height == 260 && r(.top).origin.y == 240 && r(.top).origin.x == 100, "top: bottom edge anchored")
        t.check(r(.bottomRight).size == CGSize(width: 450, height: 340) && r(.bottomRight).origin == o, "bottom-right corner resizes both")
        let tl = r(.topLeft)
        t.check(tl.size == CGSize(width: 350, height: 260) && tl.origin == CanvasPoint(x: 150, y: 240), "top-left corner anchors bottom-right")
        let tr = r(.topRight)
        t.check(tr.size == CGSize(width: 450, height: 260) && tr.origin == CanvasPoint(x: 100, y: 240), "top-right corner")
        let bl = r(.bottomLeft)
        t.check(bl.size == CGSize(width: 350, height: 340) && bl.origin == CanvasPoint(x: 150, y: 200), "bottom-left corner")
        t.check(r(.right, d, scale: 2).size.width == 425, "screen delta is divided by canvas scale")
        let tiny = r(.bottomRight, CGSize(width: -5000, height: -5000))
        t.check(tiny.size == CGSize(width: TreeLayoutEngine.minCardWidth, height: TreeLayoutEngine.minCardHeight), "clamps to the minimum size")
        let huge = r(.bottomRight, CGSize(width: 9000, height: 9000))
        t.check(huge.size == CGSize(width: 9400, height: 9300), "width and height expand without artificial upper caps")
        let shrinkLeft = r(.left, CGSize(width: 5000, height: 0))
        t.check(shrinkLeft.origin.x == o.x + Double(size.width - TreeLayoutEngine.minCardWidth), "clamped left drag keeps the right edge anchored")
        let nan = r(.bottomRight, CGSize(width: CGFloat.nan, height: .infinity))
        t.check(nan.size.width.isFinite && nan.size.height.isFinite && nan.origin.x.isFinite, "NaN/inf deltas stay finite")

        // customHeight decode + layout height
        let dec = CanvasStore.makeDecoder()
        let base = #"{"id":"\#(UUID().uuidString)","position":{"x":0,"y":0},"agent":"claude","promptText":"p""#
        let legacy = try? dec.decode(BlockNode.self, from: Data((base + "}").utf8))
        t.check(legacy != nil && legacy?.customHeight == nil, "V1 block (no customHeight) decodes with nil height")
        let withH = try? dec.decode(BlockNode.self, from: Data((base + #","customHeight":520}"#).utf8))
        t.check(withH?.customHeight == 520, "customHeight decodes")
        let bad = try? dec.decode(BlockNode.self, from: Data((base + #","customHeight":"tall"}"#).utf8))
        t.check(bad != nil && bad?.customHeight == nil, "malformed customHeight decodes to nil (tolerant)")
        if var b = withH {
            t.check(TreeLayoutEngine.height(for: b, heights: [b.id: 900]) == 520, "custom height wins over the measured height")
            b.customHeight = 4_800
            t.check(TreeLayoutEngine.height(for: b, heights: [:]) == 4_800, "custom height supports unlimited positive sizes")
            b.customHeight = nil
            t.check(TreeLayoutEngine.height(for: b, heights: [b.id: 2200]) == 2200, "auto height uses the full measured height (no viewport cap)")
        }
    }

    // MARK: Bug 2c/2h — culling safety

    static func v2Culling(_ t: Context) {
        t.begin("V2 · viewport culling never drops selected / active / dragged cards")
        onMain {
            var far = completedBlock("far", "x")
            far.position = CanvasPoint(x: 20_000, y: 20_000)
            var selected = completedBlock("selected", "x")
            selected.position = CanvasPoint(x: -30_000, y: 0)
            var streaming = completedBlock("streaming", "")
            streaming.position = CanvasPoint(x: 0, y: 40_000)
            streaming.status = .streaming
            var dragged = completedBlock("dragged", "x")
            dragged.position = CanvasPoint(x: 50_000, y: 50_000)
            var nearEdge = completedBlock("near", "x")
            nearEdge.position = CanvasPoint(x: 1000 + 500, y: 0) // 500pt beyond a 1000pt-wide viewport
            var tall = completedBlock("tall", "x")
            tall.position = CanvasPoint(x: 0, y: -2_400) // top far above, bottom inside when measured tall
            let blocks = [far, selected, streaming, dragged, nearEdge, tall]
            let v = ViewportState()
            let visible = InfiniteCanvasView.visibleBlocks(blocks, size: CGSize(width: 1000, height: 700), viewport: v,
                                                           heights: [tall.id: 2_600], pinned: [selected.id, dragged.id])
            let ids = Set(visible.map(\.id))
            t.check(!ids.contains(far.id), "far-away idle card is culled")
            t.check(ids.contains(selected.id), "selected card is never culled")
            t.check(ids.contains(streaming.id), "streaming card is never culled")
            t.check(ids.contains(dragged.id), "dragged/resized card is never culled")
            t.check(ids.contains(nearEdge.id), "card within the 600pt margin is kept")
            t.check(ids.contains(tall.id), "tall card is kept using its true measured height")
            var zoomed = v
            zoomed.scale = 0.1
            let wide = InfiniteCanvasView.visibleBlocks(blocks, size: CGSize(width: 1000, height: 700), viewport: zoomed,
                                                        heights: [:], pinned: [])
            t.check(wide.count >= 2, "zoomed-out margin scales with 1/scale")
        }
    }

    // MARK: Bug 2f — hit clip

    static func v2HitClip(_ t: Context) {
        t.begin("V2 · HitClippedView rejects out-of-bounds hits")
        onMain {
            let bounds = NSRect(x: 0, y: 0, width: 400, height: 300)
            t.check(HitClippedHostingView<EmptyViewWrapper>.accepts(NSPoint(x: 10, y: 10), in: bounds), "inside point accepted")
            t.check(!HitClippedHostingView<EmptyViewWrapper>.accepts(NSPoint(x: 10, y: -5), in: bounds), "point above the canvas rejected")
            t.check(!HitClippedHostingView<EmptyViewWrapper>.accepts(NSPoint(x: 401, y: 10), in: bounds), "point right of the canvas rejected")
            let container = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 600))
            let host = HitClippedHostingView(rootView: EmptyViewWrapper())
            host.frame = NSRect(x: 100, y: 100, width: 200, height: 200)
            container.addSubview(host)
            t.check(host.hitTest(NSPoint(x: 50, y: 50)) == nil, "hosting view returns nil for a point outside its frame")
        }
    }

    // MARK: Phase 2 — full-canvas context

    static func v2Context(_ t: Context) {
        t.begin("V2 · full-canvas context, deltas, isolation, budget")
        var a = CanvasDocument(title: "Canvas A")
        let a1 = completedBlock("Explain Riemann sums", "ALPHA-ANSWER about rectangles", at: 1)
        let a2 = completedBlock("What is a derivative?", "BETA-ANSWER about slopes", at: 2)
        a.blocks = [a1, a2]
        var newRoot = BlockNode(position: CanvasPoint(x: 0, y: 0), agent: .claude, promptText: "Summarize this canvas")
        newRoot.createdAt = Date(timeIntervalSince1970: 1_700_000_100)
        newRoot.status = .streaming
        a.blocks.append(newRoot)
        let r = CanvasContextBuilder.buildPrompt(doc: a, blockId: newRoot.id, reusingSession: nil)
        t.check(r.text.contains("<canvas_context canvas_title=\"Canvas A\""), "new root prompt gets a <canvas_context> envelope")
        t.check(r.text.contains("ALPHA-ANSWER") && r.text.contains("BETA-ANSWER"), "new root sees earlier cards on the same canvas")
        t.check(r.text.contains("<other_canvas_cards>") && r.text.hasSuffix("<user_prompt>\nSummarize this canvas\n</user_prompt>"),
                "cards section + user prompt last")
        t.check(r.snapshot.canvasId == a.id && r.snapshot.seenBlockIds == [a1.id, a2.id], "snapshot records the cards sent")

        // Reply with lineage
        var reply = BlockNode(parentId: a1.id, position: CanvasPoint(x: 0, y: 0), agent: .claude, promptText: "Go deeper")
        reply.createdAt = Date(timeIntervalSince1970: 1_700_000_200)
        var a2doc = a
        a2doc.blocks.append(reply)
        let rl = CanvasContextBuilder.buildPrompt(doc: a2doc, blockId: reply.id, reusingSession: nil)
        t.check(rl.text.contains("<active_branch_lineage>") && rl.text.contains("<turn index=\"1\""), "reply includes the active branch lineage")
        let othersPart = rl.text.components(separatedBy: "<active_branch_lineage>").first ?? ""
        t.check(othersPart.contains("BETA-ANSWER") && !othersPart.contains("ALPHA-ANSWER"),
                "lineage cards are not duplicated in <other_canvas_cards>")

        // Warm session delta
        let known = SessionContextSnapshot(canvasId: a.id, seenBlockIds: [a1.id, a2.id], dataSignature: "")
        var follow = BlockNode(parentId: a1.id, position: CanvasPoint(x: 0, y: 0), agent: .antigravity, promptText: "And then?")
        follow.createdAt = Date(timeIntervalSince1970: 1_700_000_300)
        var b = a
        b.blocks.append(follow)
        let clean = CanvasContextBuilder.buildPrompt(doc: b, blockId: follow.id, reusingSession: known)
        t.check(clean.text == "And then?", "warm session with nothing new sends the bare prompt (zero extra tokens)")
        let a3 = completedBlock("Integration by parts", "GAMMA-ANSWER", at: 3)
        b.blocks.append(a3)
        let delta = CanvasContextBuilder.buildPrompt(doc: b, blockId: follow.id, reusingSession: known)
        t.check(delta.text.hasPrefix("<canvas_update"), "warm session gets a <canvas_update> delta")
        t.check(delta.text.contains("GAMMA-ANSWER") && !delta.text.contains("ALPHA-ANSWER") && !delta.text.contains("BETA-ANSWER"),
                "delta contains only the newly added card")
        t.check(delta.snapshot.seenBlockIds.contains(a3.id), "snapshot updated with the new card")
        var withData = b
        withData.dataItems = [CanvasDataItem(displayName: "sales.csv", path: "/tmp/sales.csv", byteSize: 1_240_000,
                                             schemaSummary: "CSV · 4 cols: date, region, revenue, units")]
        let dataDelta = CanvasContextBuilder.buildPrompt(doc: withData, blockId: follow.id, reusingSession: delta.snapshot)
        t.check(dataDelta.text.contains("<canvas_update") && dataDelta.text.contains("<canvas_data>") && !dataDelta.text.contains("GAMMA-ANSWER"),
                "data change alone triggers a data-only delta")

        // <canvas_data> injection
        var dataDoc = CanvasDocument(title: "Data canvas")
        dataDoc.dataItems = [
            CanvasDataItem(displayName: "sales.csv", path: "/Users/x/sales_2026.csv", byteSize: 1_240_000_000,
                           schemaSummary: "CSV · 4 cols: date, region, revenue, units"),
            CanvasDataItem(displayName: "secret.csv", path: "/Users/x/hidden.csv", includeInContext: false),
        ]
        let q = BlockNode(position: CanvasPoint(x: 0, y: 0), agent: .claude, promptText: "Analyze sales")
        dataDoc.blocks = [q]
        let dr = CanvasContextBuilder.buildPrompt(doc: dataDoc, blockId: q.id, reusingSession: nil)
        t.check(dr.text.contains("<canvas_data>") && dr.text.contains("/Users/x/sales_2026.csv") && dr.text.contains("columns") == false,
                "<canvas_data> lists the attached path")
        t.check(dr.text.contains(CanvasContextBuilder.dataNote), "agent is told it may script against the exact paths")
        t.check(dr.text.contains("date, region, revenue, units"), "schema summary injected")
        t.check(!dr.text.contains("hidden.csv"), "items hidden from context are not injected")

        // Isolation
        var canvasB = CanvasDocument(title: "Canvas B")
        canvasB.blocks = [completedBlock("B private", "TOP-SECRET-B", at: 9)]
        canvasB.dataItems = [CanvasDataItem(displayName: "b.csv", path: "/private/b-only.csv")]
        let iso = CanvasContextBuilder.buildPrompt(doc: a, blockId: newRoot.id, reusingSession: nil)
        t.check(!iso.text.contains("TOP-SECRET-B") && !iso.text.contains("b-only.csv"), "Canvas B cards/data never appear in Canvas A's prompt")
        let crossKnown = SessionContextSnapshot(canvasId: canvasB.id, seenBlockIds: [], dataSignature: "")
        let cross = CanvasContextBuilder.buildPrompt(doc: a, blockId: newRoot.id, reusingSession: crossKnown)
        t.check(cross.text.hasPrefix("<canvas_context") && cross.snapshot.canvasId == a.id,
                "a snapshot from another canvas is never treated as warm (fresh envelope instead)")

        // Branch-only scope
        var branchOnly = a
        branchOnly.contextScope = .branchOnly
        let bo = CanvasContextBuilder.buildPrompt(doc: branchOnly, blockId: newRoot.id, reusingSession: nil)
        t.check(bo.text == "Summarize this canvas", "branch-only canvas: new root sends just the prompt")

        // Budget
        var big = CanvasDocument(title: "Huge")
        let longAnswer = String(repeating: "lorem ipsum dolor sit amet ", count: 400) // ~10.8k chars
        var parent: UUID?
        for i in 0..<120 {
            let blk = completedBlock("Question \(i) " + String(repeating: "q", count: 300), longAnswer, parent: i % 3 == 0 ? nil : parent, at: Double(i))
            parent = blk.id
            big.blocks.append(blk)
        }
        big.dataItems = (0..<80).map { CanvasDataItem(displayName: "f\($0).csv", path: "/data/very/long/path/file_\($0).csv",
                                                      schemaSummary: String(repeating: "col, ", count: 60)) }
        var last = BlockNode(parentId: parent, position: CanvasPoint(x: 0, y: 0), agent: .claude, promptText: "final question")
        last.createdAt = Date(timeIntervalSince1970: 1_800_000_000)
        big.blocks.append(last)
        let br = CanvasContextBuilder.buildPrompt(doc: big, blockId: last.id, reusingSession: nil)
        let envelope = br.text.count - "final question".count
        t.check(envelope <= CanvasContextBuilder.maxTotalContextChars + 600, "oversized canvas stays within the 28k budget (\(envelope) chars)")
        t.check(br.text.hasSuffix("<user_prompt>\nfinal question\n</user_prompt>") && br.text.contains("</canvas_context>"),
                "budgeted envelope stays well-formed")
        let tinyBudget = CanvasContextBuilder.buildPrompt(doc: big, blockId: last.id, reusingSession: nil, budget: 50)
        t.check(tinyBudget.text.contains("final question"), "absurdly small budget never crashes")
    }

    // MARK: Phase 3 — pin/archive & legacy index

    static func v2Persistence(_ t: Context) {
        t.begin("V2 · pin/archive persistence + legacy index decode")
        let root = t.tempDirectory("v2-persist")
        defer { try? FileManager.default.removeItem(at: root) }
        var pinnedId = UUID(), archivedId = UUID()
        onMain {
            let c = WorkspaceController(store: CanvasStore(root: root))
            pinnedId = c.createCanvasDocument(title: "Pinned")
            archivedId = c.createCanvasDocument(title: "Archived")
            c.setPinned(pinnedId, true)
            c.setPinned(archivedId, true)
            c.setArchived(archivedId, true)
            t.check(c.pinnedSummaries.map(\.id) == [pinnedId], "pinned section lists only pinned, non-archived canvases")
            t.check(c.archivedSummaries.map(\.id) == [archivedId], "archived section lists the archived canvas")
            t.check(c.documents[archivedId]?.isPinned == false, "archiving unpins")
            c.flushAllSync()
        }
        onMain {
            let c2 = WorkspaceController(store: CanvasStore(root: root))
            let p = c2.summaries.first { $0.id == pinnedId }
            let a = c2.summaries.first { $0.id == archivedId }
            t.check(p?.isPinned == true && p?.isArchived == false, "pin persists across relaunch")
            t.check(a?.isArchived == true, "archive persists across relaunch")
            c2.ensureLoaded(archivedId)
            t.check(c2.documents[archivedId]?.isArchived == true, "document flag persists")
            t.check(c2.initialCanvasId() != archivedId || c2.summaries.allSatisfy(\.isArchived), "new windows don't open on an archived canvas")
        }
        let legacyIndex = #"[{"id":"\#(UUID().uuidString)","title":"Old","permissionPolicy":"ask","defaultAgent":"claude","createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-02T00:00:00Z","blockCount":3}]"#
        let decoded = try? CanvasStore.makeDecoder().decode([CanvasSummary].self, from: Data(legacyIndex.utf8))
        t.check(decoded?.first?.isPinned == false && decoded?.first?.isArchived == false && decoded?.first?.dataCount == 0,
                "V1 index.json decodes with pin/archive/data defaults")
        let legacyDoc = #"{"id":"\#(UUID().uuidString)","title":"Old","blocks":[]}"#
        let doc = try? CanvasStore.makeDecoder().decode(CanvasDocument.self, from: Data(legacyDoc.utf8))
        t.check(doc?.contextScope == .fullCanvas && doc?.dataItems.isEmpty == true && doc?.isPinned == false,
                "V1 canvas decodes with fullCanvas scope and no data")
        let weird = #"{"id":"\#(UUID().uuidString)","contextScope":"galaxy","dataItems":"nope"}"#
        let wd = try? CanvasStore.makeDecoder().decode(CanvasDocument.self, from: Data(weird.utf8))
        t.check(wd?.contextScope == .fullCanvas && wd?.dataItems.isEmpty == true, "unknown scope / malformed data decode tolerantly")
    }

    // MARK: Phase 3 — export & fork

    static func v2ExportFork(_ t: Context) {
        t.begin("V2 · Markdown export + fork subtree to new canvas")
        var doc = CanvasDocument(title: "Calculus")
        let r = completedBlock("Root question", "## Answer\nRoot body", at: 1)
        var c1 = completedBlock("Child one", "child body", parent: r.id, at: 2)
        c1.acpSessionId = "sess-1"
        c1.ownsSessionTip = true
        c1.position = CanvasPoint(x: 500, y: 40)
        let c2 = completedBlock("Grandchild", "gc body", parent: c1.id, at: 3)
        let other = completedBlock("Other root", "other body", at: 4)
        doc.blocks = [r, c1, c2, other]
        let md = CanvasExporter.markdown(for: doc)
        t.check(md.hasPrefix("# Calculus\n"), "export starts with the canvas title")
        t.check(md.contains("## 1. Root question") && md.contains("## 1.1. Child one") && md.contains("## 1.1.1. Grandchild")
                && md.contains("## 2. Other root"), "export numbers cards in tree order")
        t.check(md.contains("> Root question") && md.contains("Root body"), "prompts are quoted, responses verbatim")
        t.check((md.range(of: "Child one")?.lowerBound ?? md.endIndex) < (md.range(of: "Other root")?.lowerBound ?? md.startIndex),
                "descendants come before the next root")

        let root = t.tempDirectory("v2-fork")
        defer { try? FileManager.default.removeItem(at: root) }
        onMain {
            let c = WorkspaceController(store: CanvasStore(root: root))
            let src = c.createCanvasDocument(title: "Source")
            c.mutateCanvas(src) { $0.blocks = doc.blocks; $0.workspacePath = "/tmp" }
            guard let forkId = c.forkSubtreeToNewCanvas(from: src, rootBlockId: c1.id), let f = c.documents[forkId] else {
                t.check(false, "fork created a canvas")
                return
            }
            t.check(f.blocks.count == 2, "fork contains exactly the subtree (2 cards)")
            t.check(Set(f.blocks.map(\.id)).isDisjoint(with: Set(doc.blocks.map(\.id))), "forked cards get fresh IDs")
            let fr = f.blocks.first { $0.parentId == nil }
            t.check(fr?.promptText == "Child one" && fr?.position == CanvasPoint(x: 0, y: 0), "fork root becomes a root at the origin")
            t.check(f.blocks.first { $0.parentId != nil }?.parentId == fr?.id, "parent links are remapped")
            t.check(f.blocks.allSatisfy { $0.acpSessionId == nil && !$0.ownsSessionTip }, "forked cards never share ACP sessions")
            t.check(f.workspacePath == "/tmp" && f.title.hasPrefix("Fork:"), "fork keeps the folder, titled from the branch root")
            t.check(c.documents[src]?.blocks.count == 4, "source canvas untouched")
        }
    }

    // MARK: Phase 4 — sniffer

    static func v2Sniffer(_ t: Context) {
        t.begin("V2 · DataMetadataSniffer (bounded ≤8 KB reads)")
        let dir = t.tempDirectory("v2-sniff")
        defer { try? FileManager.default.removeItem(at: dir) }
        let csv = dir.appendingPathComponent("sales.csv")
        try? "date,region,\"revenue, usd\",units\n2026-01-01,EU,100,3\n2026-01-02,US,250,7\n2026-01-03,APAC,90,1\n"
            .write(to: csv, atomically: true, encoding: .utf8)
        let rc = DataMetadataSniffer.sniff(path: csv.path)
        t.check(rc.summary.hasPrefix("CSV · 4 cols: date, region, revenue, usd, units"), "CSV header columns (quoted comma kept): \(rc.summary.split(separator: "\n").first ?? "")")
        t.check(rc.summary.components(separatedBy: "\nrow: ").count == 3, "CSV: exactly 2 sample rows")
        let json = dir.appendingPathComponent("cfg.json")
        try? #"{"name":"x","items":[1,2],"nested":{"a":1}}"#.write(to: json, atomically: true, encoding: .utf8)
        let rj = DataMetadataSniffer.sniff(path: json.path)
        t.check(rj.summary == "JSON · keys: items, name, nested", "JSON top-level keys")
        let missing = DataMetadataSniffer.sniff(path: dir.appendingPathComponent("nope.csv").path)
        t.check(missing.summary == "Missing file" && missing.bytesRead == 0, "missing file falls back gracefully")
        let large = dir.appendingPathComponent("large.csv")
        var blob = "id,value,label\n"
        for i in 0..<20_000 { blob += "\(i),\(i * 3),row-\(i)\n" }
        try? blob.write(to: large, atomically: true, encoding: .utf8)
        let rl = DataMetadataSniffer.sniff(path: large.path)
        t.check(rl.bytesRead <= DataMetadataSniffer.maxBytes && rl.byteSize > 200_000, "large file: read \(rl.bytesRead) of \(rl.byteSize) bytes (≤ 8192)")
        t.check(rl.summary.hasPrefix("CSV · 3 cols: id, value, label"), "large CSV still reports its header")
        let bigJSON = dir.appendingPathComponent("big.json")
        try? ("{\"alpha\": [" + String(repeating: "1,", count: 20_000) + "1], \"beta\": 2}").write(to: bigJSON, atomically: true, encoding: .utf8)
        let rbj = DataMetadataSniffer.sniff(path: bigJSON.path)
        t.check(rbj.bytesRead <= DataMetadataSniffer.maxBytes && rbj.summary.contains("alpha"), "truncated JSON head still yields keys")
        let txt = dir.appendingPathComponent("notes.md")
        try? "# Title\n\nline two\nline three\n".write(to: txt, atomically: true, encoding: .utf8)
        let rt = DataMetadataSniffer.sniff(path: txt.path)
        t.check(rt.summary.hasPrefix("MD · ") && rt.summary.contains("# Title"), "text: line count + first lines")
        let bin = dir.appendingPathComponent("data.parquet")
        FileManager.default.createFile(atPath: bin.path, contents: Data(repeating: 0, count: 2048))
        let rb = DataMetadataSniffer.sniff(path: bin.path)
        t.check(rb.summary.hasPrefix("PARQUET · ") && rb.bytesRead == 0, "binary: extension + size, no content read")
        let rd = DataMetadataSniffer.sniff(path: dir.path)
        t.check(rd.isDirectory && rd.summary.hasPrefix("Folder · "), "directory listing summary")
    }

    // MARK: Phase 4 — data items

    static func v2DataItems(_ t: Context) {
        t.begin("V2 · CanvasDataItem persistence & cleanup")
        let root = t.tempDirectory("v2-data")
        let files = t.tempDirectory("v2-data-src")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: files)
        }
        let original = files.appendingPathComponent("orig.csv")
        try? "a,b\n1,2\n".write(to: original, atomically: true, encoding: .utf8)
        var canvasId = UUID()
        onMain {
            let store = CanvasStore(root: root)
            let c = WorkspaceController(store: store)
            canvasId = c.createCanvasDocument(title: "Data")
            let added = c.addDataItems([original, original], to: canvasId)
            t.check(added.count == 1, "duplicate paths are attached once")
            t.check(c.documents[canvasId]?.dataItems.first?.storageKind == .linkedReference, "Add Input defaults to a linked reference")
            c.uploadDataFiles([original], to: canvasId)
            let managed = c.documents[canvasId]?.dataItems.first { $0.storageKind == .managedCopy }
            t.check(managed.map { $0.path.hasPrefix(store.dataDirectory(for: canvasId).path) } == true, "upload copies into Data/<canvasId>/")
            c.flushAllSync()
            let reloaded = store.loadCanvas(canvasId)
            t.check(reloaded?.dataItems.count == 2, "data items persist in the canvas file")
            if let linked = c.documents[canvasId]?.dataItems.first(where: { $0.storageKind == .linkedReference }) {
                c.setDataItemIncluded(linked.id, canvasId: canvasId, false)
                t.check(c.documents[canvasId]?.dataItems.first { $0.id == linked.id }?.includeInContext == false, "eye toggle excludes from context")
                c.removeDataItem(linked.id, canvasId: canvasId)
                t.check(FileManager.default.fileExists(atPath: original.path), "removing a linked item never touches the original file")
            }
            if let managed {
                c.removeDataItem(managed.id, canvasId: canvasId)
                t.check(!FileManager.default.fileExists(atPath: managed.path), "removing a managed copy deletes Auth's copy")
            }
            c.uploadDataFiles([original], to: canvasId)
            store.deleteCanvas(canvasId)
            t.check(!FileManager.default.fileExists(atPath: store.dataDirectory(for: canvasId).path), "deleting a canvas removes its managed Data folder")
            t.check(FileManager.default.fileExists(atPath: original.path), "…and still never touches linked originals")
        }
    }

    // MARK: Preferences migration

    static func v2Preferences(_ t: Context) {
        t.begin("V2 · preference migration (terminal → right pane, chat dock)")
        let dec = JSONDecoder()
        let v1 = try? dec.decode(Preferences.self, from: Data(#"{"terminalVisible":true,"terminalWidth":500}"#.utf8))
        t.check(v1?.rightPaneVisible == true && v1?.rightPaneWidth == 500 && v1?.rightPaneLastTool == "terminal",
                "V1 terminal prefs migrate to the right pane on the Terminal tool")
        t.check(v1?.chatDockMode == .bottomPill, "chat dock defaults to the bottom pill")
        let encoded = (try? JSONEncoder().encode(v1 ?? Preferences())).map { String(decoding: $0, as: UTF8.self) } ?? ""
        t.check(!encoded.contains("terminalVisible") && encoded.contains("rightPaneVisible") && encoded.contains("chatDockMode"),
                "encoding writes V2 keys only")
        let docked = try? dec.decode(Preferences.self, from: Data(#"{"chatDockMode":"rightSidebar","rightPaneWidth":99999}"#.utf8))
        t.check(docked?.chatDockMode == .rightSidebar && docked?.rightPaneWidth == Preferences.rightPaneMaxWidth, "dock mode + width clamp")
        let bad = try? dec.decode(Preferences.self, from: Data(#"{"chatDockMode":"floating"}"#.utf8))
        t.check(bad?.chatDockMode == .bottomPill, "unknown dock mode decodes to bottomPill")
        t.check(RightPaneTool(key: "data") == .data && RightPaneTool(key: "bogus") == .hub, "right-pane tool keys round-trip tolerantly")
    }

    // MARK: Phase 5 — sessions

    static func v2Sessions(_ t: Context) {
        t.begin("V2 · two WindowSessions sharing one WorkspaceController")
        let root = t.tempDirectory("v2-sessions")
        defer { try? FileManager.default.removeItem(at: root) }
        onMain {
            let c = WorkspaceController(store: CanvasStore(root: root))
            let canvas = c.createCanvasDocument(title: "Shared")
            let otherCanvas = c.createCanvasDocument(title: "Other")
            let b1 = completedBlock("one", "1", at: 1)
            let b2 = completedBlock("two", "2", parent: b1.id, at: 2)
            c.mutateCanvas(canvas) { $0.blocks = [b1, b2] }
            let s1 = WindowSession(controller: c, initialCanvasId: canvas)
            let s2 = WindowSession(controller: c, initialCanvasId: canvas)
            t.check(c.sessions.count == 2 && s1.activeCanvasId == canvas && s2.activeCanvasId == canvas, "both sessions registered on the same canvas")
            s1.select(b1.id)
            s2.select(b2.id)
            var v = s1.camera.viewport
            v.offsetX = 777
            s1.camera.viewport = v
            t.check(s2.selectedBlockId == b2.id && s1.selectedBlockId == b1.id, "selection is per window")
            t.check(s2.camera.viewport.offsetX != 777, "viewport is per window (no clobbering)")
            s1.moveBlock(b1.id, to: CanvasPoint(x: 900, y: 10))
            t.check(s2.activeCanvas?.block(b1.id)?.position == CanvasPoint(x: 900, y: 10), "edits in one window show in the other")
            s1.setCardColor(b1.id, color: .emerald)
            t.check(s2.activeCanvas?.block(b1.id)?.cardColor == .emerald, "card color syncs across windows")
            s1.deleteBlock(b2.id)
            t.check(s2.selectedBlockId == b1.id, "deleting the other window's selected card falls back to its parent")
            s2.selectCanvas(otherCanvas)
            t.check(s1.activeCanvasId == canvas && s2.activeCanvasId == otherCanvas, "each window switches canvases independently")
            s1.openSplit(otherCanvas)
            t.check(s1.splitSession?.activeCanvasId == otherCanvas && s1.splitSession?.isEmbedded == true, "split pane gets its own embedded session")
            t.check(s1.rightPaneVisible && s1.rightPaneTool == .splitCanvas(otherCanvas), "split opens in the right pane")
            s1.swapSplitWithMain()
            t.check(s1.activeCanvasId == otherCanvas && s1.splitSession?.activeCanvasId == canvas, "swap exchanges main and split canvases")
            c.deleteCanvas(canvas)
            t.check(s1.splitSession == nil, "deleting the split canvas closes the split")
            t.check(s1.activeCanvasId == otherCanvas, "the main canvas stays put")
            s2.setArchived(otherCanvas, true)
            t.check(s1.activeCanvasId != otherCanvas && s2.activeCanvasId != otherCanvas, "archiving moves every window off that canvas")
            withExtendedLifetime((s1, s2)) {}
        }
    }
}

import SwiftUI

/// Minimal root view for the hit-clip self-test.
struct EmptyViewWrapper: View {
    var body: some View { Color.clear }
}
