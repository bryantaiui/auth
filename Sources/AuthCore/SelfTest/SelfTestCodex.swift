import Foundation

extension SelfTestRunner {
    @MainActor
    static func runCodex(_ t: Context) async {
        t.begin("Codex — App Server and history")
        let scratch = t.tempDirectory("codex")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let fixture = scratch.appendingPathComponent("codex-fixture")
        let script = #"""
        #!/bin/sh
        [ "$CODEX_SQLITE_HOME" = "$CODEX_HOME" ] || exit 14
        expected_home="$(pwd -P)/Codex"
        actual_home="$(cd "$CODEX_HOME" && pwd -P)"
        [ "$actual_home" = "$expected_home" ] || exit 14
        emit() { printf '%s\n' "$1"; }
        while IFS= read -r request; do
            case "$request" in
                *'"jsonrpc"'*) exit 13 ;;
            esac
            id=$(printf '%s' "$request" | sed -En 's/.*"id":([0-9]+).*/\1/p')
            case "$request" in
                *'"initialize"'*) emit "{\"id\":$id,\"result\":{}}" ;;
                *'"model/list"'*) emit "{\"id\":$id,\"result\":{\"data\":[{\"id\":\"fixture-model\",\"displayName\":\"Fixture\",\"isDefault\":true}]}}" ;;
                *'"account/read"'*) emit "{\"id\":$id,\"result\":{\"requiresOpenaiAuth\":false}}" ;;
                *'"thread/start"'*) emit "{\"id\":$id,\"result\":{\"thread\":{\"id\":\"fixture-thread\"},\"cwd\":\"$PWD\",\"sandbox\":{\"type\":\"readOnly\"},\"approvalPolicy\":\"never\"}}" ;;
                *'"turn/start"'*)
                    emit "{\"id\":$id,\"result\":{\"turn\":{\"id\":\"fixture-turn\"}}}"
                    emit '{"method":"turn/started","params":{"threadId":"fixture-thread","turn":{"id":"fixture-turn"}}}'
                    emit '{"method":"item/agentMessage/delta","params":{"threadId":"fixture-thread","turnId":"old-turn","itemId":"old","delta":"stale"}}'
                    emit '{"method":"item/agentMessage/delta","params":{"threadId":"fixture-thread","turnId":"fixture-turn","itemId":"one","delta":"Hello"}}'
                    emit '{"method":"item/completed","params":{"threadId":"fixture-thread","turnId":"fixture-turn","item":{"id":"one","type":"agentMessage","text":"Hello"}}}'
                    emit '{"method":"turn/completed","params":{"threadId":"fixture-thread","turn":{"id":"fixture-turn","status":"completed"}}}'
                    ;;
            esac
        done
        """#
        do {
            try ("\n" + script + "\n").trimmingCharacters(in: .newlines).appending("\n").write(to: fixture, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
            let manager = AgentManager(probeDirectory: scratch)
            defer { manager.terminateAll(wait: true) }
            manager.binaryOverrides[.codex] = fixture.path
            t.check(manager.childPids().isEmpty, "agent launches lazily")
            var text = ""
            var turnId: String?
            manager.onCodexTurnStarted = { _, id in turnId = id }
            manager.onSessionUpdate = { _, _, update in text += update["content"]?["text"]?.string ?? "" }
            let thread = try await manager.newSession(.codex, cwd: scratch.path)
            t.check(thread.catalog.modelOption?.currentValue == "fixture-model", "loads advertised model catalog")
            let reason = try await manager.promptCodex(threadId: thread.sessionId, cwd: scratch.path, text: "Hello",
                                                       model: nil, effort: nil, allowWrites: false)
            t.check(reason == "end_turn" && turnId == "fixture-turn", "finishes on the terminal event")
            t.check(text == "Hello", "drops stale events and avoids duplicating final text")
        } catch {
            t.check(false, "Codex fixture handshake and streaming: \(error)")
        }

        let source: [JSONValue] = [
            ["id": "first", "status": "completed", "items": [
                ["type": "userMessage", "content": [["type": "text", "text": "Question"]]],
                ["type": "agentMessage", "text": "Answer"]
            ]],
            ["id": "second", "status": "completed", "items": []]
        ]
        let blocks = CodexProtocol.importedBlocks(turns: source, threadId: "fork", cwd: scratch.path)
        t.check(blocks.count == 2 && blocks.last?.parentId == blocks.first?.id &&
                blocks.first?.responseMarkdown == "Answer" && blocks.last?.ownsSessionTip == true,
                "imports a linked branch and gives only its last card the thread tip")
        do {
            let legacy = try JSONDecoder().decode(CanvasDocument.self, from: Data(#"{"title":"Old","blocks":[{"agent":"claude"}]}"#.utf8))
            t.check(legacy.codexSourceThreadId == nil && legacy.blocks.first?.agent == .claude &&
                    legacy.blocks.first?.codexTurnId == nil, "loads legacy canvas without Codex metadata")
        } catch {
            t.check(false, "legacy canvas decoding: \(error)")
        }
        t.check(CodexProtocol.permissionResponse(method: "item/commandExecution/requestApproval", selection: nil)["decision"]?.string
                == "decline", "unanswered Codex permissions decline")
    }
}

extension SelfTestRunner {
    /// Isolated integration check against a Codex store supplied by the test runner.
    @MainActor
    static func runCodexImport(_ t: Context) async {
        t.begin("Codex — real App Server import")
        let environment = ProcessInfo.processInfo.environment
        guard let source = environment["AUTH_TEST_CODEX_THREAD"], !source.isEmpty,
              environment["CODEX_HOME"] != nil else {
            t.check(false, "Set AUTH_TEST_CODEX_THREAD and an isolated test CODEX_HOME")
            return
        }
        let scratch = t.tempDirectory("codex-import")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let workspace = scratch.appendingPathComponent("workspace", isDirectory: true)
        let store = CanvasStore(root: scratch.appendingPathComponent("auth", isDirectory: true))
        let controller = WorkspaceController(store: store)
        defer { controller.shutdown() }
        do {
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            let history = try await controller.agents.codexHistory(threadId: source)
            let turns = history["turns"]?.array ?? []
            let completed = turns.filter { $0["status"]?.string == "completed" }
            let selected = history["newestFirst"]?.bool == true ? completed.first : completed.last
            guard let anchor = selected?["id"]?.string else {
                t.check(false, "found a completed source turn")
                return
            }
            let id = try await controller.importCodexChat(threadId: source, turnId: anchor, title: "Imported", directory: workspace)
            controller.flushAllSync()
            guard let saved = store.loadCanvas(id), let tip = saved.blocks.last,
                  let cwd = tip.sessionCwd else {
                t.check(false, "imported canvas reopens from disk")
                return
            }
            t.check(saved.codexSourceThreadId == source && tip.acpSessionId == nil &&
                    tip.codexTurnId == anchor && !tip.ownsSessionTip, "imports exact history without adopting a desktop session")
            t.check(!tip.promptText.isEmpty && !tip.responseMarkdown.isEmpty, "materializes source messages in Auth cards")
            t.check(CodexProtocol.workspace(cwd) == CodexProtocol.workspace(workspace.path), "uses the selected workspace")
            _ = try await controller.agents.newSession(.codex, cwd: cwd)
            let canReuseDesktop = await controller.agents.ensureSession(.codex, sessionId: source, cwd: cwd, expectedTurnId: anchor)
            t.check(!canReuseDesktop, "the private runtime cannot resume the original desktop conversation")
            let desktopHome = URL(fileURLWithPath: environment["CODEX_HOME"]!)
            t.check(CodexProtocol.workspace(controller.agents.codexHome.path) != CodexProtocol.workspace(desktopHome.path),
                    "starts the chat runtime with an Auth-owned store")
        } catch {
            t.check(false, "Codex import: \(error.localizedDescription)")
        }
    }
}
