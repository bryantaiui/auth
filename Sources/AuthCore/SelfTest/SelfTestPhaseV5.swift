import AppKit
import Foundation
import SwiftUI

/// `Auth --self-test v5`: V5 verification gates covering live quota & Claude JSONL parsers,
/// `interaction_` question guard & fail-closed path checks, FailureClassifier, ToolCall 16 KB cap,
/// AttentionManager priority, hidden-ref GitCheckpoints (no index clobber / `.gitignore` preserved),
/// isolated GitWorktreeEngine variants, PlanExtractor, ComposerPowerUps, ProjectKnowledgeEngine,
/// and backward-compatible V1–V4 JSON decoding.
extension SelfTestRunner {
    static func runPhaseV5(_ t: Context) {
        v5QuotasAndClaudeJSONL(t)
        v5PermissionsAndFailures(t)
        v5AttentionManager(t)
        v5GitCheckpoints(t)
        v5GitWorktrees(t)
        v5PlanExtractor(t)
        v5ComposerPowerUps(t)
        v5ProjectKnowledgeAndContext(t)
        v5BackwardCompatibility(t)
        v5CanvasNavigationAndSharpness(t)
        v5PerformanceAndMemoryHygiene(t)
    }

    private static func onMainSync<T>(_ body: @MainActor () -> T) -> T {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { body() }
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated { body() }
        }
    }

    // MARK: 1 — Live Quotas & Claude JSONL Analytics

    static func v5QuotasAndClaudeJSONL(_ t: Context) {
        t.begin("V5 · QuotaService (agy usage JSON & Claude JSONL)")

        let sampleJSON = """
        {
          "status": "SUCCESS",
          "command": {
            "data": {
              "groups": [
                {
                  "name": "Gemini",
                  "buckets": [
                    {
                      "name": "Gemini 4 Neon",
                      "window": "5h",
                      "remaining_fraction": 0.72,
                      "reset_time": "2099-05-01T12:00:00Z"
                    },
                    {
                      "name": "Weekly Pool",
                      "window": "weekly",
                      "remaining_fraction": 0.40,
                      "reset_time": "2099-05-07T00:00:00Z"
                    }
                  ]
                }
              ]
            }
          }
        }
        """
        let snap = QuotaService.parseAntigravityUsageJSON(Data(sampleJSON.utf8))
        t.check(snap != nil && snap?.errorMessage == nil, "parses valid agy usage JSON")
        t.check(snap?.buckets.count == 2, "extracts all quota buckets")
        t.check(abs((snap?.lowestRemainingFraction ?? 0) - 0.40) < 0.001, "computes lowestRemainingFraction")
        t.check(snap?.buckets.first?.resetTime != nil, "parses ISO8601 reset_time")

        let now = Date(timeIntervalSince1970: 1_000_000)
        let countdown = QuotaService.formatCountdown(to: now.addingTimeInterval(2 * 3600 + 15 * 60), from: now)
        t.check(countdown == "2h 15m", "formats relative reset countdown (\(countdown))")

        let jsonl = [
            #"{"message":{"id":"m1","role":"assistant","model":"claude-sonnet-4-5","usage":{"input_tokens":1000,"output_tokens":500,"cache_creation_input_tokens":200,"cache_read_input_tokens":3000}}}"#,
            #"{"message":{"id":"m1","role":"assistant","model":"claude-sonnet-4-5","usage":{"input_tokens":1000,"output_tokens":500,"cache_creation_input_tokens":200,"cache_read_input_tokens":3000}}}"#,
            #"{"message":{"id":"m2","role":"assistant","model":"<synthetic>","usage":{"input_tokens":9999,"output_tokens":9999}}}"#,
            #"{"message":{"id":"m3","role":"assistant","model":"claude-opus-4","usage":{"input_tokens":100,"output_tokens":50,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}"#
        ].joined(separator: "\n")
        var seen = Set<String>()
        let parsed = QuotaService.parseClaudeJSONLData(Data(jsonl.utf8), seenMessageIds: &seen)
        t.check(parsed.inputTokens == 1100, "deduplicates message.id and skips <synthetic> input tokens (\(parsed.inputTokens))")
        t.check(parsed.outputTokens == 550, "deduplicates output tokens (\(parsed.outputTokens))")
        t.check(parsed.cacheCreationTokens == 200 && parsed.cacheReadTokens == 3000, "tracks cache creation & cache read tokens")
        t.check(parsed.estimatedCostUSD > 0.005, "estimates Claude cost in USD")
    }

    // MARK: 2 — interaction_ Question Guard, Fail-Closed Paths, Truncation & FailureClassifier

    static func v5PermissionsAndFailures(_ t: Context) {
        t.begin("V5 · Permission hardening, FailureClassifier & output cap")

        let questionParams: JSONValue = [
            "sessionId": "s1",
            "toolCall": [
                "toolCallId": "interaction_99",
                "title": "Which database migration strategy do you prefer?",
                "kind": "execute",
                "_meta": ["agy": ["security": ["warning": "Clarifying prompt before continuing"]]]
            ],
            "options": [
                ["optionId": "opt1", "name": "Proceed", "kind": "allow_once", "securityWarning": "May modify schema"]
            ]
        ]
        let req = PendingPermissionRequest(rpcId: .int(1), provider: .antigravity, params: questionParams)
        t.check(req.isUserQuestion, "detects interaction_ prefix as clarifying user question")
        t.check(req.securityWarning == "Clarifying prompt before continuing", "extracts securityWarning metadata")
        t.check(!WorkspaceController.shouldAutoApprove(
            policy: .turbo,
            kind: req.kind,
            locations: req.locations,
            workspace: "/tmp/ws",
            isUserQuestion: req.isUserQuestion,
            hasUnverifiablePaths: false
        ), "never auto-approves interaction_ questions even in .turbo mode")

        let escapeToolCall: JSONValue = [
            "kind": "edit",
            "rawInput": ["file_path": "/etc/passwd"]
        ]
        let checkedEscape = ACPParsing.extractCheckedPaths(from: escapeToolCall)
        t.check(checkedEscape.paths.contains("/etc/passwd"), "extractCheckedPaths inspects rawInput path keys")
        t.check(!WorkspaceController.shouldAutoApprove(
            policy: .auto,
            kind: "edit",
            locations: checkedEscape.paths,
            workspace: "/tmp/ws",
            hasUnverifiablePaths: checkedEscape.hasUnverifiablePaths
        ), ".auto denies rawInput outside-workspace path")

        let badPathToolCall: JSONValue = [
            "kind": "edit",
            "locations": [["path": "/tmp/ws/a.swift"]],
            "rawInput": ["destination": ""]
        ]
        let unverifiable = ACPParsing.extractCheckedPaths(from: badPathToolCall)
        t.check(unverifiable.hasUnverifiablePaths, "empty rawInput path marks hasUnverifiablePaths")
        t.check(!WorkspaceController.shouldAutoApprove(
            policy: .auto,
            kind: "edit",
            locations: unverifiable.paths,
            workspace: "/tmp/ws",
            hasUnverifiablePaths: unverifiable.hasUnverifiablePaths
        ), ".auto fails closed when hasUnverifiablePaths is true")

        // FailureClassifier
        t.check(FailureClassifier.classify(message: "401 Unauthorized: OAuth expired").kind == .authentication, "classifies auth failures")
        let quotaClass = FailureClassifier.classify(message: "Quota exhausted; resets in 2h 15m")
        t.check(quotaClass.kind == .quotaExhausted && quotaClass.resetAt != nil, "classifies quotaExhausted + relative reset timer")
        t.check(FailureClassifier.classify(message: "429 Too Many Requests rate limit").kind == .rateLimited, "classifies rateLimited")
        t.check(FailureClassifier.classify(message: "Prompt is too long: maximum context length exceeded").kind == .contextTooLong, "classifies contextTooLong")
        t.check(FailureClassifier.classify(message: "model not found on endpoint").kind == .modelUnavailable, "classifies modelUnavailable")
        t.check(FailureClassifier.classify(message: "blocked by safety content policy").kind == .providerRefused, "classifies providerRefused")
        t.check(FailureClassifier.classify(error: ACPError.processExited(status: 1, stderr: ["boom"])).kind == .agentExited, "classifies agentExited")

        // 16 KB ToolCall output cap
        var rec = ToolCallRecord(id: "tc1", title: "Run build", status: "completed")
        let bigOutput = String(repeating: "X", count: 32_000)
        WorkspaceController.merge(into: &rec, from: ["rawOutput": .string(bigOutput)])
        t.check(rec.outputText.count <= WorkspaceController.maxToolOutputChars + 32
                && rec.outputText.contains("… [truncated]"), "truncates huge ToolCallRecord outputText cleanly")
    }

    // MARK: 3 — AttentionManager Priority & Jump Ordering

    static func v5AttentionManager(_ t: Context) {
        t.begin("V5 · AttentionManager priority & unread state")
        let c1 = UUID()
        let c2 = UUID()
        let c3 = UUID()

        onMainSync {
            let mgr = AttentionManager()
            mgr.notifyBlockFinished(
                canvasId: c2,
                blockId: UUID(),
                status: .completed,
                currentlyViewingCanvasId: c3,
                notificationsEnabled: false,
                soundEnabled: false
            )
            t.check(mgr.attentionState(for: c1, isStreaming: false, hasPendingPermission: true) == .blocked, "blocked state recognized")
            t.check(mgr.attentionState(for: c2, isStreaming: false, hasPendingPermission: false) == .doneUnread, "doneUnread recognized")
            t.check(mgr.attentionState(for: c3, isStreaming: true, hasPendingPermission: false) == .working, "working state recognized")

            let next1 = mgr.nextAttentionCanvasId(
                orderedCanvasIds: [c3, c2, c1],
                streamingCanvasIds: [c3],
                blockedCanvasIds: [c1],
                currentCanvasId: c3
            )
            t.check(next1 == c1, "jump next prioritizes blocked before working/unread")

            mgr.markCanvasViewed(c2)
            t.check(mgr.attentionState(for: c2, isStreaming: false, hasPendingPermission: false) == .idle, "viewing canvas clears unread state")
            mgr.shutdown()
        }
    }

    // MARK: 4 — Hidden-Ref Git Checkpoints

    static func v5GitCheckpoints(_ t: Context) {
        t.begin("V5 · GitCheckpointEngine (temp index isolation & safe restore)")
        let repo = t.tempDirectory("git-ckpt")
        defer { try? FileManager.default.removeItem(at: repo) }

        func git(_ args: [String]) -> GitCheckpointEngine.CommandResult {
            GitCheckpointEngine.runGit(args, in: repo.path)
        }

        _ = git(["init"])
        _ = git(["config", "user.email", "test@auth.local"])
        _ = git(["config", "user.name", "Auth SelfTest"])

        let aURL = repo.appendingPathComponent("a.txt")
        let stagedURL = repo.appendingPathComponent("staged.txt")
        let envURL = repo.appendingPathComponent(".env")
        let ignoreURL = repo.appendingPathComponent(".gitignore")

        try? "initial\n".write(to: aURL, atomically: true, encoding: .utf8)
        try? "base\n".write(to: stagedURL, atomically: true, encoding: .utf8)
        try? ".env\n".write(to: ignoreURL, atomically: true, encoding: .utf8)
        try? "SECRET=keep\n".write(to: envURL, atomically: true, encoding: .utf8)
        _ = git(["add", "a.txt", "staged.txt", ".gitignore"])
        _ = git(["commit", "-m", "initial commit"])

        // Stage a separate file edit in real .git/index — must stay untouched by captureCheckpoint!
        try? "staged change\n".write(to: stagedURL, atomically: true, encoding: .utf8)
        _ = git(["add", "staged.txt"])
        let indexBefore = git(["diff", "--cached", "--name-only"]).stdout

        let beforeRef = "refs/auth/checkpoints/t1-before"
        let capturedBefore = GitCheckpointEngine.captureCheckpoint(in: repo.path, refName: beforeRef, message: "before")
        t.check(capturedBefore == beforeRef, "captures hidden ref checkpoint under refs/auth/checkpoints/")
        let indexAfter = git(["diff", "--cached", "--name-only"]).stdout
        t.check(indexBefore == indexAfter, "captureCheckpoint does not modify user's real .git/index")

        // Make changes and capture after snapshot
        try? "modified by agent\n".write(to: aURL, atomically: true, encoding: .utf8)
        let extraURL = repo.appendingPathComponent("extra.txt")
        try? "new file\n".write(to: extraURL, atomically: true, encoding: .utf8)
        let afterRef = "refs/auth/checkpoints/t1-after"
        let capturedAfter = GitCheckpointEngine.captureCheckpoint(in: repo.path, refName: afterRef, message: "after")
        t.check(capturedAfter == afterRef, "captures post-turn checkpoint")

        let refDiffs = GitCheckpointEngine.diffRefs(in: repo.path, from: beforeRef, to: afterRef)
        t.check(refDiffs.contains(where: { $0.path == "a.txt" }) && refDiffs.contains(where: { $0.path == "extra.txt" }),
                "diffRefs detects modified and created files")

        // Restore beforeRef -> restores a.txt, removes extra.txt, preserves .gitignore'd .env!
        let restored = GitCheckpointEngine.restoreCheckpoint(in: repo.path, ref: beforeRef)
        t.check(restored, "restoreCheckpoint succeeds")
        t.check((try? String(contentsOf: aURL, encoding: .utf8)) == "initial\n", "restores file contents cleanly")
        t.check(!FileManager.default.fileExists(atPath: extraURL.path), "removes non-ignored file created after checkpoint")
        t.check((try? String(contentsOf: envURL, encoding: .utf8)) == "SECRET=keep\n", "never deletes .gitignored .env during restore")
        let backupRefs = git(["for-each-ref", "--format=%(refname)", "refs/auth/checkpoints/pre-restore-*"]).stdout
        t.check(!backupRefs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "creates pre-restore automatic backup checkpoint")
    }

    // MARK: 5 — Isolated Git Worktrees & Variant Merge

    static func v5GitWorktrees(_ t: Context) {
        t.begin("V5 · GitWorktreeEngine (parallel isolation, apply & cleanup)")
        let repo = t.tempDirectory("git-wt")
        defer { try? FileManager.default.removeItem(at: repo) }

        func git(_ args: [String], in dir: String = repo.path) -> GitCheckpointEngine.CommandResult {
            GitCheckpointEngine.runGit(args, in: dir)
        }

        _ = git(["init"])
        _ = git(["config", "user.email", "test@auth.local"])
        _ = git(["config", "user.name", "Auth SelfTest"])

        let srcURL = repo.appendingPathComponent("code.swift")
        let ignoreURL = repo.appendingPathComponent(".gitignore")
        let envURL = repo.appendingPathComponent(".env")
        try? "let version = 1\n".write(to: srcURL, atomically: true, encoding: .utf8)
        try? ".env\n".write(to: ignoreURL, atomically: true, encoding: .utf8)
        try? "API_TOKEN=secret\n".write(to: envURL, atomically: true, encoding: .utf8)
        _ = git(["add", "code.swift", ".gitignore"])
        _ = git(["commit", "-m", "base"])

        // Dirty edit before branching variants
        let untrackedURL = repo.appendingPathComponent("notes.txt")
        try? "dirty-note\n".write(to: untrackedURL, atomically: true, encoding: .utf8)

        let gid = UUID()
        let hAgy = GitWorktreeEngine.createVariantWorktree(baseRepoPath: repo.path, provider: .antigravity, variantGroupId: gid)
        let hClaude = GitWorktreeEngine.createVariantWorktree(baseRepoPath: repo.path, provider: .claude, variantGroupId: gid)
        defer {
            if let hAgy { GitWorktreeEngine.removeWorktree(path: hAgy.path, branch: hAgy.branch, baseRepoPath: repo.path) }
            if let hClaude { GitWorktreeEngine.removeWorktree(path: hClaude.path, branch: hClaude.branch, baseRepoPath: repo.path) }
            try? FileManager.default.removeItem(at: GitWorktreeEngine.worktreesRoot.appendingPathComponent(gid.uuidString))
        }

        t.check(hAgy != nil && hClaude != nil, "creates separate git worktrees for Antigravity and Claude")
        if let hAgy, let hClaude {
            t.check(hAgy.path != hClaude.path, "variant worktree paths are distinct")
            t.check(FileManager.default.fileExists(atPath: (hAgy.path as NSString).appendingPathComponent(".env")),
                    "propagates .env into variant worktree")
            t.check(FileManager.default.fileExists(atPath: (hAgy.path as NSString).appendingPathComponent("notes.txt")),
                    "propagates dirty untracked files into variant worktree")

            // Mutate only Antigravity worktree
            let wtCode = URL(fileURLWithPath: hAgy.path).appendingPathComponent("code.swift")
            try? "let version = 2\n".write(to: wtCode, atomically: true, encoding: .utf8)
            let diffs = GitWorktreeEngine.variantDiffs(worktreePath: hAgy.path, baseCommit: hAgy.baseCommit)
            t.check(diffs.contains(where: { $0.path == "code.swift" }), "variantDiffs reports worktree modification")

            // Apply winner to main repo
            let res = GitWorktreeEngine.applyVariantToMainRepo(
                worktreePath: hAgy.path,
                baseRepoPath: repo.path,
                baseCommit: hAgy.baseCommit
            )
            let appliedOk = { if case .success = res { return true }; return false }()
            t.check(appliedOk, "applyVariantToMainRepo cleanly patches main repo")
            t.check((try? String(contentsOf: srcURL, encoding: .utf8)) == "let version = 2\n",
                    "winner edit lands in main workspace")
            let preApply = git(["for-each-ref", "--format=%(refname)", "refs/auth/checkpoints/pre-apply-*"]).stdout
            t.check(!preApply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    "creates pre-apply backup checkpoint before merging")

            GitWorktreeEngine.removeWorktree(path: hAgy.path, branch: hAgy.branch, baseRepoPath: repo.path)
            t.check(!FileManager.default.fileExists(atPath: hAgy.path), "removeWorktree removes worktree directory")
        }
    }

    // MARK: 6 — PlanExtractor

    static func v5PlanExtractor(_ t: Context) {
        t.begin("V5 · PlanExtractor")
        let md = """
        Here is the migration plan:

        1. Create the schema types
        - [ ] Update parser and validator
        - [x] Already verified existing baseline
        ### Step 4: Wire UI controls

        ```swift
        // Code comment should not become a step:
        // 1. Not a real step
        ```
        """
        let steps = PlanExtractor.extractSteps(from: md)
        t.check(steps.count == 4, "extracts numbered, checkbox, and heading steps while skipping fenced code blocks (got \(steps.count))")
        t.check(steps.first?.title == "Create the schema types", "extracts first step cleanly")
        t.check(steps.count >= 3 && steps[2].isCompleted, "preserves [x] completed flag")
    }

    // MARK: 7 — ComposerPowerUps

    static func v5ComposerPowerUps(_ t: Context) {
        t.begin("V5 · ComposerPowerUps (mentions, formatting, QuickCommands, Stash)")

        let tok1 = ComposerMentionParser.activeToken(in: "Inspect @Sources/Auth")
        t.check(tok1?.kind == .mention && tok1?.query == "Sources/Auth", "detects trailing @file token")
        let tok2 = ComposerMentionParser.activeToken(in: "/fix")
        t.check(tok2?.kind == .slash && tok2?.query == "fix", "detects trailing /slash token")
        let tok3 = ComposerMentionParser.activeToken(in: "Use $bryant")
        t.check(tok3?.kind == .skill && tok3?.query == "bryant", "detects trailing $skill token")
        t.check(ComposerMentionParser.activeToken(in: "/usr/bin/env") == nil, "does not misclassify filesystem path as slash command")

        let refs = ComposerMentionParser.extractReferencedFiles(from: "Compare @Sources/A.swift and @README.md please")
        t.check(refs == ["Sources/A.swift", "README.md"], "extracts referenced @files in order")

        let expanded = QuickCommand.builtIns[0].expand(input: "Auth flow", selection: "func foo() {}")
        t.check(expanded.contains("func foo() {}") && expanded.contains("Auth flow"), "QuickCommand expands {{selection}} and {{input}}")

        let plain = ComposerPromptFormatter.format(prompt: "Hello world", reviewComments: [], citations: [], referencedFiles: [])
        t.check(plain == "Hello world", "returns unmodified prompt when no attachments exist")

        let formatted = ComposerPromptFormatter.format(
            prompt: "Please apply these.",
            reviewComments: [ReviewCommentChip(filePath: "Sources/A.swift", lineNumber: 42, linePreview: "let x = 1", comment: "Use constant")],
            citations: [CitedExcerptChip(sourceBlockId: nil, sourceTitle: "Architecture", excerpt: "Keep functions small.")],
            referencedFiles: ["Sources/A.swift"]
        )
        t.check(formatted.contains("<review_comments>")
                && formatted.contains("Sources/A.swift:42")
                && formatted.contains("<cited_excerpts>")
                && formatted.contains("<referenced_files>"),
                "formats review comments, citations, and referenced files cleanly")

        let stashRoot = t.tempDirectory("stash")
        defer { try? FileManager.default.removeItem(at: stashRoot) }
        let canvasId = UUID()
        onMainSync {
            let store = PromptStashStore(rootDirectory: stashRoot)
            store.stash("Draft prompt to save", for: canvasId)
            store.recordHistory("Turn one", for: canvasId)
            store.recordHistory("Turn two", for: canvasId)
            t.check(store.stashes[canvasId]?.text == "Draft prompt to save", "stashes draft in memory")
            t.check(store.history(for: canvasId) == ["Turn one", "Turn two"], "records per-canvas prompt history")
            t.check(store.popStash(for: canvasId) == "Draft prompt to save", "pops stashed draft")
            t.check(store.stashes[canvasId] == nil, "pop removes stash")
        }
    }

    // MARK: 8 — ProjectKnowledgeEngine & Bounded Context Injection

    static func v5ProjectKnowledgeAndContext(_ t: Context) {
        t.begin("V5 · ProjectKnowledgeEngine & <project_knowledge> context cap")
        let ws = t.tempDirectory("knowledge-ws")
        let outside = t.tempDirectory("knowledge-outside")
        defer {
            try? FileManager.default.removeItem(at: ws)
            try? FileManager.default.removeItem(at: outside)
        }

        try? "Prefer small pure helpers.\n".write(to: ws.appendingPathComponent(".cursorrules"), atomically: true, encoding: .utf8)
        let skillDir = ws.appendingPathComponent(".claude/skills/perf-audit", isDirectory: true)
        try? FileManager.default.createDirectory(at: skillDir, withIntermediateDirectories: true)
        try? "# Perf Audit\nCheck hot paths.\n".write(to: skillDir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        // Malicious/escaped symlink inside .cursor/rules/ pointing outside root -> must be skipped
        let cursorDir = ws.appendingPathComponent(".cursor/rules", isDirectory: true)
        try? FileManager.default.createDirectory(at: cursorDir, withIntermediateDirectories: true)
        let secret = outside.appendingPathComponent("secret.mdc")
        try? "DO NOT EXFILTRATE".write(to: secret, atomically: true, encoding: .utf8)
        try? FileManager.default.createSymbolicLink(at: cursorDir.appendingPathComponent("escape.mdc"), withDestinationURL: secret)

        let scanned = ProjectKnowledgeEngine.scanWorkspace(ws.path)
        t.check(scanned.contains(where: { $0.kind == .repoRule && $0.title == ".cursorrules" }), "discovers .cursorrules")
        t.check(scanned.contains(where: { $0.kind == .skill && $0.title == "perf-audit" }), "discovers repo .claude/skills/*/SKILL.md")
        t.check(!scanned.contains(where: { $0.content.contains("DO NOT EXFILTRATE") }), "ignores symlinks pointing outside workspace root")

        var lessonBlock = BlockNode(position: .zero, agent: .claude, promptText: "Always run swift build after each edit.")
        lessonBlock.status = .completed
        let lessons = ProjectKnowledgeEngine.extractLessons(from: [lessonBlock])
        t.check(lessons.count == 1 && lessons.first?.kind == .learnedLesson, "extracts Always/Never/Prefer lessons from completed blocks")

        var doc = CanvasDocument(title: "Knowledge Test")
        let bNew = BlockNode(position: .zero, agent: .antigravity, promptText: "Implement feature")
        doc.blocks = [lessonBlock, bNew]
        let oversized = ProjectKnowledgeItem(id: "k1", kind: .repoRule, title: "Big Rule", sourcePath: nil, content: String(repeating: "R", count: 12_000))
        let res = CanvasContextBuilder.buildPrompt(doc: doc, blockId: bNew.id, reusingSession: nil, knowledgeItems: [oversized])
        t.check(res.text.contains("<project_knowledge>"), "injects <project_knowledge> block when enabled items exist")
        t.check(res.text.count <= CanvasContextBuilder.maxTotalContextChars + 300,
                "keeps combined context envelope bounded near 28k budget (\(res.text.count))")
    }

    // MARK: 9 — Backward-Compatible V1–V4 Decoding

    static func v5BackwardCompatibility(_ t: Context) {
        t.begin("V5 · Backward-compatible JSON decoding")

        let legacyBlockJSON = #"{"promptText":"Legacy card"}"#
        let decodedBlock = try? CanvasStore.makeDecoder().decode(BlockNode.self, from: Data(legacyBlockJSON.utf8))
        t.check(decodedBlock != nil && decodedBlock?.failureKind == nil && decodedBlock?.worktreePath == nil,
                "decodes legacy BlockNode JSON missing all V5 keys")

        let legacyPrefsJSON = #"{"appearance":"dark"}"#
        let decodedPrefs = try? CanvasStore.makeDecoder().decode(Preferences.self, from: Data(legacyPrefsJSON.utf8))
        t.check(decodedPrefs != nil
                && decodedPrefs?.notificationsEnabled == true
                && decodedPrefs?.keepAwakeWhileStreaming == true
                && decodedPrefs?.isolateAskBothWorktrees == true
                && decodedPrefs?.quickCommands == QuickCommand.builtIns,
                "decodes legacy Preferences JSON with V5 defaults")

        let legacyCanvasJSON = #"{"title":"Legacy Canvas","blocks":[]}"#
        let decodedCanvas = try? CanvasStore.makeDecoder().decode(CanvasDocument.self, from: Data(legacyCanvasJSON.utf8))
        t.check(decodedCanvas != nil && decodedCanvas?.enabledKnowledgeIds == [],
                "decodes legacy CanvasDocument JSON missing enabledKnowledgeIds")
    }

    // MARK: 10 — Canvas Pan Unlock & Crisp Zoom Rasterization

    static func v5CanvasNavigationAndSharpness(_ t: Context) {
        t.begin("V5 · Canvas pan unlock & crisp zoomed rasterization")

        // targetContentsScale quantization + 8192px texture clamp
        onMainSync {
            let s08 = HitClippedHostingView<EmptyView>.targetContentsScale(effectiveScale: 0.8, backingScale: 2.0, maxLayerDimension: 500)
            let s10 = HitClippedHostingView<EmptyView>.targetContentsScale(effectiveScale: 1.0, backingScale: 2.0, maxLayerDimension: 500)
            let s13 = HitClippedHostingView<EmptyView>.targetContentsScale(effectiveScale: 1.3, backingScale: 2.0, maxLayerDimension: 500)
            let s20 = HitClippedHostingView<EmptyView>.targetContentsScale(effectiveScale: 2.0, backingScale: 2.0, maxLayerDimension: 500)
            let s30 = HitClippedHostingView<EmptyView>.targetContentsScale(effectiveScale: 3.0, backingScale: 2.0, maxLayerDimension: 500)
            let sHuge = HitClippedHostingView<EmptyView>.targetContentsScale(effectiveScale: 3.0, backingScale: 2.0, maxLayerDimension: 3000)
            let sAreaCap = HitClippedHostingView<EmptyView>.targetContentsScale(effectiveScale: 2.0, backingScale: 2.0, maxLayerDimension: 500, layerArea: 1_500_000)

            t.check(abs(s08 - 2.0) < 0.001, "0.8× zoom keeps native backingScale 2.0")
            t.check(abs(s10 - 2.0) < 0.001, "1.0× zoom keeps native backingScale 2.0")
            t.check(abs(s13 - 3.0) < 0.001, "1.3× zoom quantizes to 1.5× -> contentsScale 3.0")
            t.check(abs(s20 - 4.0) < 0.001, "2.0× zoom sharpens to contentsScale 4.0")
            t.check(abs(s30 - 4.0) < 0.001, "3.0× zoom caps at contentsScale 4.0")
            t.check(abs(sHuge - 2.0) < 0.001, "large 3000pt layer clamps safely within 8192px Metal texture limit (\(sHuge))")
            t.check(abs(sAreaCap - 2.0) < 0.001, "large 1.5M pt^2 layer area caps safely at <= 4M px VRAM budget (\(sAreaCap))")
        }

        // MarkdownContentView allowHorizontalScroll participates in Equatable
        let mvScroll = MarkdownContentView(markdown: "```swift\nlet a = 1\n```", allowHorizontalScroll: true)
        let mvNoScroll = MarkdownContentView(markdown: "```swift\nlet a = 1\n```", allowHorizontalScroll: false)
        t.check(mvScroll != mvNoScroll, "MarkdownContentView Equatable distinguishes allowHorizontalScroll")

        // MathTypesetter 3× backing pixel density
        let box = MathTypesetter.render(tex: "x^2 + y^2 = r^2", fontSize: 16, display: true, isDark: true)
        let rep = box.image.representations.first as? NSBitmapImageRep
        let expectedPxW = Int(box.size.width * 3.0)
        t.check(rep != nil && rep?.pixelsWide == expectedPxW,
                "MathTypesetter renders at 3× pixel density (\(rep?.pixelsWide ?? 0)px for \(box.size.width)pt)")
    }

    // MARK: 11 — Wave 4 Performance & Memory Hygiene

    static func v5PerformanceAndMemoryHygiene(_ t: Context) {
        t.begin("V5 · Performance caches, FNV determinism & memory bounds")

        // 1. PlanExtractor cache hit parity
        let planBid = UUID()
        let stamp = Date()
        let planMD = "1. Inspect code\n2. Optimize bottleneck\n"
        let p1 = PlanExtractor.cachedSteps(for: planBid, updatedAt: stamp, markdown: planMD)
        let p2 = PlanExtractor.cachedSteps(for: planBid, updatedAt: stamp, markdown: planMD)
        t.check(p1.count == 2 && p1 == p2, "PlanExtractor.cachedSteps caches identical plans cleanly")

        // 2. MarkdownRenderCache compact keys distinguish equal-length distinct strings + clearAll works
        let a1 = MarkdownRenderCache.shared.inlineAttributed("aaaa", size: 13, workspace: nil)
        let a2 = MarkdownRenderCache.shared.inlineAttributed("bbbb", size: 13, workspace: nil)
        t.check(String(a1.characters) == "aaaa" && String(a2.characters) == "bbbb" && a1 != a2,
                "MarkdownRenderCache 128-bit compact keys never collide on distinct equal-length strings")
        MarkdownRenderCache.shared.clearAll()
        let a1After = MarkdownRenderCache.shared.inlineAttributed("aaaa", size: 13, workspace: nil)
        t.check(String(a1After.characters) == "aaaa", "MarkdownRenderCache.clearAll() cleanly rebuilds entries")

        // 3. WorkspaceFileIndex.cachedPaths non-blocking sorted list
        let idxDir = t.tempDirectory("ws-idx-cached")
        defer { try? FileManager.default.removeItem(at: idxDir) }
        let sampleSwift = idxDir.appendingPathComponent("Sample.swift")
        try? "struct Sample {}".write(to: sampleSwift, atomically: true, encoding: .utf8)
        _ = WorkspaceFileIndex.shared.indexSync(for: idxDir.path)
        let paths = WorkspaceFileIndex.shared.cachedPaths(for: idxDir.path)
        t.check(paths.contains(where: { $0.hasSuffix("/Sample.swift") }),
                "WorkspaceFileIndex.cachedPaths returns indexed files immediately")

        // 4. JSONSerialization-backed JSONValue.parse Bool vs Int vs Double vs Null parity
        let jsonSample = Data(#"{"t":true,"f":false,"one":1,"zero":0,"half":1.5,"n":null,"nested":[true,2]}"#.utf8)
        let parsed = JSONValue.parse(jsonSample)
        t.check(parsed?["t"] == .bool(true) && parsed?["f"] == .bool(false), "JSONValue.parse preserves Bool true/false")
        t.check(parsed?["one"] == .int(1) && parsed?["zero"] == .int(0), "JSONValue.parse distinguishes Int 1/0 from Bool")
        t.check(parsed?["half"] == .double(1.5) && parsed?["n"] == .null, "JSONValue.parse preserves Double and Null")
        t.check(parsed?["nested"]?[0] == .bool(true) && parsed?["nested"]?[1] == .int(2), "JSONValue.parse preserves array element types")

        // 5. Undo depth preserved at 50 + Deterministic FNV hashes
        let undoDepth = onMainSync { CanvasUndoStack.maxDepth }
        t.check(undoDepth == 50, "CanvasUndoStack.maxDepth remains 50")
        var node = BlockNode(position: .zero, agent: .claude, promptText: "Prefer clean helper functions in Swift")
        node.responseMarkdown = "Sure!"
        node.status = .completed
        let fp1 = CanvasContextBuilder.blockFingerprint(node)
        let fp2 = CanvasContextBuilder.blockFingerprint(node)
        t.check(fp1 == fp2 && !fp1.isEmpty, "CanvasContextBuilder.blockFingerprint is deterministic")
        let l1 = ProjectKnowledgeEngine.extractLessons(from: [node])
        let l2 = ProjectKnowledgeEngine.extractLessons(from: [node])
        t.check(l1.count == 1 && l1.first?.id == l2.first?.id, "ProjectKnowledgeEngine lesson IDs are deterministic")

        // 6. Diff truncation cap at 128 KB + CommandPaletteModel.close() memory cleanup
        onMainSync {
            let bigStr = String(repeating: "a", count: 140 * 1024)
            var rec = ToolCallRecord(id: "t1", title: "edit", kind: "edit", status: "completed")
            let diffUpdate = JSONValue.object([
                "content": .array([
                    .object(["type": "diff", "path": "big.txt", "oldText": "a", "newText": .string(bigStr)])
                ])
            ])
            WorkspaceController.merge(into: &rec, from: diffUpdate)
            t.check((rec.diffs.first?.newText.contains("truncated at 128 KB") ?? false),
                    "WorkspaceController.merge caps oversized diffs at 128 KB")

            let tmpRoot = t.tempDirectory("palette-close")
            let ctrl = WorkspaceController(store: CanvasStore(root: tmpRoot))
            let sess = WindowSession(controller: ctrl)
            sess.palette.open(scope: .all)
            let hadCommands = sess.palette.cachedCommandCount > 0 && !sess.palette.results.isEmpty
            sess.palette.close()
            t.check(hadCommands && sess.palette.cachedCommandCount == 0 && sess.palette.results.isEmpty && sess.palette.query.isEmpty,
                    "CommandPaletteModel.close() releases cached commands, results, and query")
            ctrl.shutdown()
            try? FileManager.default.removeItem(at: tmpRoot)
        }
    }
}
