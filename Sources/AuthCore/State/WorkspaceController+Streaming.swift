import AppKit
import Foundation

extension WorkspaceController {
    // MARK: Creating blocks

    /// Creates a block (root when `parentId == nil`) and starts streaming its answer.
    @discardableResult
    func submitPrompt(_ text: String, parentId: UUID?, agent: AgentProvider, model: String?, effort: String?) -> UUID? {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, let canvasId = activeCanvasId, var doc = documents[canvasId] else { return nil }
        if let pid = parentId {
            guard let parent = doc.block(pid), !parent.status.isActive else { return nil }
        }
        let position: CanvasPoint
        if let pid = parentId, let parent = doc.block(pid) {
            position = TreeLayoutEngine.positionForNewChild(of: parent, in: doc.blocks, heights: camera.cardHeights)
        } else {
            position = TreeLayoutEngine.positionForNewRoot(in: doc.blocks, heights: camera.cardHeights)
        }
        let catalog = agents.catalog(agent)
        var block = BlockNode(parentId: parentId, position: position, agent: agent,
                              modelId: model, modelName: catalog.modelOption?.displayName(for: model),
                              effortLevel: effort, promptText: prompt)
        block.status = .streaming
        if parentId == nil, doc.blocks.isEmpty, doc.title.hasPrefix("Untitled Canvas") {
            doc.title = Self.title(from: prompt)
        }
        doc.blocks.append(block)
        doc.updatedAt = Date()
        documents[canvasId] = doc
        selectedBlockId = block.id
        rememberComposerChoice(agent: agent, model: model, effort: effort)
        saveNow(canvasId)

        let blockId = block.id
        Task { await runBlock(canvasId: canvasId, blockId: blockId) }
        return blockId
    }

    static func title(from prompt: String) -> String {
        let line = prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? prompt
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 48 ? String(trimmed.prefix(47)) + "…" : trimmed
    }

    // MARK: Running a turn

    func runBlock(canvasId: UUID, blockId: UUID) async {
        guard let doc = documents[canvasId], let block = doc.block(blockId) else { return }
        let cwd = workingDirectory(for: doc)
        let parent = doc.block(block.parentId)
        let otherChildren = parent.map { p in doc.children(of: p.id).filter { $0.id != blockId }.count } ?? 0
        var route = SessionRouter.route(child: block, parent: parent, parentOtherChildren: otherChildren, cwd: cwd)
        var sessionId: String?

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

            // The canvas/block may have been deleted while the session was being created.
            guard documents[canvasId]?.block(blockId) != nil else { return }
            mutateBlock(canvasId, blockId) {
                $0.acpSessionId = sid
                $0.ownsSessionTip = true
                $0.sessionCwd = cwd
            }
            sessionOwners[sid] = (canvasId, blockId)
            defer { sessionOwners[sid] = nil }

            let policy = documents[canvasId]?.permissionPolicy ?? .ask
            await agents.configure(block.agent, sessionId: sid, model: block.modelId, effort: block.effortLevel, policy: policy)
            recordEffectiveConfig(canvasId: canvasId, blockId: blockId, sessionId: sid)

            if cancelRequested.remove(blockId) != nil {
                finish(canvasId, blockId, status: .cancelled, note: nil)
                return
            }

            var promptText = block.promptText
            if route == .branchWithContext, let p = parent, let latest = documents[canvasId] {
                let chain = BranchContextBuilder.ancestorChain(parentId: p.id, in: latest.blocks)
                promptText = BranchContextBuilder.buildPrompt(chain: chain, newPrompt: block.promptText)
            }

            let stopReason = try await agents.prompt(block.agent, sessionId: sid, text: promptText)
            flushTextBuffers()
            switch stopReason {
            case "cancelled": finish(canvasId, blockId, status: .cancelled, note: nil)
            case "max_tokens": finish(canvasId, blockId, status: .completed, note: "Stopped: the response hit the token limit.")
            case "max_turn_requests": finish(canvasId, blockId, status: .completed, note: "Stopped: the agent hit its turn-request limit.")
            case "refusal": finish(canvasId, blockId, status: .completed, note: "The agent declined to continue this request.")
            default: finish(canvasId, blockId, status: .completed, note: nil)
            }
        } catch {
            flushTextBuffers()
            cancelRequested.remove(blockId)
            let acpError = error as? ACPError
            if acpError?.isAuthError == true {
                signInProvider = block.agent
            }
            let wasCancelled = documents[canvasId]?.block(blockId)?.status == .cancelled
            finish(canvasId, blockId, status: wasCancelled ? .cancelled : .error,
                   note: wasCancelled ? nil : (acpError?.errorDescription ?? error.localizedDescription))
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

    private func finish(_ canvasId: UUID, _ blockId: UUID, status: BlockStatus, note: String?) {
        mutateBlock(canvasId, blockId) {
            $0.status = status
            if let note { $0.errorMessage = note }
            for i in $0.toolCalls.indices where $0.toolCalls[i].status == "pending" || $0.toolCalls[i].status == "in_progress" {
                if status != .completed { $0.toolCalls[i].status = status == .cancelled ? "cancelled" : "failed" }
            }
        }
        saveNow(canvasId)
    }

    // MARK: Stop / retry / delete

    func stopBlock(_ blockId: UUID, canvasId: UUID? = nil) {
        guard let cid = canvasId ?? activeCanvasId, let block = documents[cid]?.block(blockId), block.status.isActive else { return }
        if let sid = block.acpSessionId, sessionOwners[sid]?.block == blockId {
            agents.cancel(block.agent, sessionId: sid)
            cancelPermissions { $0.sessionId == sid }
        } else {
            cancelRequested.insert(blockId)
        }
        mutateBlock(cid, blockId) { $0.status = .cancelled }
    }

    /// Stop whichever block is streaming in the current focus (page block, else selection).
    func stopFocusedBlock() {
        if let id = pageBlockId ?? selectedBlockId { stopBlock(id) }
    }

    func retryBlock(_ blockId: UUID) {
        guard let cid = activeCanvasId, let block = documents[cid]?.block(blockId), !block.status.isActive else { return }
        if case .authNeeded = agents.state(block.agent) { agents.terminate(block.agent) }
        mutateBlock(cid, blockId) {
            $0.responseMarkdown = ""
            $0.thinkingText = ""
            $0.toolCalls = []
            $0.errorMessage = nil
            $0.status = .streaming
            $0.tokenUsed = nil
            if $0.ownsSessionTip == false { $0.acpSessionId = nil }
        }
        Task { await runBlock(canvasId: cid, blockId: blockId) }
    }

    func deleteBlock(_ blockId: UUID) {
        guard let cid = activeCanvasId, let doc = documents[cid] else { return }
        let ids = doc.subtreeIds(of: blockId)
        for id in ids { stopBlock(id, canvasId: cid) }
        cancelPermissions { $0.blockId.map(ids.contains) ?? false }
        for id in ids { textBuffers[id] = nil }
        if let p = pageBlockId, ids.contains(p) {
            pageBlockId = nil
            zoom.morphProgress = 0
            zoom.exitCharge = 0
        }
        if let s = selectedBlockId, ids.contains(s) { selectedBlockId = doc.block(blockId)?.parentId }
        mutateCanvas(cid) { $0.blocks.removeAll { ids.contains($0.id) } }
        saveNow(cid)
    }

    // MARK: Session updates

    func handleSessionUpdate(_ provider: AgentProvider, _ sessionId: String, _ update: JSONValue) {
        guard let owner = sessionOwners[sessionId] else { return }
        let kind = update["sessionUpdate"]?.string ?? ""
        switch kind {
        case "agent_message_chunk":
            if let t = update["content"].flatMap(ACPParsing.text(fromContentBlock:)) { bufferText(owner, response: t) }
        case "agent_thought_chunk":
            if let t = update["content"].flatMap(ACPParsing.text(fromContentBlock:)) { bufferText(owner, thinking: t) }
        case "tool_call", "tool_call_update":
            flushTextBuffers()
            applyToolCall(owner, update, isNew: kind == "tool_call")
        case "usage_update":
            mutateBlock(owner.canvas, owner.block, touch: false) {
                if let used = update["used"]?.int { $0.tokenUsed = used }
                if let size = update["size"]?.int { $0.tokenLimit = size }
            }
        default:
            break // plan, notices, mode/config updates (handled by AgentManager), etc.
        }
    }

    private func bufferText(_ owner: (canvas: UUID, block: UUID), response: String = "", thinking: String = "") {
        var entry = textBuffers[owner.block] ?? (owner.canvas, "", "")
        entry.response += response
        entry.thinking += thinking
        textBuffers[owner.block] = entry
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated { self?.flushTextBuffers() }
        }
    }

    /// Applies coalesced stream text (≈20 Hz) so the UI never re-renders per token.
    func flushTextBuffers() {
        flushScheduled = false
        guard !textBuffers.isEmpty else { return }
        let buffers = textBuffers
        textBuffers.removeAll()
        for (blockId, entry) in buffers {
            mutateBlock(entry.canvas, blockId) {
                $0.responseMarkdown += entry.response
                $0.thinkingText += entry.thinking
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
    }
}
