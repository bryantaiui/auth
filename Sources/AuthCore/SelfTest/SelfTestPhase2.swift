import Foundation

extension SelfTestRunner {
    static func runPhase2(_ t: Context) async {
        t.begin("Phase 2 — JSON-RPC values")
        let intId = JSONValue.parse(Data(#"{"id":1,"b":true,"f":1.5,"s":"x"}"#.utf8))
        t.check(intId?["id"] == .int(1), "integer id decodes as .int (not Bool/Double)")
        t.check(intId?["b"] == .bool(true) && intId?["f"] == .double(1.5), "bool and double decode exactly")
        let strId = JSONValue.parse(Data(#"{"id":"42"}"#.utf8))
        t.check(strId?["id"] == .string("42"), "string id preserved as string")
        let line = (try? JSONValue.object(["text": "a\nb"]).encodedLine()) ?? Data()
        t.check(line.filter { $0 == 0x0A }.count == 1 && line.last == 0x0A, "NDJSON line has exactly one trailing newline")
        t.check(ACPTransport.trim(Data("  \r".utf8)) == nil, "blank/CR-only lines are ignored")

        let permParams = JSONValue.parse(Data(#"""
        {"sessionId":"s","toolCall":{"toolCallId":"c1","title":"Run","kind":"execute","locations":[{"path":"/w/a"}],
        "content":[{"type":"diff","path":"/w/b","newText":"x"}],"rawInput":{"command":"ls -la"}},
        "options":[{"optionId":"allow","name":"Allow","kind":"allow_once"},{"optionId":"deny","name":"Deny","kind":"reject_once"}]}
        """#.utf8))!
        let req = PendingPermissionRequest(rpcId: .int(42), provider: .antigravity, params: permParams)
        t.check(req.locations == ["/w/a", "/w/b"], "permission locations include location + diff paths")
        t.check(req.options.count == 2 && req.options[0].isAllow && req.detail == "ls -la", "permission options + command detail parsed")

        t.begin("Phase 2 — binary resolution under a Finder-like environment")
        let home = NSHomeDirectory()
        let finderEnv: [String: String] = ["HOME": home, "USER": NSUserName(), "LOGNAME": NSUserName(),
                                           "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": NSTemporaryDirectory()]
        let env = BinaryResolver.agentEnvironment(base: finderEnv)
        t.check(env["PATH"]!.hasPrefix("/opt/homebrew/bin:/usr/local/bin:\(home)/.local/bin"), "augmented PATH prepends tool dirs")
        let agy = BinaryResolver.resolve(.antigravity, environment: finderEnv)
        let claude = BinaryResolver.resolve(.claude, environment: finderEnv)
        t.check(agy != nil, "resolves agy → \(agy ?? "nil")")
        t.check(claude != nil, "resolves claude-agent-acp → \(claude ?? "nil")")
        if let claude {
            t.check(BinaryResolver.interpreterProblem(for: claude, environment: finderEnv) != nil,
                    "bare Finder PATH cannot find node (the pitfall is real)")
            t.check(BinaryResolver.interpreterProblem(for: claude, environment: env) == nil,
                    "augmented PATH finds node for #!/usr/bin/env node")
        }
        t.check(BinaryResolver.resolve(.claude, override: "/nonexistent/x", environment: finderEnv) == claude,
                "invalid override falls back to probing")

        t.begin("Phase 2 — branch context & session routing")
        runBranchTests(t)

        for provider in [AgentProvider.antigravity, .claude] {
            await liveHandshake(t, provider: provider, env: env)
        }
        await managerLifecycle(t)
    }

    static func runBranchTests(_ t: Context) {
        var root = BlockNode(position: .zero, agent: .antigravity, promptText: "ROOT_PROMPT")
        root.responseMarkdown = "ROOT_ANSWER"; root.status = .completed
        var a = BlockNode(parentId: root.id, position: .zero, agent: .antigravity, promptText: "A_PROMPT")
        a.responseMarkdown = "A_ANSWER"; a.status = .completed
        var a1 = BlockNode(parentId: a.id, position: .zero, agent: .antigravity, promptText: "A1_SIBLING_PROMPT")
        a1.responseMarkdown = "A1_SIBLING_ANSWER"
        var b = BlockNode(parentId: root.id, position: .zero, agent: .claude, promptText: "B_OTHER_BRANCH")
        b.responseMarkdown = "B_OTHER_ANSWER"
        let blocks = [root, a, a1, b]

        let chain = BranchContextBuilder.ancestorChain(parentId: a.id, in: blocks)
        t.check(chain.map(\.id) == [root.id, a.id], "ancestor chain is exactly [Root → Parent]")
        let prompt = BranchContextBuilder.buildPrompt(chain: chain, newPrompt: "NEW_Q")
        t.check(prompt.contains("ROOT_PROMPT") && prompt.contains("A_ANSWER") && prompt.contains("NEW_Q"), "preamble carries ancestors + new prompt")
        t.check(!prompt.contains("A1_SIBLING") && !prompt.contains("B_OTHER"), "sibling/other-branch turns never leak")
        t.check(prompt.hasPrefix("<branch_context>") && prompt.contains("</branch_context>\n\n<user_prompt>\nNEW_Q\n</user_prompt>"),
                "preamble uses <branch_context>/<user_prompt> structure")

        // Size bounding: 12 huge turns.
        var big: [BlockNode] = []
        var parentId: UUID? = nil
        for i in 0..<12 {
            var n = BlockNode(parentId: parentId, position: .zero, agent: i % 2 == 0 ? .antigravity : .claude,
                              promptText: "Q\(i) " + String(repeating: "p", count: 3_000))
            n.responseMarkdown = "ANSWER_\(i)_START " + String(repeating: "r", count: 20_000) + " ANSWER_\(i)_END"
            big.append(n); parentId = n.id
        }
        let bigChain = BranchContextBuilder.ancestorChain(parentId: big.last!.id, in: big)
        let bounded = BranchContextBuilder.buildPrompt(chain: bigChain, newPrompt: "Z")
        let parentSize = big.last!.responseMarkdown.count + big.last!.promptText.count
        t.check(bounded.count <= 24_000 + parentSize + 400, "preamble bounded (\(bounded.count) chars incl. verbatim parent)")
        t.check(bounded.contains(big.last!.responseMarkdown), "immediate parent kept verbatim")
        t.check(bounded.contains("ANSWER_10_START") || bounded.contains("omitted"), "older turns condensed, not silently corrupted")

        // Routing
        var cwd = "/tmp/w"
        var parent = root; parent.ownsSessionTip = true; parent.acpSessionId = "S1"; parent.sessionCwd = cwd
        let child = BlockNode(parentId: parent.id, position: .zero, agent: .antigravity, promptText: "c")
        t.check(SessionRouter.route(child: child, parent: nil, parentOtherChildren: 0, cwd: cwd) == .freshRoot, "Case 1: root → fresh session")
        t.check(SessionRouter.route(child: child, parent: parent, parentOtherChildren: 0, cwd: cwd) == .reuseParent(sessionId: "S1"),
                "Case 2: first same-agent child reuses parent session")
        t.check(SessionRouter.route(child: child, parent: parent, parentOtherChildren: 1, cwd: cwd) == .branchWithContext,
                "Case 3: second child → new session + context")
        var cross = child; cross.agent = .claude
        t.check(SessionRouter.route(child: cross, parent: parent, parentOtherChildren: 0, cwd: cwd) == .branchWithContext,
                "Case 3: cross-agent switch → new session + context")
        var noTip = parent; noTip.ownsSessionTip = false
        t.check(SessionRouter.route(child: child, parent: noTip, parentOtherChildren: 0, cwd: cwd) == .branchWithContext,
                "Case 3: parent without session tip → new session")
        cwd = "/tmp/other"
        t.check(SessionRouter.route(child: child, parent: parent, parentOtherChildren: 0, cwd: cwd) == .branchWithContext,
                "Case 3: workspace changed since parent's session → new session")
    }

    /// Raw initialize + session/new against the real binary with a Finder-like environment.
    static func liveHandshake(_ t: Context, provider: AgentProvider, env: [String: String]) async {
        t.begin("Phase 2 — live ACP handshake: \(provider.displayName)")
        guard let path = BinaryResolver.resolve(provider, environment: env) else {
            t.check(false, "\(provider.displayName) binary missing"); return
        }
        let scratch = t.tempDirectory("p2-\(provider.rawValue)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let transport = ACPTransport(executable: path, arguments: BinaryResolver.launchArguments(for: provider),
                                     environment: env, currentDirectory: scratch)
        let client = ACPClient(provider: provider, transport: transport, callbackQueue: .main)
        do {
            try client.start()
            let initR = try await client.request("initialize", [
                "protocolVersion": 1,
                "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false],
                "clientInfo": ["name": "Auth", "version": "0.1.0"],
            ], timeout: 45)
            let name = initR["agentInfo"]?["name"]?.string ?? "?"
            let version = initR["agentInfo"]?["version"]?.string ?? "?"
            t.check(initR["protocolVersion"]?.int == 1, "initialize → \(name) v\(version)")
            let r = try await client.request("session/new", ["cwd": .string(scratch.path), "mcpServers": []], timeout: 90)
            let cat = AgentCatalog(sessionResult: r)
            t.check(r["sessionId"]?.string?.isEmpty == false, "session/new returns sessionId")
            t.check((cat.modelOption?.options.count ?? 0) > 0, "models: \(cat.modelOption?.options.prefix(4).map(\.value).joined(separator: ", ") ?? "none")…")
            t.check((cat.effortOption?.options.count ?? 0) > 0, "effort (\(cat.effortOption?.id ?? "-")): \(cat.effortOption?.options.map(\.value).joined(separator: "/") ?? "none")")
            t.check(!cat.modes.isEmpty, "modes: \(cat.modes.map(\.id).joined(separator: ", "))")
            t.check(cat.modeId(for: .ask) == "default" && cat.modeId(for: .autoInWorkspace) == "auto",
                    "policy → mode mapping (ask→default, auto→auto)")
            let stray = (try? FileManager.default.contentsOfDirectory(atPath: scratch.path)) ?? []
            t.check(stray.isEmpty, "session/new created no files in the scratch cwd")
        } catch {
            t.check(false, "\(provider.displayName) handshake failed: \(error.localizedDescription) \(transport.stderrTail.suffix(3))")
        }
        let tree = [transport.pid] + ProcessTree.descendants(of: transport.pid)
        client.terminate(waitUntilExit: true)
        t.check(!tree.contains(where: ProcessTree.isAlive), "terminate leaves no \(provider.displayName) processes (\(tree.count) in tree)")
    }

    /// AgentManager end-to-end: lazy spawn, catalogs, and terminateAll() leaving zero orphans.
    static func managerLifecycle(_ t: Context) async {
        t.begin("Phase 2 — AgentManager lifecycle")
        let scratch = t.tempDirectory("p2-mgr")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let manager = await MainActor.run { AgentManager(probeDirectory: scratch) }
        var trees: [Int32] = []
        for p in [AgentProvider.antigravity, .claude] {
            do {
                let info = try await manager.newSession(p, cwd: scratch.path)
                t.check(!info.sessionId.isEmpty, "\(p.displayName): manager.newSession ok")
                let state = await MainActor.run { manager.state(p) }
                t.check(state == .ready || { if case .authNeeded = state { return true }; return false }(),
                        "\(p.displayName): status pill state = \(state.label)")
            } catch {
                t.check(false, "\(p.displayName): manager.newSession failed: \(error.localizedDescription)")
            }
        }
        for pid in await MainActor.run(body: { manager.childPids() }) {
            trees.append(pid)
            trees.append(contentsOf: ProcessTree.descendants(of: pid))
        }
        await MainActor.run { manager.terminateAll(wait: true) }
        t.check(!trees.isEmpty && !trees.contains(where: ProcessTree.isAlive),
                "terminateAll() leaves zero orphaned agy / claude-agent-acp processes (\(trees.count) checked)")
        t.check(ProcessTree.descendants(of: getpid()).filter(ProcessTree.isAlive).isEmpty, "Auth has no live child processes")
    }
}
