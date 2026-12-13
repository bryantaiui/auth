import Foundation

extension SelfTestRunner {
    @MainActor
    static func runAuto(_ t: Context) async {
        t.begin("Auto — task routing, continuity and safe fallback")
        t.check(AutoRouting.intent(for: "Translate this into Indonesian.") == .quick, "direct requests take the quick route")
        t.check(AutoRouting.intent(for: "Debug a regression in the repo.") == .coding, "coding work routes to coding models")
        let implementation = AutoRouting.intent(for: "Implement the new settings in the app.")
        t.check(implementation == .implementation &&
                AutoRouting.candidates(intent: implementation, parent: nil, lock: nil) { _ in true }.first?.provider == .claude &&
                AutoRouting.candidates(intent: implementation, parent: nil, lock: nil,
                                       codexCanWrite: true) { _ in true }.first?.provider == .codex,
                "implementation prefers a provider that can write under the current setup")
        t.check(AutoRouting.intent(for: "Compare the possible causes and weigh the evidence.") == .reasoning,
                "the local classifier disambiguates a request without a route rule")
        t.check(AutoRouting.intent(for: "Tolong ringkas jadi satu kalimat saja untuk saya.") == .quick,
                "the local classifier recognizes an Indonesian summarization request")

        var parent = BlockNode(position: .zero, agent: .antigravity, modelId: "known", effortLevel: "low", promptText: "Prior")
        parent.status = .completed
        let fixed = AgentRunChoice(provider: .claude, model: "sonnet", effort: "medium")
        var doc = CanvasDocument()
        parent.branchRouting = .locked(fixed)
        var child = BlockNode(parentId: parent.id, position: .zero, agent: .codex, promptText: "Next")
        doc.blocks = [parent, child]
        t.check(AutoRouting.branchLock(from: child, in: doc) == fixed, "a branch inherits its model lock")
        child.branchRouting = .automatic
        t.check(AutoRouting.branchLock(from: child, in: doc) == nil, "unlock starts a new routing scope")
        let legacy = try? CanvasStore.makeDecoder().decode(BlockNode.self, from: Data("{}".utf8))
        t.check(legacy?.autoIntent == nil && legacy?.branchRouting == nil, "old cards decode without routing metadata")
        let encoded = try? CanvasStore.makeEncoder().encode(doc)
        let decoded = encoded.flatMap { try? CanvasStore.makeDecoder().decode(CanvasDocument.self, from: $0) }
        t.check(decoded?.blocks.first?.branchRouting == .locked(fixed), "branch locks survive a save and reload")
        let plans = AutoRouting.candidates(intent: .coding, parent: parent, lock: nil) { $0 != .claude }
        t.check(plans.map(\.provider) == [.antigravity, .codex] && plans.first?.fixedChoice?.model == "known",
                "continuation comes first and unavailable providers are skipped")
        t.check(AutoRouting.candidates(intent: .quick, parent: nil, lock: fixed) { _ in false }.map(\.provider) == [.claude],
                "a locked branch does not silently change providers")
        let rejected = ACPError.rpc(code: 429, message: "Rate limit exceeded.", data: nil)
        t.check(AutoRouting.permitsFallback(error: rejected, sentPrompt: true, observedWork: false)
                && !AutoRouting.permitsFallback(error: rejected, sentPrompt: true, observedWork: true)
                && !AutoRouting.permitsFallback(error: ACPError.timeout("prompt"), sentPrompt: true, observedWork: false),
                "only a confirmed rejection before work allows fallback")
        t.check(!AutoRouting.permitsFallback(error: ACPError.rpc(code: -32000, message: "Blocked by content policy", data: nil),
                                            sentPrompt: true, observedWork: false), "policy refusals never switch providers")

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let service = QuotaService()
        service.recordObservedWindow(provider: .claude, windowLabel: "weekly", remainingFraction: 0, resetAt: now.addingTimeInterval(1800))
        service.recordObservedWindow(provider: .claude, windowLabel: "daily", remainingFraction: 0.70, resetAt: now.addingTimeInterval(300))
        t.check(service.routingQuota(for: .claude, now: now) == .exhausted &&
                service.routingQuota(for: .claude, now: now.addingTimeInterval(1801)) == .available,
                "an exhausted quota window wins over a healthy window until it resets")
        service.recordObservedWindow(provider: .codex, windowLabel: nil, remainingFraction: 0.1, resetAt: now.addingTimeInterval(300))
        let quotaPlan = AutoRouting.candidates(intent: .coding, parent: nil, lock: nil,
            quota: { service.routingQuota(for: $0, now: now) }) { _ in true }
        t.check(quotaPlan.map(\.provider) == [.antigravity, .codex] && quotaPlan.last?.conserveQuota == true,
                "Auto skips exhausted providers and prefers headroom over a nearly capped provider")
        let mini = AgentConfigChoice(value: "fixture-mini", name: "Mini")
        let pro = AgentConfigChoice(value: "fixture-pro", name: "Pro")
        var catalog = AgentCatalog()
        catalog.configOptions = [
            AgentConfigOption(id: "model", name: "Model", category: "model", currentValue: pro.value, options: [pro, mini]),
            AgentConfigOption(id: "effort", name: "Effort", category: "thought_level", currentValue: "high",
                              options: [AgentConfigChoice(value: "low", name: "Low"), AgentConfigChoice(value: "high", name: "High")])
        ]
        let light = AutoRouting.choice(for: quotaPlan[1], intent: .coding, catalog: catalog)
        t.check(light.model == mini.value && light.effort == "low", "the low-usage route picks a lighter advertised model and effort")
        let snapshot = AntigravityQuotaSnapshot(fetchedAt: now, buckets: [
            QuotaBucketSnapshot(name: "Pro", window: "5h", remainingFraction: 0, resetTime: now.addingTimeInterval(300))
        ])
        let alternative = AutoRouting.choice(for: AutoRouting.Candidate(.antigravity), intent: .coding, catalog: catalog) {
            QuotaService.modelQuota($0, in: snapshot, now: now)
        }
        t.check(alternative.model == mini.value, "an exhausted named model does not block the entire provider")
        let groups = QuotaService.parseAntigravityUsageJSON(Data(#"""
        {"status":"SUCCESS","command":{"data":{"groups":[
            {"name":"Gemini Models","buckets":[{"name":"Weekly Limit Remaining","remaining_fraction":0}]},
            {"name":"Claude and GPT models","buckets":[{"name":"Five Hour Limit Remaining","remaining_fraction":0.65}]}
        ]}}}
        """#.utf8))
        let gemini = AgentConfigChoice(value: "gemini-pro", name: "Gemini Pro")
        let sonnet = AgentConfigChoice(value: "sonnet", name: "Sonnet")
        t.check(groups.map { QuotaService.modelQuota(gemini, in: $0, now: $0.fetchedAt) } == .exhausted &&
                groups.map { QuotaService.modelQuota(sonnet, in: $0, now: $0.fetchedAt) } == .available,
                "Antigravity's live quota group format distinguishes Gemini from Claude and GPT")
        let providerError = ACPError.rpc(code: -32603, message: "Internal error", data: [
            "errorKind": "rate_limit", "rateLimit": ["resetsAt": .double(now.timeIntervalSince1970 + 900)]
        ])
        t.check(UsageLimit.from(error: providerError)?.resetAt == now.addingTimeInterval(900),
                "Claude's structured rate-limit error includes its reset time")
        let notice = UsageLimit.notice("You've hit your limit · resets 7pm (Asia/Jakarta)", now: now)
        t.check(notice?.resetAt != nil && UsageLimit.notice("You've hit your limit. Here are three ways to fix your API.") == nil,
                "quota banners are detected without mistaking ordinary answers for a provider failure")

        let temp = t.tempDirectory("auto-routing")
        defer { try? FileManager.default.removeItem(at: temp) }
        let controller = WorkspaceController(store: CanvasStore(root: temp.appendingPathComponent("Store")))
        defer { controller.shutdown() }
        let codex = #"""
        #!/bin/sh
        while IFS= read -r request; do
            id=$(printf '%s' "$request" | sed -En 's/.*"id":([0-9]+).*/\1/p')
            case "$request" in
                *'"initialize"'*) printf '{"id":%s,"result":{}}\n' "$id" ;;
                *'"model/list"'*) printf '{"id":%s,"result":{"data":[{"id":"fixture-code","displayName":"Fixture code","isDefault":true,"supportedReasoningEfforts":[{"reasoningEffort":"high"}]}]}}\n' "$id" ;;
                *'"account/read"'*) printf '{"id":%s,"result":{"requiresOpenaiAuth":false}}\n' "$id" ;;
                *'"thread/start"'*) printf '{"id":%s,"result":{"thread":{"id":"codex-%s"},"cwd":"%s","sandbox":{"type":"readOnly"},"approvalPolicy":"never"}}\n' "$id" "$id" "$PWD" ;;
                *'"turn/start"'*)
                    case "$request" in
                        *'"sandboxPolicy":{"type":"readOnly"}'*) ;;
                        *) printf '{"id":%s,"error":{"code":-32602,"message":"Expected read-only mode"}}\n' "$id"; continue ;;
                    esac
                    case "$request" in
                        *fixture-after-ack*)
                            thread=$(printf '%s' "$request" | sed -En 's/.*"threadId":"([^"]+)".*/\1/p')
                            printf '{"method":"turn/started","params":{"threadId":"%s","turn":{"id":"accepted"}}}\n' "$thread"
                            ;;
                    esac
                    printf '{"id":%s,"error":{"code":429,"message":"Rate limit exceeded"}}\n' "$id"
                    ;;
            esac
        done
        """#
        let claude = #"""
        #!/bin/sh
        while IFS= read -r request; do
            id=$(printf '%s' "$request" | sed -En 's/.*"id":([0-9]+).*/\1/p')
            sid=$(printf '%s' "$request" | sed -En 's/.*"sessionId":"([^"]+)".*/\1/p')
            case "$request" in
                *'"initialize"'*) printf '{"jsonrpc":"2.0","id":%s,"result":{"protocolVersion":1}}\n' "$id" ;;
                *'"session/new"'*)
                    printf '{"jsonrpc":"2.0","id":%s,"result":{"sessionId":"claude-%s","configOptions":[{"id":"model","category":"model","currentValue":"haiku","options":[{"value":"haiku","name":"Haiku"},{"value":"sonnet","name":"Sonnet"},{"value":"opus","name":"Opus"}]},{"id":"effort","category":"thought_level","currentValue":"low","options":[{"value":"low","name":"Low"},{"value":"high","name":"High"}]}]}}\n' "$id" "$id"
                    ;;
                *'"session/set_config_option"'*) printf '{"jsonrpc":"2.0","id":%s,"result":{}}\n' "$id" ;;
                *'"session/prompt"'*)
                    content='Fixture response'
                    case "${0##*/}:$request" in
                        claude:*fixture-usage-metadata*)
                            printf '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"%s","update":{"sessionUpdate":"usage_update","used":20,"_meta":{"_claude/rateLimit":{"status":"allowed_warning","utilization":0.92,"rateLimitType":"five_hour"}}}}}\n' "$sid"
                            ;;
                        claude:*fixture-model-limit*)
                            if [ -z "$model_limit_seen" ]; then
                                model_limit_seen=1
                                printf '{"jsonrpc":"2.0","id":%s,"result":{"stopReason":"error","error":{"code":-32603,"message":"Internal error","data":{"errorKind":"rate_limit","rateLimit":{"status":"rejected","rateLimitType":"seven_day_opus"}}}}}\n' "$id"
                                continue
                            fi
                            ;;
                        claude:*fixture-structured-limit*)
                            printf '{"jsonrpc":"2.0","id":%s,"result":{"stopReason":"error","error":{"code":-32603,"message":"Internal error","data":{"errorKind":"rate_limit","rateLimit":{"status":"rejected"}}}}}\n' "$id"
                            continue
                            ;;
                        claude:*fixture-limit-*)
                            content="You've hit your limit · resets in 30m"
                            case "$request" in
                                *fixture-limit-after-work*)
                                    printf '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"%s","update":{"sessionUpdate":"tool_call","toolCallId":"work","kind":"edit","title":"Edit a file"}}}\n' "$sid" ;;
                            esac
                            ;;
                    esac
                    printf '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"%s","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"%s"}}}}\n' "$sid" "$content"
                    printf '{"jsonrpc":"2.0","id":%s,"result":{"stopReason":"end_turn"}}\n' "$id"
                    ;;
            esac
        done
        """#
        do {
            for (provider, script) in [(AgentProvider.codex, codex), (.claude, claude), (.antigravity, claude)] {
                let file = temp.appendingPathComponent(provider.rawValue)
                try (script + "\n").write(to: file, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
                controller.agents.binaryOverrides[provider] = file.path
            }
            try FileManager.default.createDirectory(at: controller.agents.probeDirectory, withIntermediateDirectories: true)
            controller.agents.refreshBinaryStatus()
        } catch { t.check(false, "prepare provider fixtures: \(error)"); return }

        func completedBlock(_ id: UUID?, in canvas: UUID) async -> BlockNode? {
            guard let id else { return nil }
            for _ in 0..<150 {
                if let block = controller.documents[canvas]?.block(id), !block.status.isActive { return block }
                try? await Task.sleep(for: .milliseconds(40))
            }
            return controller.documents[canvas]?.block(id)
        }
        let canvas = controller.createCanvasDocument()
        controller.mutateCanvas(canvas) { $0.workspacePath = controller.agents.probeDirectory.path }
        let session = WindowSession(controller: controller, initialCanvasId: canvas)
        session.setPolicy(.requestReview)
        let firstId = session.submitPrompt("Debug the repository fixture.", parentId: nil, agent: .antigravity,
                                          model: nil, effort: nil, useAuto: true)
        let first = await completedBlock(firstId, in: canvas)
        if first?.status != .completed || first?.agent != .claude {
            print("  fixture route: \(first?.agent.rawValue ?? "nil"), \(first?.status.rawValue ?? "nil"), \(first?.errorMessage ?? "no error")")
        }
        t.check(first?.agent == .claude && first?.autoSwitchedFrom == .codex && first?.status == .completed &&
                first?.responseMarkdown == "Fixture response", "Auto falls back on the same card after a startup rejection")
        t.check(first?.modelId == "sonnet" && first?.effortLevel == "high",
                "the selected provider's discovered catalog determines model and effort")
        t.check(session.activeCanvas?.blocks.count == 1 && session.activeCanvas?.permissionPolicy == .requestReview &&
                controller.preferences.defaultModels[AgentProvider.claude.rawValue] == nil,
                "fallback neither adds a card nor changes permissions or remembered choices")

        let followId = session.submitPrompt("Explain that.", parentId: firstId, agent: .antigravity,
                                           model: nil, effort: nil, useAuto: true)
        let follow = await completedBlock(followId, in: canvas)
        t.check(follow?.acpSessionId != nil && follow?.acpSessionId == first?.acpSessionId &&
                follow?.status == .completed, "an automatic follow-up reuses the live provider session")
        let manualId = session.submitPrompt("Debug this next.", parentId: nil, agent: .claude,
                                            model: "haiku", effort: "low")
        let manual = await completedBlock(manualId, in: canvas)
        t.check(manual?.autoIntent == nil && manual?.modelId == "haiku" && manual?.status == .completed,
                "explicit provider and model submissions bypass Auto")

        t.check(controller.autoRoutingQuota(.codex) == .exhausted, "the rejected provider is remembered for subsequent turns")
        controller.preferences.autoQuotaReset = nil // Independently exercise the acknowledged-turn path.
        let lateCanvas = controller.createCanvasDocument()
        controller.mutateCanvas(lateCanvas) { $0.workspacePath = controller.agents.probeDirectory.path }
        session.selectCanvas(lateCanvas)
        let lateId = session.submitPrompt("Debug this fixture-after-ack.", parentId: nil, agent: .antigravity,
                                          model: nil, effort: nil, useAuto: true)
        let late = await completedBlock(lateId, in: lateCanvas)
        t.check(late?.agent == .codex && late?.status == .error && late?.autoSwitchedFrom == nil &&
                late?.codexTurnId == "accepted", "an accepted Codex turn is never replayed after failure")
        let quotaCanvas = controller.createCanvasDocument()
        controller.mutateCanvas(quotaCanvas) { $0.workspacePath = controller.agents.probeDirectory.path }
        let bannerId = controller.submitPrompt("Evaluate fixture-limit-banner.", in: quotaCanvas, parentId: nil,
            agent: .claude, model: nil, effort: nil, useAuto: true)
        let banner = await completedBlock(bannerId, in: quotaCanvas)
        t.check(banner?.agent == .antigravity && banner?.autoSwitchedFrom == .claude && banner?.status == .completed &&
                banner?.responseMarkdown == "Fixture response", "a bare Claude quota banner reroutes the same card without leaking into the answer")
        controller.flushAllSync()
        t.check(controller.store.loadPreferences().autoQuotaReset?[AgentProvider.claude.rawValue].map { $0 > Date() } == true,
                "the confirmed Claude cooldown survives a reload")
        let nextId = controller.submitPrompt("Evaluate one more question.", in: quotaCanvas, parentId: nil,
            agent: .claude, model: nil, effort: nil, useAuto: true)
        let next = await completedBlock(nextId, in: quotaCanvas)
        t.check(next?.agent == .antigravity && next?.autoSwitchedFrom == nil && next?.status == .completed,
                "subsequent prompts avoid Claude while it is capped")
        controller.preferences.autoQuotaReset = nil
        let protectedId = controller.submitPrompt("Evaluate fixture-limit-after-work.", in: quotaCanvas, parentId: nil,
            agent: .claude, model: nil, effort: nil, useAuto: true)
        let protected = await completedBlock(protectedId, in: quotaCanvas)
        t.check(protected?.agent == .claude && protected?.status == .error &&
                protected?.toolCalls.count == 1 && protected?.autoSwitchedFrom == nil,
                "a quota banner after tool work does not replay the turn")
        controller.preferences.autoQuotaReset = nil
        let metaId = controller.submitPrompt("Evaluate fixture-usage-metadata.", in: quotaCanvas, parentId: nil,
            agent: .claude, model: nil, effort: nil, useAuto: true)
        let metadata = await completedBlock(metaId, in: quotaCanvas)
        let afterMetaId = controller.submitPrompt("Evaluate another question.", in: quotaCanvas, parentId: metaId,
            agent: .claude, model: nil, effort: nil, useAuto: true)
        let afterMetadata = await completedBlock(afterMetaId, in: quotaCanvas)
        t.check(metadata?.agent == .claude && metadata?.status == .completed &&
                controller.autoRoutingQuota(.claude) == .low && afterMetadata?.agent == .antigravity,
                "Claude's live usage metadata moves even a follow-up to a provider with more headroom")
        let structuredCanvas = controller.createCanvasDocument()
        controller.mutateCanvas(structuredCanvas) { $0.workspacePath = controller.agents.probeDirectory.path }
        let structuredId = controller.submitPrompt("Evaluate fixture-structured-limit.", in: structuredCanvas, parentId: nil,
            agent: .claude, model: nil, effort: nil)
        let structured = await completedBlock(structuredId, in: structuredCanvas)
        t.check(structured?.status == .error && structured?.failureKind == .rateLimited &&
                controller.autoRoutingQuota(.claude) == .exhausted,
                "a structured Claude rejection is recorded even from an explicitly chosen model")
        controller.preferences.autoQuotaReset = nil
        controller.quotaService.recordObservedWindow(provider: .claude, windowLabel: "five_hour", remainingFraction: 0.8, resetAt: nil)
        let scopedCanvas = controller.createCanvasDocument()
        controller.mutateCanvas(scopedCanvas) { $0.workspacePath = controller.agents.probeDirectory.path }
        let scopedId = controller.submitPrompt("Evaluate fixture-model-limit.", in: scopedCanvas, parentId: nil,
            agent: .claude, model: nil, effort: nil, useAuto: true)
        let scoped = await completedBlock(scopedId, in: scopedCanvas)
        t.check(scoped?.status == .completed && scoped?.agent == .claude && scoped?.modelId == "haiku" &&
                controller.preferences.autoQuotaReset?["claude/opus"] != nil &&
                controller.autoRoutingQuota(.claude) == .available,
                "an Opus-only rejection retries the same card on Haiku and leaves Claude available")
    }
}
