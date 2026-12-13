import Foundation

extension SelfTestRunner {
    @MainActor
    static func runPersonal(_ t: Context) async {
        t.begin("Personal workspace — layout, archives, review and permissions")
        let temp = t.tempDirectory("personal")
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = CanvasStore(root: temp.appendingPathComponent("store", isDirectory: true))
        let controller = WorkspaceController(store: store)
        defer { controller.shutdown() }

        var doc = CanvasDocument(title: "Personal test", permissionPolicy: .turbo)
        var root = BlockNode(position: .zero, agent: .codex, promptText: "Root")
        root.status = .completed
        root.acpSessionId = "private-session"
        root.reviewRun = ReviewRun()
        var child = BlockNode(parentId: root.id, position: .zero, agent: .claude, promptText: "Child")
        child.status = .error
        doc.blocks = [root, child]
        doc.extras = CanvasExtras(focuses: [CanvasGroup(title: "Compare", blockIds: [root.id, child.id])],
                                  frames: [CanvasGroup(title: "Pair", blockIds: [root.id, child.id])],
                                  notes: [CanvasNote(title: "Notes", markdown: "# Decision")], bookmarks: [child.id])
        doc.connectors = [CanvasConnector(fromBlockId: root.id, toBlockId: child.id)]
        controller.documents[doc.id] = doc

        do {
            let decoded = try CanvasStore.makeDecoder().decode(CanvasDocument.self, from: CanvasStore.makeEncoder().encode(doc))
            t.check(decoded.extras == doc.extras, "saved focus, frame, note and bookmark round-trip")
            let existing = try CanvasStore.makeDecoder().decode(CanvasDocument.self, from: Data("{}".utf8))
            t.check(existing.extras == nil, "legacy canvases open without migration")
            let file = temp.appendingPathComponent("test.swift")
            try Data("let a = 1\nlet b = 2".utf8).write(to: file)
            let selected = CanvasDataItem(displayName: "test.swift", path: file.path, storageKind: .managedCopy)
            let excluded = CanvasDataItem(displayName: "Excluded.swift", path: file.path, storageKind: .managedCopy)
            doc.dataItems = [selected, excluded]
            let archive = temp.appendingPathComponent("test.authcanvas.json")
            try CanvasBundle.save(doc, attachmentIds: [selected.id], to: archive)
            let imported = try CanvasBundle.read(archive).materialize(in: store)
            t.check(imported.id != doc.id && imported.blocks[0].id != root.id &&
                    imported.blocks[1].parentId == imported.blocks[0].id &&
                    imported.connectors.first?.toBlockId == imported.blocks[1].id, "bundle remaps conversation and connector identities")
            t.check(imported.extras?.focuses.first?.blockIds == imported.blocks.map(\.id) &&
                    imported.extras?.bookmarks.contains(imported.blocks[1].id) == true &&
                    imported.extras?.notes.first?.markdown == "# Decision", "bundle keeps and remaps library content")
            t.check(imported.blocks[0].acpSessionId == nil && imported.blocks[0].reviewRun == nil &&
                    imported.workspacePath == nil && imported.permissionPolicy == .requestReview, "bundle detaches executable state and permissions")
            let attachment = try imported.dataItems.first.map { try String(contentsOfFile: $0.path, encoding: .utf8) }
            t.check(attachment == "let a = 1\nlet b = 2" && imported.dataItems.map(\.displayName) == ["test.swift"],
                    "bundle restores only explicitly selected managed files")
            let lines = try FileInspection(path: "test.swift:2:3", line: nil, workspace: temp.path).load()
            t.check(lines.count == 2 && FileChipResolver.splitLineSuffix("test.swift:2:3").1 == 2,
                    "file inspector reads a bounded text file and keeps the cited line")
        } catch { t.check(false, "archive and file inspector: \(error)") }

        let inbox = InboxEntry.entries(in: [doc], approvalIds: [root.id])
        t.check(inbox.contains { $0.block.id == root.id && $0.state == .approval } &&
                inbox.contains { $0.block.id == child.id && $0.state == .failed }, "inbox opens at the specific pending and failed turns")
        controller.advanceReviewFlow(canvasId: doc.id, blockId: root.id, status: .error)
        t.check(controller.documents[doc.id]?.block(root.id)?.reviewRun?.phase == .stopped, "failed implementation cannot launch review")
        controller.mutateBlock(doc.id, root.id) { $0.reviewRun = ReviewRun(phase: .reviewing, reviewerId: child.id) }
        controller.mutateBlock(doc.id, child.id) { $0.reviewSourceId = root.id }
        controller.advanceReviewFlow(canvasId: doc.id, blockId: child.id, status: .completed)
        t.check(controller.documents[doc.id]?.block(root.id)?.reviewRun?.phase == .waitingForApproval, "review completion pauses for an explicit decision")
        var interrupted = CanvasDocument(title: "Interrupted review")
        var implementation = root
        implementation.reviewRun = ReviewRun(phase: .reviewing, reviewerId: child.id)
        var reviewer = child
        reviewer.status = .streaming
        interrupted.blocks = [implementation, reviewer]
        do {
            try store.saveCanvas(interrupted)
            let opened = controller.loadForDisplay(interrupted.id)
            let restored = controller.documents[interrupted.id]
            t.check(opened && restored?.block(reviewer.id)?.status == .cancelled &&
                    restored?.block(implementation.id)?.reviewRun?.phase == .stopped,
                    "interrupted review reopens as stopped and cannot apply")
        } catch { t.check(false, "save interrupted review: \(error)") }
        let choice = AgentComparison(left: AgentRunChoice(provider: .codex, model: "codex-model"),
                                     right: AgentRunChoice(provider: .claude, effort: "high"))
        var preferences = Preferences()
        preferences.comparison = choice
        let loaded = (try? CanvasStore.makeEncoder().encode(preferences)).flatMap { try? CanvasStore.makeDecoder().decode(Preferences.self, from: $0) }
        t.check(loaded?.comparison == choice, "custom provider, model and effort pair survives reload")
        t.check(CodexProtocol.toolUpdate(["id": "test", "type": "commandExecution", "command": "swift test",
                                         "status": "completed", "exitCode": 1], completed: true)?["status"]?.string == "failed",
                "nonzero Codex test exit is shown as a failed step")

        var req = PendingPermissionRequest(rpcId: .int(1), provider: .codex, params: ["sessionId": "fixture"])
        req.options = [
            PermissionOptionInfo(optionId: "allow-once", name: "Allow Once", kind: "allow_once"),
            PermissionOptionInfo(optionId: "always", name: "Always", kind: "allow_always"),
            PermissionOptionInfo(optionId: "decline", name: "Decline", kind: "reject_once")
        ]
        if let ticket = ApprovalTicket(req) {
            t.check(ticket.choices == ["allow": "allow-once", "decline": "decline"], "remote mailbox offers only one-time decisions")
            let file = temp.appendingPathComponent("reply.json")
            let response = RemoteApprovals.Reply(id: req.id, decision: "allow")
            try? JSONEncoder().encode(response).write(to: file)
            let replies = RemoteApprovals.exchange(in: temp, tickets: [ticket])
            t.check(replies.first?.id == req.id && RemoteApprovals.exchange(in: temp, tickets: nil).isEmpty,
                    "remote reply is consumed once")
        } else { t.check(false, "command ticket is available") }

        await Task.detached { testSingleFileUndo(t, temp: temp) }.value
    }

    static func testSingleFileUndo(_ t: Context, temp: URL) {
        let repo = temp.appendingPathComponent("repo")
        let name = "file [sample].txt"
        let path = repo.appendingPathComponent(name)
        let kept = repo.appendingPathComponent("other.txt")
        do {
            try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
            func git(_ args: [String]) -> Bool { GitCheckpointEngine.runGit(args, in: repo.path).status == 0 }
            try "before\n".write(to: path, atomically: true, encoding: .utf8)
            try "untouched\n".write(to: kept, atomically: true, encoding: .utf8)
            guard git(["init", "-q"]), git(["config", "user.name", "Auth Tests"]), git(["config", "user.email", "test@localhost"]),
                  git(["add", "."]), git(["commit", "-qm", "base"]),
                  let before = GitCheckpointEngine.captureCheckpoint(in: repo.path, refName: "refs/auth/checkpoints/before", message: "before") else {
                t.check(false, "create test Git repository")
                return
            }
            try "after\n".write(to: path, atomically: true, encoding: .utf8)
            let newFile = repo.appendingPathComponent("added.txt")
            try "added\n".write(to: newFile, atomically: true, encoding: .utf8)
            guard let after = GitCheckpointEngine.captureCheckpoint(in: repo.path, refName: "refs/auth/checkpoints/after", message: "after") else {
                t.check(false, "create post-turn checkpoint")
                return
            }
            try "subsequent user edit\n".write(to: path, atomically: true, encoding: .utf8)
            try "unrelated later edit\n".write(to: kept, atomically: true, encoding: .utf8)
            t.check(GitCheckpointEngine.undoFile(in: repo.path, path: name, before: before, after: after) == .changedSinceTurn,
                    "file undo refuses a later user edit")
            try "after\n".write(to: path, atomically: true, encoding: .utf8)
            let restored = GitCheckpointEngine.undoFile(in: repo.path, path: name, before: before, after: after)
            let changed = try String(contentsOf: path, encoding: .utf8)
            let unchanged = try String(contentsOf: kept, encoding: .utf8)
            t.check(restored == .restored && changed == "before\n" && unchanged == "unrelated later edit\n",
                    "file undo restores only the literal selected path")
            let removal = GitCheckpointEngine.undoFile(in: repo.path, path: "added.txt", before: before, after: after)
            t.check(removal == .restored && !FileManager.default.fileExists(atPath: newFile.path),
                    "file undo removes a newly created file only if its after-state still matches")

            let worktree = temp.appendingPathComponent("review")
            guard git(["add", "--", name]), git(["worktree", "add", "--detach", worktree.path, "HEAD"]) else {
                t.check(false, "create independent review worktree")
                return
            }
            let reviewedFile = worktree.appendingPathComponent(name)
            try "reviewed implementation\n".write(to: reviewedFile, atomically: true, encoding: .utf8)
            guard let reviewed = GitCheckpointEngine.captureCheckpoint(in: worktree.path,
                    refName: "refs/auth/checkpoints/reviewed", message: "reviewed") else {
                t.check(false, "capture reviewed implementation")
                return
            }
            try "edit after review\n".write(to: reviewedFile, atomically: true, encoding: .utf8)
            let rejected = GitWorktreeEngine.applyVariantToMainRepo(worktreePath: worktree.path,
                baseRepoPath: repo.path, baseCommit: before, reviewedRef: reviewed)
            let stillOriginal = try String(contentsOf: path, encoding: .utf8)
            if case .failure = rejected {
                t.check(stillOriginal == "before\n", "review approval rejects edits made after the reviewed snapshot")
            } else { t.check(false, "review approval rejects edits made after the reviewed snapshot") }
            try "reviewed implementation\n".write(to: reviewedFile, atomically: true, encoding: .utf8)
            let applied = GitWorktreeEngine.applyVariantToMainRepo(worktreePath: worktree.path,
                baseRepoPath: repo.path, baseCommit: before, reviewedRef: reviewed)
            let finalFile = try String(contentsOf: path, encoding: .utf8)
            if case .success = applied {
                t.check(finalFile == "reviewed implementation\n", "review approval applies the matching implementation")
            } else { t.check(false, "review approval applies the matching implementation: \(applied)") }
        } catch { t.check(false, "per-file undo: \(error)") }
    }
}
