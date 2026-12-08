import AppKit
import Foundation

extension WorkspaceController {
    // MARK: Creating blocks

    /// Creates a block (root when `parentId == nil`) and starts streaming its answer.
    @discardableResult
    func submitPrompt(_ text: String, in canvasId: UUID, parentId: UUID?, agent: AgentProvider, model: String?, effort: String?,
                      heights: [UUID: CGFloat] = [:], customPosition: CanvasPoint? = nil,
                      focusedBlockIds: Set<UUID> = [], overrideACPPrompt: String? = nil,
                      mergeSourceIds: [UUID]? = nil, recordUndoStep: Bool = true) -> UUID? {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, var doc = documents[canvasId] else { return nil }
        if let pid = parentId {
            guard let parent = doc.block(pid), !parent.status.isActive else { return nil }
        }
        let position: CanvasPoint
        let manuallyPositioned: Bool
        if let customPosition {
            position = customPosition
            manuallyPositioned = true
        } else if let pid = parentId, let parent = doc.block(pid) {
            position = TreeLayoutEngine.positionForNewChild(of: parent, in: doc.blocks, heights: heights)
            manuallyPositioned = false
        } else {
            position = TreeLayoutEngine.positionForNewRoot(in: doc.blocks, heights: heights)
            manuallyPositioned = false
        }
        if recordUndoStep {
            recordUndo(in: canvasId, label: "Create Card")
        }
        let catalog = agents.catalog(agent)
        var block = BlockNode(parentId: parentId, position: position, agent: agent,
                              modelId: model, modelName: catalog.modelOption?.displayName(for: model),
                              effortLevel: effort, promptText: prompt)
        block.isManuallyPositioned = manuallyPositioned
        block.status = .streaming
        block.focusedBlockIds = focusedBlockIds.isEmpty ? nil : Array(focusedBlockIds)
        block.mergeSourceIds = mergeSourceIds
        block.mergeACPPrompt = overrideACPPrompt
        if parentId == nil, doc.blocks.isEmpty, doc.title.hasPrefix("Untitled Canvas") {
            doc.title = Self.title(from: prompt)
        }
        doc.blocks.append(block)
        doc.updatedAt = Date()
        documents[canvasId] = doc
        rememberComposerChoice(agent: agent, model: model, effort: effort)
        saveNow(canvasId)

        let blockId = block.id
        streamingStore.begin(blockId: blockId, canvasId: canvasId)
        startStallWatchdogIfNeeded()
        Task { await runBlock(canvasId: canvasId, blockId: blockId, focusedBlockIds: focusedBlockIds, overrideACPPrompt: overrideACPPrompt) }
        return blockId
    }

    /// Fans a single prompt concurrently into side-by-side Antigravity and Claude cards (1 undo step).
    @discardableResult
    func submitDualPrompt(_ text: String, in canvasId: UUID, parentId: UUID?, heights: [UUID: CGFloat] = [:],
                          customPosition: CanvasPoint? = nil, focusedBlockIds: Set<UUID> = []) -> (antigravity: UUID, claude: UUID)? {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, var doc = documents[canvasId] else { return nil }
        let parent = parentId.flatMap { doc.block($0) }
        if let parent, parent.status.isActive { return nil }

        recordUndo(in: canvasId, label: "Ask Both Agents")
        let (posAgy, posClaude): (CanvasPoint, CanvasPoint) = {
            if let customPosition {
                let cPos = CanvasPoint(x: customPosition.x + Double(TreeLayoutEngine.defaultCardWidth) + 40, y: customPosition.y)
                return (customPosition, cPos)
            }
            return TreeLayoutEngine.positionsForDualPair(parent: parent, in: doc.blocks, heights: heights)
        }()

        let hasGit = doc.workspacePath.map { GitCheckpointEngine.isGitRepo($0) && GitCheckpointEngine.hasHeadCommit(in: $0) } ?? false
        let variantGroup: UUID? = (preferences.isolateAskBothWorktrees && hasGit) ? UUID() : nil

        func makeCard(agent: AgentProvider, position: CanvasPoint) -> BlockNode {
            let model = defaultModel(for: agent)
            let effort = defaultEffort(for: agent)
            let catalog = agents.catalog(agent)
            var b = BlockNode(parentId: parentId, position: position, agent: agent,
                              modelId: model, modelName: catalog.modelOption?.displayName(for: model),
                              effortLevel: effort, promptText: prompt)
            b.status = .streaming
            b.variantGroupId = variantGroup
            b.focusedBlockIds = focusedBlockIds.isEmpty ? nil : Array(focusedBlockIds)
            return b
        }

        let bAgy = makeCard(agent: .antigravity, position: posAgy)
        let bClaude = makeCard(agent: .claude, position: posClaude)
        if parentId == nil, doc.blocks.isEmpty, doc.title.hasPrefix("Untitled Canvas") {
            doc.title = Self.title(from: prompt)
        }
        doc.blocks.append(contentsOf: [bAgy, bClaude])
        doc.updatedAt = Date()
        documents[canvasId] = doc
        saveNow(canvasId)

        streamingStore.begin(blockId: bAgy.id, canvasId: canvasId)
        streamingStore.begin(blockId: bClaude.id, canvasId: canvasId)
        startStallWatchdogIfNeeded()

        Task { await runBlock(canvasId: canvasId, blockId: bAgy.id, focusedBlockIds: focusedBlockIds) }
        Task { await runBlock(canvasId: canvasId, blockId: bClaude.id, focusedBlockIds: focusedBlockIds) }
        return (bAgy.id, bClaude.id)
    }

    /// Bounded `<merge_sources>` prompt builder so merging large cards cannot overflow context limits.
    nonisolated static func buildMergePrompt(sources: [BlockNode], instruction: String,
                                             budget: Int = CanvasContextBuilder.maxTotalContextChars) -> String {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveInstruction = trimmed.isEmpty
            ? "Synthesize these cards clearly, resolving overlaps and keeping all essential details and equations."
            : String(trimmed.prefix(max(200, min(4_000, budget / 6))))
        let wrapperOverhead = 140 + effectiveInstruction.count
        let sourcesBudget = max(400, budget - wrapperOverhead)
        let perSourceBudget = max(200, sourcesBudget / max(1, sources.count))

        var mergeXML = "<merge_sources count=\"\(sources.count)\">\n"
        var remaining = sourcesBudget
        for (idx, s) in sources.enumerated() {
            let tagHeader = "<source index=\"\(idx + 1)\" agent=\"\(s.agent.displayName)\">\n"
            let tagFooter = "\n</source>\n"
            let fixed = tagHeader.count + tagFooter.count + 48
            let share = min(perSourceBudget, max(0, remaining))
            let contentBudget = max(80, share - fixed)
            let promptCap = max(60, min(2_000, contentBudget / 4))
            let promptPart = BranchContextBuilder.condense(s.promptText, to: promptCap)
            let respCap = max(40, contentBudget - promptPart.count)
            let rawResp = s.responseMarkdown.isEmpty ? "(no response text)" : s.responseMarkdown
            let respPart = BranchContextBuilder.condense(rawResp, to: respCap)
            let entry = tagHeader + "<prompt>\(promptPart)</prompt>\n<response>\(respPart)</response>" + tagFooter
            mergeXML += entry
            remaining = max(0, remaining - entry.count)
        }
        mergeXML += "</merge_sources>\n\n"
        return mergeXML + "<merge_instruction>\n\(effectiveInstruction)\n</merge_instruction>"
    }

    /// Combines multiple selected cards into one new AI-synthesized card (with 1 undo step).
    @discardableResult
    func mergeBlocks(in canvasId: UUID, blockIds: Set<UUID>, instruction: String, keepOriginals: Bool,
                     agent: AgentProvider, model: String?, effort: String?, heights: [UUID: CGFloat]) -> UUID? {
        guard let doc = documents[canvasId] else { return nil }
        let sources = doc.blocks.filter { blockIds.contains($0.id) }.sorted {
            ($0.position.x, $0.position.y, $0.createdAt) < ($1.position.x, $1.position.y, $1.createdAt)
        }
        guard sources.count >= 2 else { return nil }
        recordUndo(in: canvasId, label: "Merge \(sources.count) Cards")

        let bounds = TreeLayoutEngine.boundingRect(sources, heights: heights) ?? CGRect(x: 0, y: 0, width: 360, height: 180)
        let pos = CanvasPoint(x: Double(bounds.maxX) + 80, y: Double(bounds.minY))
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayPrompt = trimmed.isEmpty ? "Merge & synthesize \(sources.count) selected cards" : trimmed
        let acpPrompt = Self.buildMergePrompt(sources: sources, instruction: trimmed)
        let sourceIds = sources.map(\.id)

        if !keepOriginals {
            // Remove originals without recording a second undo snapshot so Undo restores originals + drops merged card in 1 step.
            removeBlocksInternal(blockIds, canvasId: canvasId, includeDescendants: false)
        }

        return submitPrompt(displayPrompt, in: canvasId, parentId: nil, agent: agent, model: model, effort: effort,
                            heights: heights, customPosition: pos, overrideACPPrompt: acpPrompt,
                            mergeSourceIds: sourceIds, recordUndoStep: false)
    }

    /// Instant zero-AI concatenation of selected cards into a single structured Markdown card (1 undo step).
    @discardableResult
    func quickCombineBlocks(in canvasId: UUID, blockIds: Set<UUID>, keepOriginals: Bool, heights: [UUID: CGFloat]) -> UUID? {
        guard let doc = documents[canvasId] else { return nil }
        let sources = doc.blocks.filter { blockIds.contains($0.id) }.sorted {
            ($0.position.x, $0.position.y, $0.createdAt) < ($1.position.x, $1.position.y, $1.createdAt)
        }
        guard sources.count >= 2 else { return nil }
        recordUndo(in: canvasId, label: "Combine \(sources.count) Cards")

        let bounds = TreeLayoutEngine.boundingRect(sources, heights: heights) ?? CGRect(x: 0, y: 0, width: 360, height: 180)
        let pos = CanvasPoint(x: Double(bounds.maxX) + 80, y: Double(bounds.minY))
        let title = "Combined Notes (\(sources.count) cards)"
        let combinedBody = sources.enumerated().map { idx, b in
            let heading = "## \(idx + 1). \(WorkspaceController.title(from: b.promptText))"
            let body = b.responseMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
            return body.isEmpty ? heading : "\(heading)\n\n\(body)"
        }.joined(separator: "\n\n---\n\n")

        if !keepOriginals {
            removeBlocksInternal(blockIds, canvasId: canvasId, includeDescendants: false)
        }

        var merged = BlockNode(position: pos, agent: sources.first?.agent ?? .antigravity, promptText: title)
        merged.isManuallyPositioned = true
        merged.status = .completed
        merged.responseMarkdown = combinedBody
        merged.customWidth = 480
        mutateCanvas(canvasId) { $0.blocks.append(merged) }
        saveNow(canvasId)
        return merged.id
    }

    nonisolated static func title(from prompt: String) -> String {
        let line = prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? prompt
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 48 ? String(trimmed.prefix(47)) + "…" : trimmed
    }

    // MARK: Running a turn

    func runBlock(canvasId: UUID, blockId: UUID, focusedBlockIds: Set<UUID> = [], overrideACPPrompt: String? = nil) async {
        guard let doc = documents[canvasId], let initialBlock = doc.block(blockId) else { return }
        let runToken = UUID()
        activeRunTokens[blockId] = runToken
        updateAttentionTracking()

        // Create an isolated worktree when running an "Ask Both" variant on a git repo.
        var block = initialBlock
        if let variantGroupId = block.variantGroupId,
           block.worktreePath == nil,
           preferences.isolateAskBothWorktrees,
           let ws = doc.workspacePath {
            let provider = block.agent
            let handle = await Task.detached(priority: .userInitiated) {
                GitWorktreeEngine.createVariantWorktree(baseRepoPath: ws, provider: provider, variantGroupId: variantGroupId)
            }.value
            guard documents[canvasId]?.block(blockId) != nil, activeRunTokens[blockId] == runToken else { return }
            if let handle {
                mutateBlock(canvasId, blockId, touch: false) {
                    $0.worktreePath = handle.path
                    $0.worktreeBranch = handle.branch
                    if $0.checkpointBeforeRef == nil {
                        $0.checkpointBeforeRef = handle.baseCommit
                    }
                }
                if let refreshed = documents[canvasId]?.block(blockId) { block = refreshed }
            }
        }

        let cwd = block.worktreePath ?? workingDirectory(for: doc)

        // Capture a hidden pre-turn Git checkpoint (`refs/auth/checkpoints/...`) without blocking MainActor.
        if block.checkpointBeforeRef == nil && doc.workspacePath != nil {
            let beforeRef = "refs/auth/checkpoints/\(blockId.uuidString.prefix(8).lowercased())-before"
            let title = Self.title(from: block.promptText)
            let captured = await Task.detached(priority: .userInitiated) {
                guard GitCheckpointEngine.isGitRepo(cwd) else { return nil as String? }
                return GitCheckpointEngine.captureCheckpoint(in: cwd, refName: beforeRef, message: "Auth pre-turn: \(title)")
            }.value
            if let captured, activeRunTokens[blockId] == runToken {
                mutateBlock(canvasId, blockId, touch: false) { $0.checkpointBeforeRef = captured }
                if let refreshed = documents[canvasId]?.block(blockId) { block = refreshed }
            }
        }

        let latestDoc = documents[canvasId] ?? doc
        let parent = latestDoc.block(block.parentId)
        let otherChildren = parent.map { p in latestDoc.children(of: p.id).filter { $0.id != blockId }.count } ?? 0
        var route = SessionRouter.route(child: block, parent: parent, parentOtherChildren: otherChildren, cwd: cwd)
        var sessionId: String?
        // Hard isolation: a session that was told about another canvas is never reused here.
        if case .reuseParent(let sid) = route, let known = sessionKnownState[sid], known.canvasId != canvasId {
            route = .branchWithContext
        }

        do {
            if case .reuseParent(let sid) = route {
                if sessionOwners[sid] != nil {
                    route = .branchWithContext // parent's turn is still winding down
                } else if await agents.ensureSession(block.agent, sessionId: sid, cwd: cwd) {
                    sessionId = sid
                    if let p = parent { mutateBlock(canvasId, p.id, touch: false) { $0.ownsSessionTip = false } }
                } else {
                    route = .branchWithContext // cold resume failed
                }
            }
            if sessionId == nil {
                let info = try await agents.newSession(block.agent, cwd: cwd)
                sessionId = info.sessionId
            }
            guard let sid = sessionId else { throw ACPError.invalidResponse("no session") }

            guard documents[canvasId]?.block(blockId) != nil, activeRunTokens[blockId] == runToken else { return }
            mutateBlock(canvasId, blockId) {
                $0.acpSessionId = sid
                $0.ownsSessionTip = true
                $0.sessionCwd = cwd
            }
            sessionOwners[sid] = (canvasId, blockId)
            defer {
                if sessionOwners[sid]?.block == blockId { sessionOwners[sid] = nil }
            }

            let policy = documents[canvasId]?.permissionPolicy ?? .ask
            await agents.configure(block.agent, sessionId: sid, model: block.modelId, effort: block.effortLevel, policy: policy)
            recordEffectiveConfig(canvasId: canvasId, blockId: blockId, sessionId: sid)

            if cancelRequested.remove(blockId) != nil {
                guard activeRunTokens[blockId] == runToken else { return }
                finish(canvasId, blockId, status: .cancelled, note: nil)
                return
            }

            let effectiveFocusedIds = focusedBlockIds.isEmpty ? Set(block.focusedBlockIds ?? []) : focusedBlockIds
            let effectiveOverridePrompt: String? = {
                if let overrideACPPrompt { return overrideACPPrompt }
                if let sourceIds = block.mergeSourceIds, !sourceIds.isEmpty, let latest = documents[canvasId] {
                    let surviving = sourceIds.compactMap { latest.block($0) }
                    if surviving.count >= 2 {
                        return Self.buildMergePrompt(sources: surviving, instruction: block.promptText)
                    }
                }
                return block.mergeACPPrompt
            }()

            var promptText = effectiveOverridePrompt ?? block.promptText
            if let latest = documents[canvasId] {
                if effectiveOverridePrompt == nil {
                    var known: SessionContextSnapshot?
                    if case .reuseParent = route {
                        // The warm session natively holds its own lineage; anything else may be new to it.
                        let lineage = BranchContextBuilder.ancestorChain(parentId: block.parentId, in: latest.blocks)
                        let existing = sessionKnownState[sid] ?? latest.sessionSnapshots?[sid]
                        known = existing ?? SessionContextSnapshot(
                            canvasId: canvasId,
                            seenBlockFingerprints: Dictionary(uniqueKeysWithValues: lineage.map { ($0.id, CanvasContextBuilder.blockFingerprint($0)) }),
                            dataSignature: ""
                        )
                    }
                    let enabledIds = Set(latest.enabledKnowledgeIds)
                    let activeKnowledge: [ProjectKnowledgeItem]
                    if enabledIds.isEmpty {
                        activeKnowledge = []
                    } else {
                        let ws = latest.workspacePath
                        let blocksSnap = latest.blocks
                        let discovered = await Task.detached(priority: .userInitiated) {
                            ProjectKnowledgeEngine.allAvailable(workspacePath: ws, blocks: blocksSnap)
                        }.value
                        activeKnowledge = discovered.filter { enabledIds.contains($0.id) }
                    }
                    let built = CanvasContextBuilder.buildPrompt(doc: latest, blockId: blockId, reusingSession: known,
                                                                 focusedBlockIds: effectiveFocusedIds,
                                                                 knowledgeItems: activeKnowledge)
                    promptText = built.text
                    var snap = built.snapshot
                    snap.seenBlockFingerprints[blockId] = CanvasContextBuilder.blockFingerprint(block)
                    persistSessionSnapshot(snap, sessionId: sid, in: canvasId)
                } else {
                    let snap = SessionContextSnapshot(
                        canvasId: canvasId,
                        seenBlockFingerprints: [blockId: CanvasContextBuilder.blockFingerprint(block)],
                        dataSignature: CanvasContextBuilder.dataSignature(latest)
                    )
                    persistSessionSnapshot(snap, sessionId: sid, in: canvasId)
                }
            }

            let stopReason = try await agents.prompt(block.agent, sessionId: sid, text: promptText)
            guard activeRunTokens[blockId] == runToken else { return }
            activeRunTokens[blockId] = nil
            switch stopReason {
            case "cancelled": finish(canvasId, blockId, status: .cancelled, note: nil, error: nil)
            case "max_tokens": finish(canvasId, blockId, status: .completed, note: "Stopped: the response hit the token limit.", error: nil)
            case "max_turn_requests": finish(canvasId, blockId, status: .completed, note: "Stopped: the agent hit its turn-request limit.", error: nil)
            case "refusal": finish(canvasId, blockId, status: .error, note: "The agent declined to continue this request.", error: nil)
            default: finish(canvasId, blockId, status: .completed, note: nil, error: nil)
            }
        } catch {
            guard activeRunTokens[blockId] == runToken else { return }
            activeRunTokens[blockId] = nil
            cancelRequested.remove(blockId)
            let acpError = error as? ACPError
            if acpError?.isAuthError == true {
                signInProvider = block.agent
            }
            let wasCancelled = documents[canvasId]?.block(blockId)?.status == .cancelled
            finish(canvasId, blockId, status: wasCancelled ? .cancelled : .error,
                   note: wasCancelled ? nil : (acpError?.errorDescription ?? error.localizedDescription),
                   error: wasCancelled ? nil : error)
        }
        cancelPermissions { $0.blockId == blockId }
    }

    private func recordEffectiveConfig(canvasId: UUID, blockId: UUID, sessionId: String) {
        guard let cat = agents.sessionCatalog(sessionId) else { return }
        mutateBlock(canvasId, blockId, touch: false) { b in
            if let m = cat.modelOption, let v = m.currentValue {
                b.modelId = v
                b.modelName = m.displayName(for: v)
            }
            if let e = cat.effortOption, let v = e.currentValue { b.effortLevel = v }
        }
    }

    private func finish(_ canvasId: UUID, _ blockId: UUID, status: BlockStatus, note: String?, error: Error? = nil) {
        commitStreamBuffer(blockId, canvasId: canvasId, remove: true)
        stopStallWatchdogIfIdle()
        let classified = (status == .error) ? FailureClassifier.classify(error: error, message: note) : nil
        mutateBlock(canvasId, blockId) {
            $0.status = status
            if let note { $0.errorMessage = note }
            if let classified {
                $0.failureKind = classified.kind
                $0.failureResetAt = classified.resetAt
            } else if status == .completed {
                $0.failureKind = nil
                $0.failureResetAt = nil
            }
            for i in $0.toolCalls.indices where $0.toolCalls[i].status == "pending" || $0.toolCalls[i].status == "in_progress" {
                if status != .completed { $0.toolCalls[i].status = status == .cancelled ? "cancelled" : "failed" }
            }
            if $0.revisions != nil {
                var revs = $0.revisions ?? []
                let idx = $0.currentRevisionIndex
                if revs.indices.contains(idx) {
                    revs[idx] = $0.makeRevisionSnapshot()
                    $0.revisions = revs
                }
            }
        }
        if let updatedBlock = documents[canvasId]?.block(blockId) {
            usageTracker.recordOrUpdateTurn(
                provider: updatedBlock.agent,
                modelId: updatedBlock.modelId,
                modelName: updatedBlock.modelName,
                canvasId: canvasId,
                blockId: blockId,
                reportedTokens: updatedBlock.tokenUsed,
                tokenLimit: updatedBlock.tokenLimit,
                promptChars: updatedBlock.promptText.count,
                responseChars: updatedBlock.responseMarkdown.count,
                thinkingChars: updatedBlock.thinkingText.count,
                toolCallCount: updatedBlock.toolCalls.count
            )
            if let sid = updatedBlock.acpSessionId,
               var snap = sessionKnownState[sid], snap.canvasId == canvasId {
                snap.seenBlockFingerprints[blockId] = CanvasContextBuilder.blockFingerprint(updatedBlock)
                persistSessionSnapshot(snap, sessionId: sid, in: canvasId)
            }
            if updatedBlock.checkpointBeforeRef != nil,
               let doc = documents[canvasId] {
                let targetCwd = updatedBlock.worktreePath ?? workingDirectory(for: doc)
                let afterRef = "refs/auth/checkpoints/\(blockId.uuidString.prefix(8).lowercased())-after"
                let title = Self.title(from: updatedBlock.promptText)
                Task { [weak self] in
                    let captured = await Task.detached(priority: .utility) {
                        GitCheckpointEngine.captureCheckpoint(in: targetCwd, refName: afterRef, message: "Auth post-turn: \(title)")
                    }.value
                    if let captured {
                        self?.mutateBlock(canvasId, blockId, touch: false) { $0.checkpointAfterRef = captured }
                    }
                }
            }
        }
        attentionManager.notifyBlockFinished(
            canvasId: canvasId,
            blockId: blockId,
            status: status,
            currentlyViewingCanvasId: focusedSession?.activeCanvasId,
            notificationsEnabled: preferences.notificationsEnabled,
            soundEnabled: preferences.notificationSoundEnabled
        )
        updateAttentionTracking()
        saveNow(canvasId)

        if status == .completed,
           var queue = queuedPrompts[canvasId],
           !queue.isEmpty {
            let next = queue.removeFirst()
            queuedPrompts[canvasId] = queue.isEmpty ? nil : queue
            _ = submitPrompt(
                next.text,
                in: canvasId,
                parentId: next.parentBlockId ?? blockId,
                agent: next.agent,
                model: next.model,
                effort: next.effort
            )
        }
    }

    // MARK: Stop / retry / delete / revisions

    func stopBlock(_ blockId: UUID, canvasId cid: UUID) {
        guard let block = documents[cid]?.block(blockId), block.status.isActive else { return }
        commitStreamBuffer(blockId, canvasId: cid, remove: true)
        activeRunTokens[blockId] = nil
        stopStallWatchdogIfIdle()
        updateAttentionTracking()
        if let sid = block.acpSessionId, sessionOwners[sid]?.block == blockId {
            agents.cancel(block.agent, sessionId: sid)
            cancelPermissions { $0.sessionId == sid }
        } else {
            cancelRequested.insert(blockId)
        }
        mutateBlock(cid, blockId) {
            $0.status = .cancelled
            if $0.revisions != nil {
                var revs = $0.revisions ?? []
                let idx = $0.currentRevisionIndex
                if revs.indices.contains(idx) {
                    revs[idx] = $0.makeRevisionSnapshot()
                    $0.revisions = revs
                }
            }
        }
    }

    /// Aborts a stalled worker and restarts the turn cleanly without discarding prior card context.
    func restartAndRetryBlock(_ blockId: UUID, canvasId cid: UUID) {
        guard let block = documents[cid]?.block(blockId) else { return }
        if block.status.isActive {
            stopBlock(blockId, canvasId: cid)
        }
        agents.terminate(block.agent, wait: false)
        retryBlock(blockId, canvasId: cid)
    }

    func retryBlock(_ blockId: UUID, canvasId cid: UUID) {
        guard let block = documents[cid]?.block(blockId), !block.status.isActive else { return }
        recordUndo(in: cid, label: "Retry Card")
        invalidateSessionFingerprints(in: cid, blockIds: [blockId])
        if case .authNeeded = agents.state(block.agent) { agents.terminate(block.agent) }
        mutateBlock(cid, blockId) {
            let hasContent = !$0.responseMarkdown.isEmpty || !$0.thinkingText.isEmpty || !$0.toolCalls.isEmpty
            if hasContent || ($0.revisions?.isEmpty == false) {
                var revList = $0.revisions ?? [$0.makeRevisionSnapshot()]
                if $0.revisions != nil, !revList.isEmpty {
                    let curIdx = $0.currentRevisionIndex
                    revList[curIdx] = $0.makeRevisionSnapshot()
                }
                revList.append(BlockRevision(agent: $0.agent, modelId: $0.modelId, modelName: $0.modelName,
                                             effortLevel: $0.effortLevel, status: .streaming))
                $0.revisions = revList
                $0.activeRevisionIndex = revList.count - 1
            }
            $0.responseMarkdown = ""
            $0.thinkingText = ""
            $0.toolCalls = []
            $0.errorMessage = nil
            $0.failureKind = nil
            $0.failureResetAt = nil
            $0.status = .streaming
            $0.tokenUsed = nil
            if $0.ownsSessionTip == false { $0.acpSessionId = nil }
        }
        streamingStore.begin(blockId: blockId, canvasId: cid)
        startStallWatchdogIfNeeded()
        updateAttentionTracking()
        Task { await runBlock(canvasId: cid, blockId: blockId) }
    }

    /// Switches which archived `BlockRevision` is displayed as the active card body (non-destructive).
    func selectBlockRevision(in canvasId: UUID, blockId: UUID, index: Int) {
        guard let block = documents[canvasId]?.block(blockId),
              !block.status.isActive,
              var revs = block.revisions,
              revs.indices.contains(index) else { return }
        let currentIdx = block.currentRevisionIndex
        guard index != currentIdx else { return }
        revs[currentIdx] = block.makeRevisionSnapshot()
        let chosen = revs[index]
        invalidateSessionFingerprints(in: canvasId, blockIds: [blockId])
        mutateBlock(canvasId, blockId) {
            $0.revisions = revs
            $0.activeRevisionIndex = index
            $0.agent = chosen.agent
            $0.modelId = chosen.modelId
            $0.modelName = chosen.modelName
            $0.effortLevel = chosen.effortLevel
            $0.thinkingText = chosen.thinkingText
            $0.responseMarkdown = chosen.responseMarkdown
            $0.toolCalls = chosen.toolCalls
            $0.status = chosen.status
            $0.errorMessage = chosen.errorMessage
            $0.tokenUsed = chosen.tokenUsed
            $0.tokenLimit = chosen.tokenLimit
        }
        scheduleSave(canvasId)
    }

    func deleteBlock(_ blockId: UUID, canvasId cid: UUID) {
        deleteBlocks([blockId], canvasId: cid, includeDescendants: true)
    }

    /// Deletes `targetIds` from `cid`.
    /// - When `includeDescendants == false` (keyboard `Delete`), only `targetIds` are deleted and any
    ///   surviving direct children re-parent up to the nearest surviving ancestor so branches aren't
    ///   accidentally nuked.
    /// - When `includeDescendants == true` (right-click "Delete Block & Descendants"), full subtrees
    ///   are removed. Always records an undo step and cleans up any connectors touching removed cards.
    @discardableResult
    func deleteBlocks(_ targetIds: Set<UUID>, canvasId cid: UUID, includeDescendants: Bool = false) -> Set<UUID> {
        guard let doc = documents[cid], !targetIds.isEmpty else { return [] }
        let count = includeDescendants ? targetIds.reduce(into: Set<UUID>()) { $0.formUnion(doc.subtreeIds(of: $1)) }.count : targetIds.count
        let noun = count == 1 ? "Card" : "\(count) Cards"
        recordUndo(in: cid, label: "Delete \(noun)")
        return removeBlocksInternal(targetIds, canvasId: cid, includeDescendants: includeDescendants)
    }

    @discardableResult
    func removeBlocksInternal(_ targetIds: Set<UUID>, canvasId cid: UUID, includeDescendants: Bool) -> Set<UUID> {
        guard let doc = documents[cid], !targetIds.isEmpty else { return [] }
        var ids = Set<UUID>()
        for tid in targetIds where doc.block(tid) != nil {
            if includeDescendants {
                ids.formUnion(doc.subtreeIds(of: tid))
            } else {
                ids.insert(tid)
            }
        }
        guard !ids.isEmpty else { return [] }

        // Compute nearest surviving parent for any orphaned children when deleting non-recursively.
        var reparentMap: [UUID: UUID?] = [:]
        if !includeDescendants {
            for b in doc.blocks where !ids.contains(b.id) {
                if let p = b.parentId, ids.contains(p) {
                    var cursor: UUID? = p
                    var guardSet = Set<UUID>()
                    while let c = cursor, ids.contains(c), guardSet.insert(c).inserted {
                        cursor = doc.block(c)?.parentId
                    }
                    reparentMap[b.id] = cursor
                }
            }
        }

        for id in ids { stopBlock(id, canvasId: cid) }
        // Clean up any isolated worktrees owned by removed variant blocks.
        if let ws = doc.workspacePath {
            for b in doc.blocks where ids.contains(b.id) {
                if let wt = b.worktreePath {
                    let branch = b.worktreeBranch
                    Task.detached(priority: .utility) {
                        GitWorktreeEngine.removeWorktree(path: wt, branch: branch, baseRepoPath: ws)
                    }
                }
            }
        }
        cancelPermissions { $0.blockId.map(ids.contains) ?? false }
        for id in ids {
            streamingStore.drop(blockId: id)
            activeRunTokens[id] = nil
        }
        stopStallWatchdogIfIdle()
        let fallback = targetIds.count == 1 ? targetIds.first.flatMap { doc.block($0)?.parentId } : nil
        let survivingFallback = fallback.flatMap { ids.contains($0) ? nil : $0 }
        for s in sessions { s.blocksRemoved(ids, canvasId: cid, fallbackSelection: survivingFallback) }
        mutateCanvas(cid) { d in
            d.blocks.removeAll { ids.contains($0.id) }
            if !reparentMap.isEmpty {
                for i in d.blocks.indices {
                    if let newParent = reparentMap[d.blocks[i].id] {
                        d.blocks[i].parentId = newParent
                    }
                }
            }
            d.connectors.removeAll { ids.contains($0.fromBlockId) || ids.contains($0.toBlockId) }
        }
        saveNow(cid)
        return ids
    }

    // MARK: Session updates

    func handleSessionUpdate(_ provider: AgentProvider, _ sessionId: String, _ update: JSONValue) {
        guard let owner = sessionOwners[sessionId] else { return }
        let kind = update["sessionUpdate"]?.string ?? ""
        switch kind {
        case "agent_message_chunk":
            if let t = update["content"].flatMap(ACPParsing.text(fromContentBlock:)) {
                streamingStore.append(blockId: owner.block, canvasId: owner.canvas, response: t)
            }
        case "agent_thought_chunk":
            if let t = update["content"].flatMap(ACPParsing.text(fromContentBlock:)) {
                streamingStore.append(blockId: owner.block, canvasId: owner.canvas, thinking: t)
            }
        case "tool_call", "tool_call_update":
            streamingStore.touchActivity(for: owner.block)
            commitStreamBuffer(owner.block, canvasId: owner.canvas, remove: false)
            applyToolCall(owner, update, isNew: kind == "tool_call")
        case "usage_update":
            streamingStore.touchActivity(for: owner.block)
            mutateBlock(owner.canvas, owner.block, touch: false) {
                if let used = update["used"]?.int { $0.tokenUsed = used }
                if let size = update["size"]?.int { $0.tokenLimit = size }
            }
            if let block = documents[owner.canvas]?.block(owner.block) {
                usageTracker.recordOrUpdateTurn(
                    provider: provider,
                    modelId: block.modelId,
                    modelName: block.modelName,
                    canvasId: owner.canvas,
                    blockId: owner.block,
                    reportedTokens: block.tokenUsed,
                    tokenLimit: block.tokenLimit,
                    promptChars: block.promptText.count,
                    responseChars: block.responseMarkdown.count,
                    thinkingChars: block.thinkingText.count,
                    toolCallCount: block.toolCalls.count
                )
            }
        default:
            break // plan, notices, mode/config updates (handled by AgentManager), etc.
        }
    }

    func handlePromptUsage(_ provider: AgentProvider, _ sessionId: String, _ result: JSONValue) {
        guard let owner = sessionOwners[sessionId],
              let block = documents[owner.canvas]?.block(owner.block) else { return }
        let usage = result["usage"]
        let inp = usage?["inputTokens"]?.int ?? usage?["input_tokens"]?.int
        let out = usage?["outputTokens"]?.int ?? usage?["output_tokens"]?.int
        let tot = usage?["totalTokens"]?.int ?? usage?["total_tokens"]?.int
        if let tot, tot > 0 {
            mutateBlock(owner.canvas, owner.block, touch: false) { $0.tokenUsed = tot }
        } else if let inp, let out, inp + out > 0 {
            mutateBlock(owner.canvas, owner.block, touch: false) { $0.tokenUsed = inp + out }
        }
        if let served = result["model"]?.string ?? usage?["model"]?.string, !served.isEmpty {
            mutateBlock(owner.canvas, owner.block, touch: false) { $0.servedModelId = served }
        }
        usageTracker.recordOrUpdateTurn(
            provider: provider,
            modelId: block.modelId,
            modelName: block.modelName,
            canvasId: owner.canvas,
            blockId: owner.block,
            reportedTokens: tot ?? documents[owner.canvas]?.block(owner.block)?.tokenUsed,
            tokenLimit: block.tokenLimit,
            inputTokens: inp,
            outputTokens: out,
            promptChars: block.promptText.count,
            responseChars: block.responseMarkdown.count,
            thinkingChars: block.thinkingText.count,
            toolCallCount: block.toolCalls.count
        )
    }

    func commitStreamCheckpoint(canvasId: UUID, blockId: UUID, response: String, thinking: String) {
        mutateBlock(canvasId, blockId) {
            if !$0.responseMarkdown.isEmpty || !response.isEmpty { $0.responseMarkdown = response }
            if !$0.thinkingText.isEmpty || !thinking.isEmpty { $0.thinkingText = thinking }
        }
    }

    func commitStreamBuffer(_ blockId: UUID, canvasId: UUID, remove: Bool) {
        let snap = remove ? streamingStore.finishAndRemove(for: blockId) : streamingStore.snapshot(for: blockId)
        guard let snap else { return }
        mutateBlock(canvasId, blockId) {
            if !snap.response.isEmpty { $0.responseMarkdown = snap.response }
            if !snap.thinking.isEmpty { $0.thinkingText = snap.thinking }
        }
    }

    /// Commits all active stream buffers back into `documents` (used before synchronous flush/quit).
    func flushTextBuffers() {
        for id in streamingStore.activeBlockIds {
            if let snap = streamingStore.snapshot(for: id) {
                commitStreamCheckpoint(canvasId: snap.canvasId, blockId: id, response: snap.response, thinking: snap.thinking)
            }
        }
    }

    private func applyToolCall(_ owner: (canvas: UUID, block: UUID), _ u: JSONValue, isNew: Bool) {
        guard let toolId = u["toolCallId"]?.string else { return }
        mutateBlock(owner.canvas, owner.block) { block in
            var record: ToolCallRecord
            let idx = block.toolCalls.firstIndex { $0.id == toolId }
            if let idx { record = block.toolCalls[idx] } else {
                record = ToolCallRecord(id: toolId, title: u["title"]?.string ?? "Tool", kind: u["kind"]?.string,
                                        status: u["status"]?.string ?? "pending")
            }
            Self.merge(into: &record, from: u)
            if let idx { block.toolCalls[idx] = record } else { block.toolCalls.append(record) }
        }
    }

    nonisolated static let maxToolOutputChars = 16_384

    /// Merges non-nil ACP tool-call fields; `content` replaces the collection per the ACP spec.
    nonisolated static func merge(into r: inout ToolCallRecord, from u: JSONValue) {
        if let t = u["title"]?.string, !t.isEmpty { r.title = t }
        if let k = u["kind"]?.string { r.kind = k }
        if let s = u["status"]?.string { r.status = s }
        let locs = ACPParsing.locations(from: u)
        if !locs.isEmpty { r.locations = locs }
        if let content = u["content"]?.array {
            var texts: [String] = []
            var diffs: [FileDiffRecord] = []
            for item in content {
                switch item["type"]?.string {
                case "diff":
                    guard let path = item["path"]?.string else { continue }
                    let existing = r.diffs.first { $0.path == path }
                    diffs.removeAll { $0.path == path }
                    diffs.append(FileDiffRecord(id: existing?.id ?? UUID(), path: path,
                                                oldText: item["oldText"]?.string, newText: item["newText"]?.string ?? ""))
                case "content":
                    if let t = item["content"].flatMap(ACPParsing.text(fromContentBlock:)) { texts.append(t) }
                default:
                    if let t = ACPParsing.text(fromContentBlock: item) { texts.append(t) }
                }
            }
            if !texts.isEmpty || content.isEmpty { r.outputText = texts.joined(separator: "\n") }
            if !diffs.isEmpty { r.diffs = diffs }
        }
        if r.outputText.isEmpty, let raw = u["rawOutput"] {
            if let s = raw.string { r.outputText = s } else {
                for key in ["output", "stdout", "result", "stderr", "error"] {
                    if let s = raw[key]?.string, !s.isEmpty { r.outputText = s; break }
                }
            }
        }
        if r.outputText.count > maxToolOutputChars {
            r.outputText = String(r.outputText.prefix(maxToolOutputChars)) + "\n… [truncated]"
        }
    }

    // MARK: - Wave 2: Checkpoints, Variants & Plan Execution

    func restoreBlockCheckpoint(canvasId: UUID, blockId: UUID, useAfter: Bool = false) {
        guard let doc = documents[canvasId], let block = doc.block(blockId) else { return }
        guard let ref = useAfter ? (block.checkpointAfterRef ?? block.checkpointBeforeRef) : block.checkpointBeforeRef else {
            showToast("No snapshot saved for this block", icon: "clock.arrow.circlepath", isError: true)
            return
        }
        let targetPath = block.worktreePath ?? doc.workspacePath
        guard let targetPath else { return }
        Task {
            let ok = await Task.detached(priority: .userInitiated) {
                GitCheckpointEngine.restoreCheckpoint(in: targetPath, ref: ref)
            }.value
            if ok {
                showToast("Restored checkpoint (pre-restore backup saved)", icon: "clock.arrow.circlepath")
            } else {
                showToast("Could not restore checkpoint", icon: "exclamationmark.triangle.fill", isError: true)
            }
        }
    }

    func applyWinningVariant(canvasId: UUID, winnerBlockId: UUID) {
        guard let doc = documents[canvasId],
              let winner = doc.block(winnerBlockId),
              let ws = doc.workspacePath,
              let wtPath = winner.worktreePath else {
            showToast("Winner has no isolated worktree", icon: "exclamationmark.triangle", isError: true)
            return
        }
        let groupId = winner.variantGroupId
        let peers = groupId.map { gid in doc.blocks.filter { $0.variantGroupId == gid } } ?? [winner]
        let baseCommit = winner.checkpointBeforeRef ?? "HEAD"
        let wtToCleanup = peers.compactMap { b -> (path: String, branch: String?)? in
            guard let p = b.worktreePath else { return nil }
            return (p, b.worktreeBranch)
        }
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                let res = GitWorktreeEngine.applyVariantToMainRepo(
                    worktreePath: wtPath,
                    baseRepoPath: ws,
                    baseCommit: baseCommit
                )
                if case .success = res {
                    for item in wtToCleanup {
                        GitWorktreeEngine.removeWorktree(path: item.path, branch: item.branch, baseRepoPath: ws)
                    }
                }
                return res
            }.value
            switch result {
            case .success(let msg):
                for peer in peers {
                    mutateBlock(canvasId, peer.id, touch: false) {
                        $0.worktreePath = nil
                        $0.worktreeBranch = nil
                    }
                }
                for s in sessions where s.compareVariantGroupId == groupId {
                    s.compareVariantGroupId = nil
                }
                showToast(msg, icon: "checkmark.circle.fill")
            case .failure(let err):
                showToast(err.localizedDescription, icon: "exclamationmark.triangle.fill", isError: true, duration: 5.0)
            }
        }
    }

    func discardVariantGroup(canvasId: UUID, groupId: UUID) {
        guard let doc = documents[canvasId], let ws = doc.workspacePath else { return }
        let peers = doc.blocks.filter { $0.variantGroupId == groupId }
        let toCleanup = peers.compactMap { b -> (path: String, branch: String?)? in
            guard let p = b.worktreePath else { return nil }
            return (p, b.worktreeBranch)
        }
        for peer in peers {
            mutateBlock(canvasId, peer.id, touch: false) {
                $0.worktreePath = nil
                $0.worktreeBranch = nil
            }
        }
        for s in sessions where s.compareVariantGroupId == groupId {
            s.compareVariantGroupId = nil
        }
        Task.detached(priority: .utility) {
            for item in toCleanup {
                GitWorktreeEngine.removeWorktree(path: item.path, branch: item.branch, baseRepoPath: ws)
            }
        }
        showToast("Cleaned up variant worktrees", icon: "trash")
    }

    func executePlanSteps(
        in canvasId: UUID,
        from sourceBlockId: UUID,
        steps: [PlanStep],
        mode: PlanExecutionMode,
        assignment: PlanAgentAssignment,
        heights: [UUID: CGFloat] = [:]
    ) {
        let selected = steps.filter { !$0.isCompleted }
        let list = selected.isEmpty ? steps : selected
        guard !list.isEmpty, let doc = documents[canvasId], let source = doc.block(sourceBlockId) else { return }

        if mode == .sequentialQueue {
            guard let first = list.first else { return }
            let firstAgent = assignment.agent(forStepIndex: 0, defaultAgent: source.agent)
            let prompt0 = "Step 1 of plan: \(first.body)"
            let firstId = submitPrompt(
                prompt0,
                in: canvasId,
                parentId: sourceBlockId,
                agent: firstAgent,
                model: defaultModel(for: firstAgent),
                effort: defaultEffort(for: firstAgent),
                heights: heights
            )
            if list.count > 1 {
                var queue = queuedPrompts[canvasId] ?? []
                for (offset, step) in list.dropFirst().enumerated() {
                    let ag = assignment.agent(forStepIndex: offset + 1, defaultAgent: source.agent)
                    queue.append(QueuedPrompt(
                        canvasId: canvasId,
                        parentBlockId: firstId ?? sourceBlockId,
                        text: "Step \(offset + 2) of plan: \(step.body)",
                        agent: ag,
                        model: defaultModel(for: ag),
                        effort: defaultEffort(for: ag)
                    ))
                }
                queuedPrompts[canvasId] = queue
            }
            showToast("Started step 1 & queued \(max(0, list.count - 1)) more", icon: "list.number")
            return
        }

        // Branch Children or Parallel Swarm: create sibling child cards outward.
        recordUndo(in: canvasId, label: "Execute Plan (\(list.count) steps)")
        let baseX = source.position.x + Double(TreeLayoutEngine.width(for: source)) + 90
        var cursorY = source.position.y
        for (idx, step) in list.enumerated() {
            let ag = assignment.agent(forStepIndex: idx, defaultAgent: source.agent)
            let pos = CanvasPoint(x: baseX, y: cursorY)
            _ = submitPrompt(
                "Step \(idx + 1): \(step.body)",
                in: canvasId,
                parentId: sourceBlockId,
                agent: ag,
                model: defaultModel(for: ag),
                effort: defaultEffort(for: ag),
                heights: heights,
                customPosition: pos,
                recordUndoStep: false
            )
            cursorY += 230
        }
        showToast("Launched \(list.count) plan steps", icon: "sparkles")
    }
}
