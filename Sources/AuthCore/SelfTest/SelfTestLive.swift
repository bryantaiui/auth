import Foundation

/// `Auth --self-test live`: real turns through `WorkspaceController` (costs a few small prompts).
extension SelfTestRunner {
    static func runLive(_ t: Context) async {
        t.begin("Live — end-to-end turns through WorkspaceController")
        let root = t.tempDirectory("live-store")
        let ws = t.tempDirectory("live-ws")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: ws)
        }
        let (ctl, session) = await MainActor.run { () -> (WorkspaceController, WindowSession) in
            let c = WorkspaceController(store: CanvasStore(root: root))
            let s = WindowSession(controller: c, initialCanvasId: c.initialCanvasId())
            c.mutateCanvas(s.activeCanvasId) {
                $0.workspacePath = ws.path
                $0.permissionPolicy = .autoInWorkspace
            }
            return (c, s)
        }

        func block(_ id: UUID?) async -> BlockNode? {
            await MainActor.run { id.flatMap { session.activeCanvas?.block($0) } }
        }
        func waitDone(_ id: UUID?, timeout: TimeInterval = 240) async {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if let b = await block(id), !b.status.isActive { return }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        func submit(_ text: String, parent: UUID?, agent: AgentProvider = .antigravity, model: String? = nil, effort: String? = "low") async -> UUID? {
            await MainActor.run { session.submitPrompt(text, parentId: parent, agent: agent, model: model, effort: effort) }
        }

        // 1) Root turn, auto-approved edit inside the workspace.
        let rootId = await submit("Create a file named hello.txt in the current working directory containing exactly: hi\nUse your file-writing tool, then reply with one short sentence.", parent: nil)
        await waitDone(rootId)
        let r = await block(rootId)
        t.check(r?.status == .completed, "root turn completed (\(r?.status.rawValue ?? "nil") \(r?.errorMessage ?? ""))")
        t.check(!(r?.responseMarkdown.isEmpty ?? true), "streamed response text: “\(MarkdownParser.plainPreview(r?.responseMarkdown ?? "", limit: 60))”")
        t.check(r?.toolCalls.contains { $0.autoApproved } == true, "edit inside workspace was auto-approved (audit pill)")
        t.check(r?.toolCalls.flatMap(\.diffs).contains { $0.path.hasSuffix("hello.txt") } == true, "diff recorded for hello.txt")
        t.check(FileManager.default.fileExists(atPath: ws.appendingPathComponent("hello.txt").path), "file actually written in the workspace")
        t.check(r?.acpSessionId != nil && r?.ownsSessionTip == true && r?.modelName != nil, "root owns its session tip; model recorded (\(r?.modelName ?? "-"))")

        // 2) Case 2 — linear continuation reuses the session.
        let c1 = await submit("Reply with only the single word: pong", parent: rootId)
        await waitDone(c1)
        let b1 = await block(c1), r2 = await block(rootId)
        t.check(b1?.status == .completed, "follow-up completed")
        t.check(b1?.acpSessionId == r?.acpSessionId && r2?.ownsSessionTip == false && b1?.ownsSessionTip == true,
                "Case 2: same session reused, tip ownership transferred")

        // 3) Case 3 — sibling branch gets a new session + ancestor context.
        let c2 = await submit("Without using any tools: what is the exact filename you created earlier in this conversation? Reply with just the filename.", parent: rootId)
        await waitDone(c2)
        let b2 = await block(c2)
        t.check(b2?.status == .completed, "sibling branch completed")
        t.check(b2?.acpSessionId != nil && b2?.acpSessionId != r?.acpSessionId, "Case 3: sibling uses a fresh session")
        t.check(b2?.responseMarkdown.lowercased().contains("hello.txt") == true, "branch context preamble carried the ancestor turn")
        t.check(b2?.responseMarkdown.lowercased().contains("pong") == false, "sibling branch did not see the other branch")

        // 4) Ask policy → inline permission → Allow once.
        await MainActor.run { session.setPolicy(.ask) }
        let c3 = await submit("Create a file named second.txt in the current working directory containing exactly: two\nUse your file-writing tool, then reply 'done'.", parent: c1)
        var sawRequest = false
        let deadline = Date().addingTimeInterval(180)
        while Date() < deadline {
            let (pending, status) = await MainActor.run { (ctl.permissions(for: c3!), session.activeCanvas?.block(c3!)?.status) }
            if let req = pending.first {
                sawRequest = true
                t.check(status == .awaitingPermission, "block shows awaitingPermission while the banner is up")
                t.check(req.options.contains { $0.kind == "allow_once" }, "banner offers ACP options: \(req.options.map(\.name).joined(separator: ", "))")
                let option = req.options.first { $0.kind == "allow_once" }?.optionId
                await MainActor.run { ctl.resolvePermission(req.id, optionId: option) }
                break
            }
            if let s = status, !s.isActive { break }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        t.check(sawRequest, "Ask policy surfaced session/request_permission inline")
        await waitDone(c3)
        let b3 = await block(c3)
        t.check(b3?.status == .completed, "turn finished after Allow once")
        t.check(FileManager.default.fileExists(atPath: ws.appendingPathComponent("second.txt").path), "approved edit executed")

        // 5) Cross-agent branch to Claude: must complete or fail gracefully (never hang/crash).
        let c4 = await submit("Reply with only: ok", parent: c2, agent: .claude, model: "haiku", effort: nil)
        await waitDone(c4, timeout: 120)
        let b4 = await block(c4)
        let graceful = b4?.status == .completed || (b4?.status == .error && !(b4?.errorMessage ?? "").isEmpty)
        t.check(graceful, "Claude cross-agent branch: \(b4?.status.rawValue ?? "nil") \(b4?.errorMessage.map { "— " + String($0.prefix(80)) } ?? "")")

        // 6) Persistence + clean shutdown.
        let ids = await MainActor.run { () -> (UUID?, Int) in
            let id = session.activeCanvasId
            ctl.shutdown()
            return (id, session.activeCanvas?.blocks.count ?? 0)
        }
        let reloaded = ids.0.flatMap { CanvasStore(root: root).loadCanvas($0) }
        t.check(reloaded?.blocks.count == ids.1 && ids.1 == 5, "all \(ids.1) blocks persisted to disk")
        t.check(ProcessTree.descendants(of: getpid()).filter(ProcessTree.isAlive).isEmpty, "no agent processes left after shutdown")
    }
}
