import Foundation

/// Headless verification suite: `Auth --self-test <phase1|phase2|phase3|phase5|v2|live|all>`.
public enum SelfTestRunner {
    final class Context: @unchecked Sendable {
        var passed = 0
        var failed = 0
        var section = ""

        func begin(_ name: String) {
            section = name
            print("\n▶︎ \(name)")
        }

        func check(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #fileID, line: UInt = #line) {
            if condition() {
                passed += 1
                print("  ✓ \(message)")
            } else {
                failed += 1
                print("  ✗ \(message)   [\(file):\(line)]")
            }
        }

        func tempDirectory(_ label: String) -> URL {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("auth-selftest-\(label)-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
    }

    public static func runAndExit(phase: String) -> Never {
        let ctx = Context()
        let phases: [String]
        switch phase {
        case "all": phases = ["phase1", "phase2", "phase3", "phase5", "v2", "v3", "v5", "codex", "personal", "auto"]
        default: phases = [phase]
        }
        Task.detached {
            for p in phases {
                switch p {
                case "phase1": runPhase1(ctx)
                case "phase2": await runPhase2(ctx)
                case "phase3": runPhase3(ctx)
                case "phase5": runPhase5(ctx)
                case "v2": runPhaseV2(ctx)
                case "v3": runPhaseV3(ctx)
                case "v5": runPhaseV5(ctx)
                case "codex": await runCodex(ctx)
                case "personal": await runPersonal(ctx)
                case "auto": await runAuto(ctx)
                case "codex-import": await runCodexImport(ctx)
                case "live": await runLive(ctx)
                default:
                    print("Unknown self-test phase '\(p)'. Use phase1, phase2, phase3, phase5, v2, v3, v5, codex, codex-import, personal, auto, live or all.")
                    exit(2)
                }
            }
            print("\n\(ctx.failed == 0 ? "PASS" : "FAIL") — \(ctx.passed) passed, \(ctx.failed) failed (\(phases.joined(separator: ", ")))")
            exit(ctx.failed == 0 ? 0 : 1)
        }
        dispatchMain()
    }

    // MARK: Phase 1 — persistence

    static func runPhase1(_ t: Context) {
        t.begin("Phase 1 — models & atomic persistence")
        let root = t.tempDirectory("p1")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CanvasStore(root: root)

        var doc = CanvasDocument(title: "Physics Study")
        doc.workspacePath = "/tmp/example"
        doc.permissionPolicy = .autoInWorkspace
        var rootBlock = BlockNode(position: .zero, agent: .antigravity, modelId: "gemini-4-neon", promptText: "Explain entropy")
        rootBlock.responseMarkdown = "## Entropy\n\nA measure of **disorder**."
        rootBlock.toolCalls = [ToolCallRecord(id: "t1", title: "Read file", kind: "read", status: "completed",
                                              locations: ["/tmp/example/a.txt"], outputText: "ok",
                                              diffs: [FileDiffRecord(path: "/tmp/example/a.txt", oldText: "a", newText: "b")])]
        rootBlock.status = .completed
        rootBlock.customWidth = 520
        rootBlock.cardColor = .emerald
        let child = BlockNode(parentId: rootBlock.id, position: CanvasPoint(x: 420, y: 0), agent: .claude, promptText: "And in information theory?")
        doc.blocks = [rootBlock, child]

        do {
            try store.saveCanvas(doc)
            try store.saveIndex([doc.summary])
            t.check(true, "saveCanvas + saveIndex succeed")
        } catch {
            t.check(false, "save threw: \(error)")
        }

        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: store.canvasesDir.path))?
            .filter { $0.hasSuffix(".tmp") } ?? []
        t.check(leftovers.isEmpty, "no .tmp files left behind after atomic write")

        let reloaded = store.loadCanvas(doc.id)
        t.check(reloaded != nil, "canvas reloads from disk")
        if let r = reloaded {
            t.check(r.blocks.count == 2, "block count round-trips")
            t.check(r.title == doc.title && r.workspacePath == doc.workspacePath && r.permissionPolicy == .autoInWorkspace,
                    "canvas metadata round-trips")
            t.check(r.blocks[0].toolCalls.first?.diffs.first?.newText == "b", "tool calls + diffs round-trip")
            t.check(r.blocks[1].parentId == rootBlock.id, "parent links round-trip")
            t.check(r.blocks[0].customWidth == 520 && r.blocks[0].cardColor == .emerald, "customWidth + cardColor round-trip")
            t.check(r.blocks[1].customWidth == nil && r.blocks[1].cardColor == .default, "unset width/color stay default")
            t.check(abs(r.createdAt.timeIntervalSince(doc.createdAt)) < 1, "ISO-8601 dates round-trip")
        }

        // Overwrite (replaceItemAt path)
        doc.title = "Renamed"
        try? store.saveCanvas(doc)
        t.check(store.loadCanvas(doc.id)?.title == "Renamed", "atomic overwrite replaces existing file")

        let index = store.loadIndex()
        t.check(index.count == 1 && index.first?.blockCount == 2, "index.json lists canvas with block count")

        // Index rebuild when missing
        try? FileManager.default.removeItem(at: store.indexURL)
        t.check(store.loadIndex().first?.id == doc.id, "index rebuilds by scanning canvases/ when missing")

        // Tolerant decoding of older/partial documents
        let partial = #"{"id":"\#(UUID().uuidString)","title":"Old","blocks":[{"promptText":"hi","agent":"claude","position":{"x":1,"y":2}}]}"#
        let decoded = try? CanvasStore.makeDecoder().decode(CanvasDocument.self, from: Data(partial.utf8))
        t.check(decoded?.blocks.first?.status == .idle && decoded?.permissionPolicy == .ask, "partial JSON decodes with defaults")
        t.check(decoded?.blocks.first?.customWidth == nil && decoded?.blocks.first?.cardColor == .default,
                "pre-upgrade JSON (no customWidth/cardColor) decodes with default width & color")
        let future = #"{"id":"\#(UUID().uuidString)","blocks":[{"promptText":"x","agent":"antigravity","cardColor":"chartreuse","customWidth":"wide"}]}"#
        let futureDoc = try? CanvasStore.makeDecoder().decode(CanvasDocument.self, from: Data(future.utf8))
        t.check(futureDoc?.blocks.first?.cardColor == .default && futureDoc?.blocks.first?.customWidth == nil,
                "unknown color / malformed width fall back instead of failing the canvas")

        // Scratch dir
        let scratch = store.scratchDirectory(for: doc.id)
        var isDir: ObjCBool = false
        t.check(FileManager.default.fileExists(atPath: scratch.path, isDirectory: &isDir) && isDir.boolValue,
                "scratch directory created on demand")
        t.check((try? FileManager.default.contentsOfDirectory(atPath: scratch.path))?.isEmpty == true, "scratch directory is empty")

        // Preferences
        var prefs = Preferences()
        prefs.appearance = .dark
        prefs.binaryOverrides["claude"] = "/custom/claude-agent-acp"
        prefs.terminalVisible = true
        prefs.terminalWidth = 512
        try? store.savePreferences(prefs)
        t.check(store.loadPreferences() == prefs, "preferences round-trip (incl. terminal visibility & width)")
        let oldPrefs = try? JSONDecoder().decode(Preferences.self, from: Data(#"{"appearance":"dark","terminalWidth":99999}"#.utf8))
        t.check(oldPrefs?.terminalVisible == false && oldPrefs?.terminalWidth == Preferences.terminalMaxWidth,
                "terminal prefs default/clamp when missing or out of range")

        store.deleteCanvas(doc.id)
        t.check(store.loadCanvas(doc.id) == nil, "deleteCanvas removes the document")
        t.check(!FileManager.default.fileExists(atPath: scratch.path), "deleteCanvas removes the empty scratch dir")
    }

}
