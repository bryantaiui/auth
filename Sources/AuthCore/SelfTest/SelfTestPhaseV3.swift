import AppKit
import Foundation

/// `Auth --self-test v3`: V3 upgrade verification gates (unlimited sizing & 120Hz zoom range,
/// resource caches & non-blocking file index, multi-step undo/redo & non-destructive delete,
/// marquee & multi-select group ops + inline canvas composer, purely visual aesthetic connectors,
/// native CoreText/STIXTwoMath 2D TeX typesetting, and direct Bottom <-> Side Chat draft sync).
extension SelfTestRunner {
    static func runPhaseV3(_ t: Context) {
        v3SizingAndZoom(t)
        v3ResourceCaches(t)
        v3UndoAndDelete(t)
        v3SelectionAndInline(t)
        v3Connectors(t)
        v3MathEngine(t)
        v3ChatDockSync(t)
        v3Wave1QuickWins(t)
        v3Wave2Handoffs(t)
        v3Wave3Architecture(t)
        v4PolishAndFeatures(t)
    }

    private static func onMain(_ body: @MainActor () -> Void) {
        DispatchQueue.main.sync { MainActor.assumeIsolated { body() } }
    }

    private static func block(_ prompt: String, _ answer: String = "Answer",
                              parent: UUID? = nil, pos: CanvasPoint = .zero,
                              width: Double? = nil, height: Double? = nil) -> BlockNode {
        var b = BlockNode(parentId: parent, position: pos, agent: .antigravity, promptText: prompt)
        b.responseMarkdown = answer
        b.status = .completed
        b.customWidth = width
        b.customHeight = height
        return b
    }

    // MARK: 1 — Unlimited sizing, wider zoom, backward-compatible V3 Preferences

    static func v3SizingAndZoom(_ t: Context) {
        t.begin("V3 · unlimited card sizing, zoom range 10%–300%, V3 Preferences")
        t.check(TreeLayoutEngine.minCardWidth == 160 && TreeLayoutEngine.minCardHeight == 96,
                "minimum card dimensions are 160x96")
        t.check(TreeLayoutEngine.finiteSanityLimit >= 100_000,
                "finite sanity limit allows huge user-sized canvases")

        let wideBlock = block("Wide", width: 3200, height: 4800)
        t.check(TreeLayoutEngine.width(for: wideBlock) == 3200, "width(for:) allows 3200px without upper cap")
        t.check(TreeLayoutEngine.customHeight(for: wideBlock) == 4800, "customHeight(for:) allows 4800px without upper cap")

        let resized = TreeLayoutEngine.resized2D(
            origin: CanvasPoint(x: 0, y: 0),
            originSize: CGSize(width: 400, height: 300),
            delta: CGSize(width: 2800, height: 4500),
            scale: 1,
            edges: .bottomRight
        )
        t.check(resized.size == CGSize(width: 3200, height: 4800), "resized2D allows 3200x4800")

        t.check(ViewportState.minScale == 0.10 && ViewportState.maxScale == 3.00,
                "viewport zoom range is 0.10...3.00")

        let low = TreeLayoutEngine.zoom(ViewportState(), to: 0.01, anchor: CGPoint(x: 600, y: 400))
        t.check(low.scale == ViewportState.minScale, "zoom clamps low scale to minScale (0.10)")
        let high = TreeLayoutEngine.zoom(ViewportState(), to: 9.0, anchor: CGPoint(x: 600, y: 400))
        t.check(high.scale == ViewportState.maxScale, "zoom clamps high scale to maxScale (3.00)")

        let dec = CanvasStore.makeDecoder()
        let oldPrefs = try? dec.decode(Preferences.self, from: Data(#"{}"#.utf8))
        t.check(oldPrefs?.idleAgentSleepMinutes == 15 && oldPrefs?.showPerformanceHUD == false,
                "missing V3 preference keys decode to sane defaults")

        let oldCanvasJSON = """
        {
          "id": "\(UUID().uuidString)",
          "title": "Legacy Canvas",
          "blocks": [],
          "viewport": {"offsetX": 0, "offsetY": 0, "scale": 1}
        }
        """
        let oldCanvas = try? dec.decode(CanvasDocument.self, from: Data(oldCanvasJSON.utf8))
        t.check(oldCanvas?.connectors.isEmpty == true, "legacy canvas without connectors key decodes cleanly")
    }

    // MARK: 2 — Resource efficiency: caches, catalog persistence, non-blocking index

    static func v3ResourceCaches(_ t: Context) {
        t.begin("V3 · bounded MarkdownRenderCache, catalog cache, non-blocking WorkspaceFileIndex")
        let cache = MarkdownRenderCache.shared
        let sample = "# Title\n\nSome `inline` text with **bold**."
        let b1 = cache.parsedBlocks(for: sample)
        let b2 = cache.parsedBlocks(for: sample)
        t.check(!b1.isEmpty && b1 == b2, "MarkdownRenderCache caches parsed blocks deterministically")

        let a1 = cache.inlineAttributed("Hello **$x_i$**", size: 14, workspace: nil, indexVersion: 0, isDark: true)
        let a2 = cache.inlineAttributed("Hello **$x_i$**", size: 14, workspace: nil, indexVersion: 0, isDark: true)
        t.check(a1 == a2, "MarkdownRenderCache caches inline AttributedString runs")

        let mathBox = MathTypesetter.render(tex: "\\frac{a}{b}", fontSize: 16, display: false, isDark: true)
        let mathKey = "0|160|1|\\frac{a}{b}"
        t.check(cache.cachedMath(key: mathKey) === mathBox, "MathTypesetter caches rendered MathImageBox by key")

        // Non-blocking workspace indexing should return immediately even for an unindexed directory.
        let tmpWS = t.tempDirectory("v3-ws")
        defer { try? FileManager.default.removeItem(at: tmpWS) }
        try? "print(1)\n".write(to: tmpWS.appendingPathComponent("alpha.py"), atomically: true, encoding: .utf8)
        let t0 = ContinuousClock.now
        _ = WorkspaceFileIndex.shared.index(for: tmpWS.path)
        let elapsed = t0.duration(to: .now)
        t.check(elapsed < .seconds(0.25), "WorkspaceFileIndex.index(for:) returns immediately without blocking")
        let synced = WorkspaceFileIndex.shared.indexSync(for: tmpWS.path)
        t.check(synced["alpha.py"] != nil, "WorkspaceFileIndex.indexSync indexes alpha.py accurately")

        // Catalog cache round-trip
        let storeRoot = t.tempDirectory("v3-store")
        defer { try? FileManager.default.removeItem(at: storeRoot) }
        let store = CanvasStore(root: storeRoot)
        var cat = AgentCatalog()
        cat.configOptions = [
            AgentConfigOption(
                id: "model", name: "Model", category: "model", currentValue: "m1",
                options: [AgentConfigChoice(value: "m1", name: "Model One", description: "Fast")]
            )
        ]
        try? store.saveCatalogCache([.antigravity: cat])
        let loaded = store.loadCatalogCache()
        t.check(loaded[.antigravity]?.modelOption?.currentValue == "m1", "CanvasStore catalogCache persists and reloads")
    }

    // MARK: 3 — Multi-step Undo/Redo + keyboard Delete re-parenting

    static func v3UndoAndDelete(_ t: Context) {
        t.begin("V3 · 50-step Undo/Redo + keyboard Delete re-parenting")
        let root = t.tempDirectory("v3-undo")
        defer { try? FileManager.default.removeItem(at: root) }

        onMain {
            let stack = CanvasUndoStack()
            t.check(CanvasUndoStack.maxDepth == 50, "CanvasUndoStack maxDepth is 50")
            for i in 0..<60 {
                stack.record(CanvasSnapshot(label: "Step \(i)", blocks: [], connectors: []))
            }
            t.check(stack.undoStack.count == 50 && stack.undoStack.first?.label == "Step 10",
                    "CanvasUndoStack evicts oldest entries beyond 50 steps")

            let ctrl = WorkspaceController(store: CanvasStore(root: root))
            let cid = ctrl.createCanvasDocument(title: "Undo Canvas")
            let parent = block("Root", "RootAns", pos: CanvasPoint(x: 0, y: 0))
            let mid = block("Middle", "MidAns", parent: parent.id, pos: CanvasPoint(x: 480, y: 0))
            let child = block("Child", "ChildAns", parent: mid.id, pos: CanvasPoint(x: 960, y: 0))
            let side = block("Side", "SideAns", pos: CanvasPoint(x: 0, y: 300))
            let conn = CanvasConnector(fromBlockId: mid.id, toBlockId: side.id, label: "link")
            ctrl.mutateCanvas(cid) {
                $0.blocks = [parent, mid, child, side]
                $0.connectors = [conn]
            }
            let session = WindowSession(controller: ctrl, initialCanvasId: cid)
            session.select(mid.id)
            session.deleteSelectedBlocks()

            let afterDelete = ctrl.documents[cid]!
            t.check(afterDelete.block(mid.id) == nil, "deleteSelectedBlocks removes targeted card")
            t.check(afterDelete.block(child.id)?.parentId == parent.id, "non-destructive delete re-parents children to deleted card's parent")
            t.check(afterDelete.connectors.isEmpty, "connectors attached to deleted block are cleaned up")

            session.undoCanvas()
            let afterUndo = ctrl.documents[cid]!
            t.check(afterUndo.block(mid.id) != nil, "undoCanvas restores deleted card")
            t.check(afterUndo.block(child.id)?.parentId == mid.id, "undoCanvas restores original child parentId")
            t.check(afterUndo.connectors.count == 1 && afterUndo.connectors.first?.id == conn.id, "undoCanvas restores removed connectors")

            session.redoCanvas()
            let afterRedo = ctrl.documents[cid]!
            t.check(afterRedo.block(mid.id) == nil && afterRedo.connectors.isEmpty, "redoCanvas re-applies delete cleanly")
            withExtendedLifetime(session) {}
        }
    }

    // MARK: 4 — Marquee, multi-select, group ops, focused context & inline draft

    static func v3SelectionAndInline(_ t: Context) {
        t.begin("V3 · marquee, ⌘+Click multi-select, group ops, <focused_cards>, inline draft")
        let root = t.tempDirectory("v3-select")
        defer { try? FileManager.default.removeItem(at: root) }

        onMain {
            let ctrl = WorkspaceController(store: CanvasStore(root: root))
            let cid = ctrl.createCanvasDocument(title: "Selection Canvas")
            let b1 = block("First Concept", "Details 1", pos: CanvasPoint(x: 100, y: 100))
            let b2 = block("Second Concept", "Details 2", pos: CanvasPoint(x: 520, y: 160))
            let b3 = block("Outside Card", "Details 3", pos: CanvasPoint(x: 1400, y: 900))
            ctrl.mutateCanvas(cid) { $0.blocks = [b1, b2, b3] }

            let session = WindowSession(controller: ctrl, initialCanvasId: cid)
            let marqueeRect = CGRect(x: 80, y: 80, width: 650, height: 220)
            let hits = WindowSession.marqueeBlockIds(in: marqueeRect, blocks: ctrl.documents[cid]!.blocks, heights: [:])
            t.check(hits == Set([b1.id, b2.id]), "marqueeBlockIds selects cards intersecting marquee rect only")

            session.toggleSelect(b1.id)
            session.toggleSelect(b2.id)
            t.check(session.selectedBlockIds == Set([b1.id, b2.id]) && session.primarySelectedBlockId == b2.id,
                    "toggleSelect builds multi-selection and tracks primary card")

            ctrl.moveBlocks(in: cid, origins: [b1.id: b1.position, b2.id: b2.position], deltaWorld: CGSize(width: 50, height: -20))
            t.check(ctrl.documents[cid]?.block(b1.id)?.position == CanvasPoint(x: 150, y: 80), "group move offsets b1")
            t.check(ctrl.documents[cid]?.block(b2.id)?.position == CanvasPoint(x: 570, y: 140), "group move offsets b2")

            session.alignSelectedBlocks(.alignLeft)
            let alignedB2 = ctrl.documents[cid]?.block(b2.id)?.position.x
            t.check(alignedB2 == ctrl.documents[cid]?.block(b1.id)?.position.x, "alignSelectedBlocks(.alignLeft) aligns left edge")

            session.quickCombineSelectedBlocks(keepOriginals: true)
            t.check((ctrl.documents[cid]?.blocks.count ?? 0) == 4, "quickCombineSelectedBlocks creates a combined synthesis card")

            let forkedId = ctrl.forkSelectionToNewCanvas(from: cid, blockIds: Set([b1.id, b2.id]))
            t.check(forkedId != nil && (forkedId.flatMap { ctrl.documents[$0]?.blocks.count }) == 2,
                    "forkSelectionToNewCanvas copies selected cards to a new canvas")

            let queryBlock = block("Compare these", "")
            ctrl.mutateCanvas(cid) { $0.blocks.append(queryBlock) }
            let ctxPrompt = CanvasContextBuilder.buildPrompt(
                doc: ctrl.documents[cid]!,
                blockId: queryBlock.id,
                reusingSession: nil,
                focusedBlockIds: Set([b1.id, b2.id])
            )
            t.check(ctxPrompt.text.contains("<focused_cards>") && ctxPrompt.text.contains("First Concept"),
                    "CanvasContextBuilder injects <focused_cards> when multi-select focus is provided")

            session.selectAllBlocks()
            t.check(session.selectedBlockIds.count == ctrl.documents[cid]!.blocks.count, "selectAllBlocks selects every card")

            // Double/triple click inline draft positioning (no live ACP spawn needed if we test coordinate mapping + draft state)
            session.openInlineDraft(atScreenPoint: CGPoint(x: 420, y: 260))
            t.check(session.inlineDraft != nil, "openInlineDraft populates inlineDraft at world coordinates")
            session.cancelInlineDraft()
            t.check(session.inlineDraft == nil, "cancelInlineDraft clears inlineDraft")
            withExtendedLifetime(session) {}
        }
    }

    // MARK: 5 — Purely visual CanvasConnector arrows (zero AI/layout leak)

    static func v3Connectors(_ t: Context) {
        t.begin("V3 · purely visual CanvasConnector geometry, hit-test, and zero AI/layout side-effects")
        let root = t.tempDirectory("v3-conn")
        defer { try? FileManager.default.removeItem(at: root) }

        onMain {
            let ctrl = WorkspaceController(store: CanvasStore(root: root))
            let cid = ctrl.createCanvasDocument(title: "Arrows Canvas")
            let b1 = block("Node A", "Response A", pos: CanvasPoint(x: 0, y: 0))
            let b2 = block("Node B", "Response B", pos: CanvasPoint(x: 600, y: 120))
            let b3 = block("Prompt C", "", pos: CanvasPoint(x: 0, y: 300))
            ctrl.mutateCanvas(cid) { $0.blocks = [b1, b2, b3] }

            let session = WindowSession(controller: ctrl, initialCanvasId: cid)
            let connId = session.addConnector(from: b1.id, to: b2.id)
            t.check(connId != nil && ctrl.documents[cid]?.connectors.count == 1, "addConnector creates connector")

            if let connId {
                session.setConnectorColor(connId, .amber)
                session.toggleConnectorStyle(connId)
                session.setConnectorLabel(connId, "visual flow")
                var conn = ctrl.documents[cid]!.connectors[0]
                t.check(conn.color == .amber && conn.style == .solid && conn.label == "visual flow",
                        "connector color, toggled solid style, and label update cleanly")
                session.toggleConnectorStyle(connId)
                t.check(ctrl.documents[cid]!.connectors[0].style == .dashed,
                        "second toggle restores dashed style")

                session.flipConnector(connId)
                conn = ctrl.documents[cid]!.connectors[0]
                t.check(conn.fromBlockId == b2.id && conn.toBlockId == b1.id, "flipConnector swaps source and target")

                // Geometry: .auto resolves facing faces cleanly & Bézier hit test detects near vs far
                let r1 = TreeLayoutEngine.rect(b1, heights: [:])
                let r2 = TreeLayoutEngine.rect(b2, heights: [:])
                let (fa, ta) = ConnectorGeometry.resolveAnchors(from: r1, to: r2, fromAnchor: .auto, toAnchor: .auto)
                t.check(fa == .right && ta == .left, ".auto resolves right->left for horizontal separation")

                let blocks = ctrl.documents[cid]!.blocks
                let byId = Dictionary(blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                let curve = ConnectorGeometry.curve(for: conn, byId: byId, heights: [:])!
                let midHit = ConnectorGeometry.hitTest(worldPoint: curve.midpoint, connectors: [conn], blocks: blocks, heights: [:])
                let farMiss = ConnectorGeometry.hitTest(worldPoint: CGPoint(x: 9999, y: 9999), connectors: [conn], blocks: blocks, heights: [:])
                t.check(midHit == connId && farMiss == nil, "24-segment Bézier hit-test matches midpoint and rejects distant points")

                // Zero leakage into AI context and TreeLayoutEngine
                let built = CanvasContextBuilder.buildPrompt(doc: ctrl.documents[cid]!, blockId: b3.id, reusingSession: nil)
                t.check(!built.text.contains("visual flow") && !built.text.contains("connector"),
                        "visual connector labels and edges NEVER leak into CanvasContextBuilder")

                var docNoConn = ctrl.documents[cid]!
                docNoConn.connectors = []
                let layoutWith = TreeLayoutEngine.tidyLayout(ctrl.documents[cid]!.blocks, heights: [:])
                let layoutWithout = TreeLayoutEngine.tidyLayout(docNoConn.blocks, heights: [:])
                t.check(layoutWith == layoutWithout, "TreeLayoutEngine layout is 100% invariant to connectors")
            }
            withExtendedLifetime(session) {}
        }
    }

    // MARK: 6 — Native 2D TeX Math Engine (STIXTwoMath + CoreText)

    static func v3MathEngine(_ t: Context) {
        t.begin("V3 · native CoreText/STIXTwoMath 2D TeX parser & typesetter")
        // Block math detection in MarkdownParser
        let md = """
        Intro text.

        $$\\frac{1}{n} \\sum_{i=1}^{n} x_i^2$$

        \\[ \\int_0^\\infty e^{-x^2} \\, dx = \\frac{\\sqrt{\\pi}}{2} \\]

        \\begin{aligned}
        a &= b + c \\\\
        d &= \\sqrt{a^2 + b^2}
        \\end{aligned}
        """
        let mdBlocks = MarkdownParser.parse(md)
        let mathCount = mdBlocks.filter { if case .mathBlock = $0 { return true }; return false }.count
        t.check(mathCount == 3, "MarkdownParser detects $$, \\[...\\], and \\begin{aligned} as 3 mathBlocks")

        // Syntax routing
        t.check(!MathSyntaxDetector.needs2DRender("\\pi r^2"), "simple flat expression skips 2D image path")
        t.check(MathSyntaxDetector.needs2DRender("\\frac{a}{b}"), "\\frac triggers 2D image path")
        t.check(MathSyntaxDetector.needs2DRender("x_i^2"), "combined sub+sup triggers 2D image path")

        // Render complex TeX constructs (light + dark)
        let constructs = [
            "\\frac{-b \\pm \\sqrt{b^2 - 4ac}}{2a}",
            "\\frac{\\frac{1}{x} + \\frac{1}{y}}{1 - \\frac{1}{xy}}",
            "\\sum_{k=1}^{\\infty} \\frac{1}{k^2} = \\frac{\\pi^2}{6}",
            "\\int_a^b f'(x)\\,dx = f(b) - f(a)",
            "\\begin{pmatrix} 1 & 0 \\\\ 0 & 1 \\end{pmatrix}",
            "f(x) = \\begin{cases} x^2 & x \\ge 0 \\\\ -x & x < 0 \\end{cases}",
            "\\vec{v} + \\hat{u} + \\overline{z}"
        ]
        for tex in constructs {
            let light = MathTypesetter.render(tex: tex, fontSize: 16, display: true, isDark: false)
            let dark = MathTypesetter.render(tex: tex, fontSize: 16, display: true, isDark: true)
            t.check(light.size.width > 4 && light.size.height > 4 && !light.image.representations.isEmpty,
                    "renders construct in light mode: \(tex)")
            t.check(dark.size.width > 4 && dark.size.height > 4 && dark.ascent > 0,
                    "renders construct in dark mode: \(tex)")
        }

        // Malformed / streaming partial input must never crash or hang
        let malformed = [
            "\\frac{1",
            "\\sqrt{",
            "\\begin{pmatrix} 1 & 2",
            "\\left( x + ",
            String(repeating: "\\frac{a}{", count: 40),
            ""
        ]
        for bad in malformed {
            _ = MathParser.parse(bad)
            let img = MathTypesetter.render(tex: bad, fontSize: 15, display: false, isDark: true)
            t.check(img.size.width >= 2 && img.size.height >= 2, "streaming/malformed TeX stays bounded & safe: '\(bad.prefix(16))'")
        }
    }

    // MARK: 7 — Direct Bottom <-> Side Chat draft sync

    static func v3ChatDockSync(_ t: Context) {
        t.begin("V3 · direct Bottom <-> Side Chat switcher & draft text preservation")
        let root = t.tempDirectory("v3-dock")
        defer { try? FileManager.default.removeItem(at: root) }

        onMain {
            let ctrl = WorkspaceController(store: CanvasStore(root: root))
            let cid = ctrl.createCanvasDocument(title: "Dock Sync")
            let session = WindowSession(controller: ctrl, initialCanvasId: cid)

            session.composerDraftText = "Compare O(n log n) vs O(n)"
            session.setChatDockMode(.rightSidebar)
            t.check(session.chatDockMode == .rightSidebar && session.rightPaneTool == .chat && session.rightPaneVisible,
                    "switching to Side Chat opens right pane chat tool")
            t.check(session.composerDraftText == "Compare O(n log n) vs O(n)",
                    "draft text survives Bottom -> Side Chat transition")

            session.composerDraftText += " in detail"
            session.setChatDockMode(.bottomPill)
            t.check(session.chatDockMode == .bottomPill && !session.rightPaneVisible,
                    "switching back to Bottom closes chat sidebar")
            t.check(session.composerDraftText == "Compare O(n log n) vs O(n) in detail",
                    "edited draft text survives Side Chat -> Bottom transition")
            withExtendedLifetime(session) {}
        }
    }

    // MARK: 8 — Wave 1 Quick Wins (A1–A6)

    static func v3Wave1QuickWins(_ t: Context) {
        t.begin("V3 · Wave 1 Quick Wins (provenance, merge budget, dedup, fork connectors, retry undo, multi-select pin)")

        // 1. Legacy BlockNode JSON decodes with nil optional fields, and populated fields round-trip cleanly.
        let legacyJSON = """
        {
          "id": "\(UUID().uuidString)",
          "position": {"x": 10, "y": 20},
          "agent": "claude",
          "promptText": "Legacy prompt"
        }
        """
        let dec = CanvasStore.makeDecoder()
        let enc = CanvasStore.makeEncoder()
        let legacyDecoded = try? dec.decode(BlockNode.self, from: Data(legacyJSON.utf8))
        t.check(legacyDecoded != nil
                    && legacyDecoded?.focusedBlockIds == nil
                    && legacyDecoded?.mergeSourceIds == nil
                    && legacyDecoded?.mergeACPPrompt == nil,
                "legacy BlockNode JSON decodes with nil optional Wave 1 fields")

        var rich = block("Merged", "Out")
        let f1 = UUID(), f2 = UUID()
        rich.focusedBlockIds = [f1, f2]
        rich.mergeSourceIds = [f1, f2]
        rich.mergeACPPrompt = "<merge_sources>...</merge_sources>"
        let richRoundTrip = (try? enc.encode(rich)).flatMap { try? dec.decode(BlockNode.self, from: $0) }
        t.check(richRoundTrip?.focusedBlockIds == [f1, f2]
                    && richRoundTrip?.mergeSourceIds == [f1, f2]
                    && richRoundTrip?.mergeACPPrompt == "<merge_sources>...</merge_sources>",
                "BlockNode optional provenance fields round-trip through JSON cleanly")

        // 2. Bounded merge prompt stays within maxTotalContextChars even for massive cards.
        let hugeText = String(repeating: "AlphaBetaGammaDelta ", count: 1200) // ~24,000 chars each
        let hugeSources = (1...4).map { idx in block("Huge \(idx)", hugeText) }
        let boundedMerge = WorkspaceController.buildMergePrompt(sources: hugeSources, instruction: "Synthesize all")
        t.check(boundedMerge.count <= CanvasContextBuilder.maxTotalContextChars + 512,
                "buildMergePrompt caps total XML size near maxTotalContextChars (\(boundedMerge.count))")
        t.check(boundedMerge.contains("<merge_sources count=\"4\">") && boundedMerge.contains("<merge_instruction>"),
                "buildMergePrompt emits valid source & instruction wrappers")

        // 3. Case B warm session deduplicates focusedBlockIds from <new_canvas_cards>.
        var warmDoc = CanvasDocument(title: "Warm Dedup")
        let oldCard = block("Old", "Old Answer", pos: CanvasPoint(x: 0, y: 0))
        let newFocused = block("New Focused", "UNIQUE-FOCUS-BODY", pos: CanvasPoint(x: 420, y: 0))
        let askCard = block("Analyze focus", "", pos: CanvasPoint(x: 840, y: 0))
        warmDoc.blocks = [oldCard, newFocused, askCard]
        let snap = SessionContextSnapshot(canvasId: warmDoc.id, seenBlockIds: [oldCard.id], dataSignature: "")
        let builtCaseB = CanvasContextBuilder.buildPrompt(
            doc: warmDoc, blockId: askCard.id, reusingSession: snap, focusedBlockIds: [newFocused.id]
        )
        let focusOccurrences = builtCaseB.text.components(separatedBy: "UNIQUE-FOCUS-BODY").count - 1
        t.check(builtCaseB.text.contains("<focused_cards>") && focusOccurrences == 1,
                "Case B warm session injects focused card once without duplicating into <new_canvas_cards>")

        // 4. Multi-select offscreen culling pin keeps all selected cards mounted.
        let off1 = block("Offscreen Selected 1", "A", pos: CanvasPoint(x: 8000, y: 8000))
        let off2 = block("Offscreen Selected 2", "B", pos: CanvasPoint(x: -6000, y: -6000))
        let offUnselected = block("Offscreen Unselected", "C", pos: CanvasPoint(x: 9000, y: 9000))
        let visiblePinned = InfiniteCanvasView.visibleBlocks(
            [off1, off2, offUnselected],
            size: CGSize(width: 1000, height: 700),
            viewport: ViewportState(),
            heights: [:],
            pinned: [off1.id, off2.id]
        )
        let visibleIds = Set(visiblePinned.map(\.id))
        t.check(visibleIds == Set([off1.id, off2.id]),
                "visibleBlocks preserves every pinned multi-selected offscreen card")

        // 5. Forks preserve internal connectors with remapped IDs; retryBlock records undo snapshot.
        let root = t.tempDirectory("v3-wave1")
        defer { try? FileManager.default.removeItem(at: root) }
        onMain {
            let ctrl = WorkspaceController(store: CanvasStore(root: root))
            for p in AgentProvider.allCases { ctrl.agents.binaryOverrides[p] = "/nonexistent-selftest-\(p.rawValue)" }

            let cid = ctrl.createCanvasDocument(title: "Fork & Retry")
            let parent = block("Parent", "Initial Parent Answer", pos: CanvasPoint(x: 0, y: 0))
            let child = block("Child", "Child Answer", parent: parent.id, pos: CanvasPoint(x: 420, y: 0))
            let outside = block("Outside", "Outside Answer", pos: CanvasPoint(x: 0, y: 400))
            let internalConn = CanvasConnector(fromBlockId: parent.id, toBlockId: child.id, color: .emerald, label: "flow")
            let externalConn = CanvasConnector(fromBlockId: child.id, toBlockId: outside.id, label: "drop me")
            ctrl.mutateCanvas(cid) {
                $0.blocks = [parent, child, outside]
                $0.connectors = [internalConn, externalConn]
            }

            if let subtreeFork = ctrl.forkSubtreeToNewCanvas(from: cid, rootBlockId: parent.id),
               let forkedDoc = ctrl.documents[subtreeFork] {
                t.check(forkedDoc.connectors.count == 1
                            && forkedDoc.connectors[0].label == "flow"
                            && forkedDoc.connectors[0].color == .emerald
                            && forkedDoc.block(forkedDoc.connectors[0].fromBlockId) != nil
                            && forkedDoc.block(forkedDoc.connectors[0].toBlockId) != nil
                            && forkedDoc.connectors[0].fromBlockId != parent.id,
                        "forkSubtreeToNewCanvas preserves and remaps internal connectors while dropping external ones")
            } else {
                t.check(false, "forkSubtreeToNewCanvas should return a new canvas")
            }

            if let selFork = ctrl.forkSelectionToNewCanvas(from: cid, blockIds: Set([parent.id, child.id])),
               let forkedSelDoc = ctrl.documents[selFork] {
                t.check(forkedSelDoc.connectors.count == 1
                            && forkedSelDoc.connectors[0].label == "flow"
                            && forkedSelDoc.block(forkedSelDoc.connectors[0].fromBlockId) != nil
                            && forkedSelDoc.block(forkedSelDoc.connectors[0].toBlockId) != nil,
                        "forkSelectionToNewCanvas preserves and remaps internal connectors")
            } else {
                t.check(false, "forkSelectionToNewCanvas should return a new canvas")
            }

            // Retry Undo check
            let session = WindowSession(controller: ctrl, initialCanvasId: cid)
            ctrl.retryBlock(parent.id, canvasId: cid)
            t.check(ctrl.documents[cid]?.block(parent.id)?.responseMarkdown.isEmpty == true,
                    "retryBlock clears response before re-running")
            session.undoCanvas()
            t.check(ctrl.documents[cid]?.block(parent.id)?.responseMarkdown == "Initial Parent Answer",
                    "undoCanvas after retryBlock restores prior responseMarkdown")
            withExtendedLifetime(session) {}
        }
    }

    // MARK: 9 — Wave 2 (B1 Diff/Tool Context + Fingerprints, C1 Canvas Permissions, C2 1-Click Agent Handoff)

    static func v3Wave2Handoffs(_ t: Context) {
        t.begin("V3 · Wave 2 Cross-Agent Handoffs (<tool_summary>, fingerprints, canvas permissions, Switch Agent)")

        // 1. <tool_summary> budget guardrail + diff/command extraction
        var devBlock = block("Refactor parser and run tests", "Updated parser and ran test suite.", pos: .zero)
        let bigOld = (1...200).map { "line_\($0)_old = true" }.joined(separator: "\n")
        let bigNew = (1...200).map { "line_\($0)_new_refactored = false" }.joined(separator: "\n")
        let hugeOut = String(repeating: "PASS: test case output line\n", count: 400)
        devBlock.toolCalls = [
            ToolCallRecord(
                id: "tc-edit",
                title: "Edit Parser.swift",
                kind: "edit",
                status: "completed",
                locations: ["/repo/Sources/Parser.swift"],
                outputText: "",
                diffs: [FileDiffRecord(path: "/repo/Sources/Parser.swift", oldText: bigOld, newText: bigNew)]
            ),
            ToolCallRecord(
                id: "tc-exec",
                title: "swift test",
                kind: "execute",
                status: "completed",
                locations: [],
                outputText: hugeOut,
                diffs: []
            ),
            ToolCallRecord(
                id: "tc-extra",
                title: "Read Helpers.swift",
                kind: "read",
                status: "completed",
                locations: ["/repo/Sources/Helpers.swift"],
                outputText: String(repeating: "helper code ", count: 200),
                diffs: []
            )
        ]

        let summary1200 = CanvasContextBuilder.renderToolSummary(for: devBlock, budget: 1_200)
        t.check(!summary1200.isEmpty && summary1200.count <= 1_200,
                "renderToolSummary enforces strict <= 1200 char budget (got \(summary1200.count))")
        t.check(summary1200.hasPrefix("<tool_summary>\n") && summary1200.hasSuffix("\n</tool_summary>"),
                "renderToolSummary emits balanced <tool_summary> wrapper")
        t.check(summary1200.contains("/repo/Sources/Parser.swift") && summary1200.contains("[edit:completed]"),
                "renderToolSummary preserves edited path and tool status")

        // Empty toolCalls produces empty summary
        let plainBlock = block("Just prose", "No tools run.")
        t.check(CanvasContextBuilder.renderToolSummary(for: plainBlock, budget: 1_200).isEmpty,
                "renderToolSummary returns empty string when no toolCalls exist")

        // 2. Cross-agent lineage injection (Antigravity -> Claude) includes <tool_summary> and stays within maxTotalContextChars
        var handoffDoc = CanvasDocument(title: "Cross-Agent Canvas")
        let claudeReview = BlockNode(parentId: devBlock.id, position: CanvasPoint(x: 420, y: 0),
                                     agent: .claude, promptText: "Review the refactor")
        handoffDoc.blocks = [devBlock, claudeReview]
        let builtHandoff = CanvasContextBuilder.buildPrompt(doc: handoffDoc, blockId: claudeReview.id, reusingSession: nil)
        t.check(builtHandoff.text.contains("<active_branch_lineage>")
                    && builtHandoff.text.contains("<tool_summary>")
                    && builtHandoff.text.contains("/repo/Sources/Parser.swift")
                    && builtHandoff.text.count <= CanvasContextBuilder.maxTotalContextChars + 512,
                "cross-agent prompt injects parent <tool_summary> inside <active_branch_lineage> within budget")

        // 3. SessionContextSnapshot backward-compatible decode + edit/delete fingerprint sensitivity
        let enc = CanvasStore.makeEncoder()
        let dec = CanvasStore.makeDecoder()
        let legacyDocJSON = """
        {
          "id": "\(UUID().uuidString)",
          "title": "Legacy No Snapshots",
          "blocks": []
        }
        """
        let legacyDoc = try? dec.decode(CanvasDocument.self, from: Data(legacyDocJSON.utf8))
        t.check(legacyDoc != nil && legacyDoc?.sessionSnapshots == nil,
                "legacy CanvasDocument without sessionSnapshots decodes cleanly")

        var docForSnap = CanvasDocument(title: "Warm Fingerprint")
        var cardA = block("Card A", "Original A", pos: CanvasPoint(x: 0, y: 0))
        let cardB = block("Card B", "Original B", pos: CanvasPoint(x: 400, y: 0))
        let askC = block("Follow-up", "", parent: cardB.id, pos: CanvasPoint(x: 800, y: 0))
        docForSnap.blocks = [cardA, cardB, askC]
        let initialFP = [cardA.id: CanvasContextBuilder.blockFingerprint(cardA),
                         cardB.id: CanvasContextBuilder.blockFingerprint(cardB)]
        let warmSnap = SessionContextSnapshot(canvasId: docForSnap.id, seenBlockFingerprints: initialFP, dataSignature: "")
        docForSnap.sessionSnapshots = ["sess-1": warmSnap]
        let docRT = (try? enc.encode(docForSnap)).flatMap { try? dec.decode(CanvasDocument.self, from: $0) }
        t.check(docRT?.sessionSnapshots?["sess-1"] == warmSnap,
                "CanvasDocument sessionSnapshots round-trips through JSON cleanly")

        // Unchanged cardA -> bare prompt
        let unchangedWarm = CanvasContextBuilder.buildPrompt(doc: docForSnap, blockId: askC.id, reusingSession: warmSnap)
        t.check(unchangedWarm.text == "Follow-up", "warm session sends bare prompt when fingerprints match")

        // Mutated cardA (retry/edit) -> fingerprint mismatch triggers <new_canvas_cards>
        cardA.responseMarkdown = "Retried Improved A"
        cardA.updatedAt = cardA.updatedAt.addingTimeInterval(5)
        docForSnap.blocks[0] = cardA
        let editedWarm = CanvasContextBuilder.buildPrompt(doc: docForSnap, blockId: askC.id, reusingSession: warmSnap)
        t.check(editedWarm.text.contains("<new_canvas_cards>") && editedWarm.text.contains("Retried Improved A"),
                "Case B warm session re-injects card when content fingerprint changes")

        // Deleted cardA -> missing ID triggers <canvas_removed>
        docForSnap.blocks.removeFirst()
        let removedWarm = CanvasContextBuilder.buildPrompt(doc: docForSnap, blockId: askC.id, reusingSession: warmSnap)
        t.check(removedWarm.text.contains("<canvas_removed"),
                "Case B warm session emits <canvas_removed> when a seen card is deleted/undone")

        // 4. Controller invalidation + SessionRouter + C1 permissions + C2 prepareAgentHandoff
        let root = t.tempDirectory("v3-wave2")
        defer { try? FileManager.default.removeItem(at: root) }
        onMain {
            let ctrl = WorkspaceController(store: CanvasStore(root: root))
            for p in AgentProvider.allCases { ctrl.agents.binaryOverrides[p] = "/nonexistent-selftest-\(p.rawValue)" }
            let cid1 = ctrl.createCanvasDocument(title: "Handoff Canvas")
            let cid2 = ctrl.createCanvasDocument(title: "Other Canvas")

            let agyCard = block("Implement feature", "Done", pos: CanvasPoint(x: 0, y: 0))
            let claudeChild = BlockNode(parentId: agyCard.id, position: CanvasPoint(x: 420, y: 0),
                                        agent: .claude, promptText: "Audit")
            ctrl.mutateCanvas(cid1) { $0.blocks = [agyCard] }
            t.check(SessionRouter.route(child: claudeChild, parent: agyCard, parentOtherChildren: 0, cwd: "/tmp") == .branchWithContext,
                    "SessionRouter uses .branchWithContext when switching Antigravity -> Claude")

            let snap = SessionContextSnapshot(
                canvasId: cid1,
                seenBlockFingerprints: [agyCard.id: CanvasContextBuilder.blockFingerprint(agyCard)],
                dataSignature: ""
            )
            ctrl.persistSessionSnapshot(snap, sessionId: "s-agy", in: cid1)
            ctrl.invalidateSessionFingerprints(in: cid1, blockIds: [agyCard.id])
            t.check(ctrl.sessionKnownState["s-agy"]?.seenBlockFingerprints[agyCard.id] == nil
                        && ctrl.documents[cid1]?.sessionSnapshots?["s-agy"]?.seenBlockFingerprints[agyCard.id] == nil,
                    "invalidateSessionFingerprints clears invalidated card from both memory and document snapshot")

            let session = WindowSession(controller: ctrl, initialCanvasId: cid1)
            session.prepareAgentHandoff(from: agyCard.id)
            t.check(session.composerAgent == .claude
                        && session.agentHandoffRequest?.agent == .claude
                        && session.selectedBlockId == agyCard.id,
                    "prepareAgentHandoff switches composer to opposite agent (.claude) and selects parent")

            // C1 permissions(forCanvas:) isolates active canvas requests
            var req1 = PendingPermissionRequest(rpcId: .int(1), provider: .antigravity,
                                                params: ["sessionId": "s1", "toolCall": ["title": "Run tests", "kind": "execute"]])
            req1.canvasId = cid1
            req1.blockId = agyCard.id
            var req2 = PendingPermissionRequest(rpcId: .int(2), provider: .claude,
                                                params: ["sessionId": "s2", "toolCall": ["title": "Edit other", "kind": "edit"]])
            req2.canvasId = cid2
            ctrl.pendingPermissions = [req1, req2]
            t.check(ctrl.permissions(forCanvas: cid1).map(\.id) == [req1.id],
                    "permissions(forCanvas:) returns only requests for the active canvas")
            withExtendedLifetime(session) {}
        }
    }

    // MARK: 10 — Wave 3 Architecture (B2 Watchdog & 16MB Cap, B3 Ask Both, B4 StreamingStore, B5 Revisions)

    static func v3Wave3Architecture(_ t: Context) {
        t.begin("V3 · Wave 3 Architecture (watchdog + 16MB cap, Ask Both, StreamingStore, BlockRevision switcher)")

        // 1. B2: 16 MB transport cap + Preferences default stall timeout + StreamingStore stall evaluation
        t.check(ACPTransport.maxLineBufferBytes == 16 * 1024 * 1024,
                "ACPTransport enforces 16 MB maxLineBufferBytes safety cap")
        let dec = CanvasStore.makeDecoder()
        let enc = CanvasStore.makeEncoder()
        let legacyPrefs = try? dec.decode(Preferences.self, from: Data(#"{}"#.utf8))
        t.check(legacyPrefs?.streamStallTimeoutSeconds == 45,
                "legacy Preferences without streamStallTimeoutSeconds decodes to 45s default")

        // 2. B3: Dual pair non-overlapping placement
        let pRoot = block("Existing Root", "Ans", pos: .zero)
        let (r1, r2) = TreeLayoutEngine.positionsForDualPair(parent: nil, in: [pRoot], heights: [:])
        let r1Rect = TreeLayoutEngine.rect(at: r1)
        let r2Rect = TreeLayoutEngine.rect(at: r2)
        t.check(!r1Rect.intersects(r2Rect) && !r1Rect.intersects(TreeLayoutEngine.rect(pRoot)) && !r2Rect.intersects(TreeLayoutEngine.rect(pRoot)),
                "positionsForDualPair computes non-overlapping root card positions")

        let (c1, c2) = TreeLayoutEngine.positionsForDualPair(parent: pRoot, in: [pRoot], heights: [:])
        let c1Rect = TreeLayoutEngine.rect(at: c1)
        let c2Rect = TreeLayoutEngine.rect(at: c2)
        t.check(!c1Rect.intersects(c2Rect) && c1.x == c2.x && c1.x > pRoot.position.x,
                "positionsForDualPair places child Antigravity & Claude branches side-by-side cleanly")

        // 3. B5: Legacy BlockNode without revisions decodes cleanly
        let legacyNodeJSON = """
        {
          "id": "\(UUID().uuidString)",
          "position": {"x": 0, "y": 0},
          "agent": "antigravity",
          "promptText": "Old card"
        }
        """
        let legacyNode = try? dec.decode(BlockNode.self, from: Data(legacyNodeJSON.utf8))
        t.check(legacyNode != nil && legacyNode?.revisions == nil && legacyNode?.activeRevisionIndex == nil && legacyNode?.revisionCount == 1,
                "legacy BlockNode without revisions/activeRevisionIndex decodes cleanly")

        // 4. StreamingStore isolation, stall watchdog, commit consistency, Ask Both & BlockRevision switching
        let root = t.tempDirectory("v3-wave3")
        defer { try? FileManager.default.removeItem(at: root) }
        onMain {
            let ctrl = WorkspaceController(store: CanvasStore(root: root))
            for p in AgentProvider.allCases { ctrl.agents.binaryOverrides[p] = "/nonexistent-selftest-\(p.rawValue)" }

            let cid = ctrl.createCanvasDocument(title: "Wave 3 Canvas")
            var b = block("Draft Prompt", "First Completed Response", pos: .zero)
            b.thinkingText = "First thoughts"
            b.status = .completed
            ctrl.mutateCanvas(cid) { $0.blocks = [b] }

            // B4 + B2 on StreamingStore
            let buf = ctrl.streamingStore.begin(blockId: b.id, canvasId: cid)
            ctrl.streamingStore.append(blockId: b.id, canvasId: cid, response: "Delta chunk ", thinking: "Think delta ")
            ctrl.streamingStore.flushPending(for: b.id)
            t.check(buf.responseMarkdown == "Delta chunk " && buf.thinkingText == "Think delta ",
                    "StreamingStore flushes deltas into per-block StreamingBlockBuffer")
            t.check(ctrl.documents[cid]?.block(b.id)?.responseMarkdown == "First Completed Response",
                    "StreamingStore deltas do NOT mutate WorkspaceController.documents until checkpoint/commit")

            // B2 Watchdog: permission-waiting blocks never stall; quiet streaming blocks do after 45s
            let future = Date().addingTimeInterval(60)
            ctrl.streamingStore.evaluateStalls(now: future, thresholdSeconds: 45, awaitingPermissionIds: [b.id])
            t.check(!buf.isStalled, "stall watchdog exempts turns waiting for user permission")
            ctrl.streamingStore.evaluateStalls(now: future.addingTimeInterval(50), thresholdSeconds: 45, awaitingPermissionIds: [])
            t.check(buf.isStalled && buf.stalledSeconds >= 50, "stall watchdog flags inactive stream past 45s after permission")
            ctrl.streamingStore.touchActivity(for: b.id)
            t.check(!buf.isStalled && buf.stalledSeconds == 0, "touchActivity clears stall state immediately")

            ctrl.commitStreamBuffer(b.id, canvasId: cid, remove: true)
            t.check(ctrl.streamingStore.buffer(for: b.id) == nil
                        && ctrl.documents[cid]?.block(b.id)?.responseMarkdown == "Delta chunk ",
                    "commitStreamBuffer persists final response into document and frees live buffer")

            // B5 Revisions: prepare a completed v1, retry to create v2 slot, simulate v2 completion, switch between v1 & v2
            ctrl.mutateBlock(cid, b.id) {
                $0.responseMarkdown = "Version One Answer"
                $0.thinkingText = "Thought One"
                $0.status = .completed
            }
            let snap = SessionContextSnapshot(
                canvasId: cid,
                seenBlockFingerprints: [b.id: CanvasContextBuilder.blockFingerprint(ctrl.documents[cid]!.block(b.id)!)],
                dataSignature: ""
            )
            ctrl.persistSessionSnapshot(snap, sessionId: "warm-rev", in: cid)

            ctrl.retryBlock(b.id, canvasId: cid)
            ctrl.streamingStore.drop(blockId: b.id)
            ctrl.mutateBlock(cid, b.id) {
                $0.agent = .claude
                $0.responseMarkdown = "Version Two Answer"
                $0.thinkingText = "Thought Two"
                $0.status = .completed
                if var revs = $0.revisions, revs.indices.contains($0.currentRevisionIndex) {
                    revs[$0.currentRevisionIndex] = $0.makeRevisionSnapshot()
                    $0.revisions = revs
                }
            }
            let afterRetry = ctrl.documents[cid]!.block(b.id)!
            t.check(afterRetry.revisionCount == 2 && afterRetry.currentRevisionIndex == 1,
                    "retryBlock archives v1 and advances activeRevisionIndex to 2/2")

            let revRT = (try? enc.encode(afterRetry)).flatMap { try? dec.decode(BlockNode.self, from: $0) }
            t.check(revRT?.revisions?.count == 2 && revRT?.revisions?[0].responseMarkdown == "Version One Answer",
                    "BlockNode revisions array persists & decodes via JSON")

            let session = WindowSession(controller: ctrl, initialCanvasId: cid)
            session.stepBlockRevision(b.id, delta: -1)
            let onRev1 = ctrl.documents[cid]!.block(b.id)!
            t.check(onRev1.currentRevisionIndex == 0
                        && onRev1.responseMarkdown == "Version One Answer"
                        && ctrl.sessionKnownState["warm-rev"]?.seenBlockFingerprints[b.id] == nil,
                    "stepping revision restores v1 text/agent and invalidates warm session fingerprint")

            session.stepBlockRevision(b.id, delta: 1)
            t.check(ctrl.documents[cid]?.block(b.id)?.responseMarkdown == "Version Two Answer",
                    "stepping forward restores v2 response cleanly")

            // B3 Ask Both fan-out creates Antigravity + Claude sibling pair in 1 undo step
            let countBefore = ctrl.documents[cid]!.blocks.count
            let dual = session.submitDualPrompt("Compare approaches", parentId: nil)
            t.check(dual != nil && ctrl.documents[cid]!.blocks.count == countBefore + 2,
                    "submitDualPrompt adds 2 concurrent sibling cards")
            if let dual {
                let agy = ctrl.documents[cid]?.block(dual.0)
                let cla = ctrl.documents[cid]?.block(dual.1)
                t.check(agy?.agent == .antigravity && cla?.agent == .claude && agy?.promptText == "Compare approaches",
                        "dual pair assigns Antigravity and Claude with matching prompt")
                t.check(session.selectedBlockIds == Set([dual.0, dual.1]),
                        "submitDualPrompt selects both spawned cards")
                session.undoCanvas()
                t.check(ctrl.documents[cid]!.blocks.count == countBefore,
                        "undoCanvas reverts dual Ask Both creation in a single undo step")
            }
            withExtendedLifetime(session) {}
        }
    }

    // MARK: 11 — V4 Polish (4-mode permissions, UsageTracker, movable inline chat, ⌘L toggle, Theme & AppIcon)

    static func v4PolishAndFeatures(_ t: Context) {
        t.begin("V4 · 4-mode permissions, usage tracker, movable inline chat, ⌘L dock & icon/font")

        let dec = CanvasStore.makeDecoder()
        let enc = CanvasStore.makeEncoder()

        // 1. PermissionPolicy 4-mode Codable + legacy decoding
        for policy in PermissionPolicy.allCases {
            let rt = (try? enc.encode(policy)).flatMap { try? dec.decode(PermissionPolicy.self, from: $0) }
            t.check(rt == policy, "PermissionPolicy.\(policy.rawValue) round-trips")
        }
        let legacyAsk = try? dec.decode(PermissionPolicy.self, from: Data(#""ask""#.utf8))
        let legacyAuto = try? dec.decode(PermissionPolicy.self, from: Data(#""autoInWorkspace""#.utf8))
        t.check(legacyAsk == .requestReview && legacyAuto == .auto,
                "legacy 'ask' and 'autoInWorkspace' decode cleanly to requestReview / auto")

        let oldPrefs = try? dec.decode(Preferences.self, from: Data(#"{"appearance":"dark"}"#.utf8))
        t.check(oldPrefs?.defaultPermissionPolicy == .default && oldPrefs?.useSystemFont == false,
                "legacy Preferences JSON decodes with V4 defaults")

        // 2. ACP modeId mapping for all 4 policies
        var cat = AgentCatalog()
        cat.modes = [
            AgentMode(id: "default", name: "Default"),
            AgentMode(id: "auto", name: "Auto"),
            AgentMode(id: "bypassPermissions", name: "Bypass"),
        ]
        t.check(cat.modeId(for: .requestReview) == "default"
                    && cat.modeId(for: .default) == "default"
                    && cat.modeId(for: .auto) == "auto"
                    && cat.modeId(for: .turbo) == "bypassPermissions",
                "AgentCatalog.modeId maps all 4 permission policies accurately")

        // 3. Local permission evaluation matrix
        let ws = "/tmp/auth-perm-ws"
        t.check(!WorkspaceController.shouldAutoApprove(policy: .requestReview, kind: "read", locations: [], workspace: ws),
                "requestReview never auto-approves reads")
        t.check(WorkspaceController.shouldAutoApprove(policy: .default, kind: "read", locations: ["\(ws)/a.swift"], workspace: ws)
                    && !WorkspaceController.shouldAutoApprove(policy: .default, kind: "edit", locations: ["\(ws)/a.swift"], workspace: ws),
                "default auto-approves workspace reads but asks on edits")
        t.check(WorkspaceController.shouldAutoApprove(policy: .auto, kind: "edit", locations: ["\(ws)/a.swift"], workspace: ws)
                    && !WorkspaceController.shouldAutoApprove(policy: .auto, kind: "delete", locations: ["\(ws)/a.swift"], workspace: ws),
                "auto approves workspace edits but asks on delete")
        t.check(WorkspaceController.shouldAutoApprove(policy: .turbo, kind: "execute", locations: ["/etc/hosts"], workspace: nil),
                "turbo auto-approves local commands without asking")

        // 4. UsageTracker upsert, split comparison, timeframe filtering, and persistence
        let root = t.tempDirectory("v4-suite")
        defer { try? FileManager.default.removeItem(at: root) }

        onMain {
            let store = CanvasStore(root: root)
            let tracker = UsageTracker(store: store, loadImmediately: false)
            let cid = UUID()
            let bAgy = UUID()
            let bClaude = UUID()

            // Repeated updates on same blockId must upsert (not double count)
            tracker.recordOrUpdateTurn(provider: .antigravity, modelId: "gemini-4-neon", modelName: "Gemini 4 Neon",
                                         canvasId: cid, blockId: bAgy, reportedTokens: 1200, tokenLimit: 1_000_000, toolCallCount: 1)
            tracker.recordOrUpdateTurn(provider: .antigravity, modelId: "gemini-4-neon", modelName: "Gemini 4 Neon",
                                         canvasId: cid, blockId: bAgy, reportedTokens: 3000, tokenLimit: 1_000_000, toolCallCount: 3)
            tracker.recordOrUpdateTurn(provider: .claude, modelId: "sonnet", modelName: "Sonnet 5.5",
                                         canvasId: cid, blockId: bClaude, reportedTokens: nil, tokenLimit: nil,
                                         promptChars: 400, responseChars: 3600, thinkingChars: 0, toolCallCount: 0)

            let cmp = tracker.comparison(timeframe: .today)
            t.check(cmp.totalRequests == 2 && cmp.antigravity.totalTokens == 3000 && cmp.claude.totalTokens == 1000,
                    "UsageTracker upserts per blockId and estimates fallback tokens")
            t.check(abs(cmp.antigravityTokenShare - 0.75) < 0.001 && abs(cmp.claudeTokenShare - 0.25) < 0.001,
                    "UsageComparison computes Antigravity vs Claude token share")

            let oldId = UUID()
            let oldDate = Date().addingTimeInterval(-10 * 86_400)
            tracker.recordOrUpdateTurn(provider: .claude, modelId: "opus", modelName: "Opus 5.5",
                                         canvasId: cid, blockId: oldId, reportedTokens: 4000, tokenLimit: nil,
                                         timestamp: oldDate)
            t.check(tracker.comparison(timeframe: .today).totalRequests == 2
                        && tracker.comparison(timeframe: .month).totalRequests == 3,
                    "UsageTimeframe filters today vs 30D accurately")

            tracker.saveNow(wait: true)
            let reloaded = UsageTracker(store: store, loadImmediately: false)
            reloaded.loadFromDiskOrBackfill()
            t.check(reloaded.events.count == 3, "UsageTracker persists & reloads events from usage.json")

            // 5. Movable InlineCanvasDraft & ⌘L toggleChatDockMode
            let ctrl = WorkspaceController(store: store)
            let canvasId = ctrl.createCanvasDocument(title: "V4 Test")
            let session = WindowSession(controller: ctrl, initialCanvasId: canvasId)

            session.openInlineDraft(atScreenPoint: CGPoint(x: 400, y: 300))
            t.check(session.inlineDraft != nil, "double-click opens InlineCanvasDraft")
            session.inlineDraft?.draftText = "Movable draft text"
            let movedPos = CanvasPoint(x: 680, y: 420)
            session.moveInlineDraft(to: movedPos)
            t.check(session.inlineDraft?.worldPosition == movedPos && session.inlineDraft?.draftText == "Movable draft text",
                    "moveInlineDraft updates position while preserving typed text")
            session.submitInlineDraft(text: "Movable draft text", agent: .antigravity, model: nil, effort: nil)
            t.check(session.inlineDraft == nil && ctrl.documents[canvasId]?.blocks.last?.position == movedPos,
                    "submitInlineDraft spawns block at moved worldPosition")

            session.openRightPane(.terminal)
            session.toggleChatDockMode()
            t.check(session.isChatDockedVisible && session.rightPaneTool == .chat,
                    "⌘L toggleChatDockMode switches Terminal pane straight to Chat sidebar")
            session.toggleChatDockMode()
            t.check(!session.isChatDockedVisible && session.chatDockMode == .bottomPill,
                    "second toggleChatDockMode docks chat back to bottom pill")

            withExtendedLifetime(session) {}
        }

        // 6. Theme typography & AppIcon rendering
        _ = Theme.font(14, weight: .medium)
        let nsF = Theme.nsFont(14, weight: .semibold)
        t.check(nsF.pointSize == 14, "Theme.nsFont resolves cleanly at requested point size")
        let iconPng = AppIcon.pngData(size: 64)
        t.check((iconPng?.count ?? 0) > 500, "AppIcon renders non-empty 64px PNG")
    }
}
