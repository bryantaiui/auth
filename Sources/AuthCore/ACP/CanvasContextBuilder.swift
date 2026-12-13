import Foundation

/// What one ACP session has already been told about its canvas (for `<canvas_update>` deltas).
struct SessionContextSnapshot: Codable, Equatable, Sendable {
    var canvasId: UUID
    var seenBlockFingerprints: [UUID: String]
    var dataSignature: String

    /// Convenience view of seen card IDs (preserves backward compatibility for callers & tests).
    var seenBlockIds: Set<UUID> {
        get { Set(seenBlockFingerprints.keys) }
        set {
            var next: [UUID: String] = [:]
            next.reserveCapacity(newValue.count)
            for id in newValue {
                next[id] = seenBlockFingerprints[id] ?? "*"
            }
            seenBlockFingerprints = next
        }
    }

    init(canvasId: UUID, seenBlockFingerprints: [UUID: String], dataSignature: String) {
        self.canvasId = canvasId
        self.seenBlockFingerprints = seenBlockFingerprints
        self.dataSignature = dataSignature
    }

    init(canvasId: UUID, seenBlockIds: Set<UUID>, dataSignature: String) {
        self.canvasId = canvasId
        self.seenBlockFingerprints = Dictionary(uniqueKeysWithValues: seenBlockIds.map { ($0, "*") })
        self.dataSignature = dataSignature
    }
}

/// Result of building a prompt: the text to send plus the snapshot the session will then hold.
struct CanvasPromptResult: Equatable {
    var text: String
    var snapshot: SessionContextSnapshot
}

/// Full-canvas context envelope (V2 §4). Takes exactly ONE `CanvasDocument`, so cards and data
/// from any other canvas cannot structurally appear in the prompt.
enum CanvasContextBuilder {
    static let maxTotalContextChars = 28_000
    static let dataBudget = 4_000
    static let knowledgeBudget = 4_000
    static let lineageBudget = 12_000
    static let othersBudget = 12_000
    static let olderAnswerChars = 500
    static let maxToolSummaryCharsPerCard = 1_400
    static let maxOtherCardToolSummaryChars = 600

    /// Compact deterministic content signature so retried or edited cards are detected by warm sessions.
    static func blockFingerprint(_ b: BlockNode) -> String {
        let ts = Int64((b.updatedAt.timeIntervalSince1970 * 1000).rounded())
        let respHead = fnv1a64(b.responseMarkdown.utf8.prefix(48))
        let respTail = fnv1a64(b.responseMarkdown.utf8.suffix(48))
        let lastTool = b.toolCalls.last?.status ?? ""
        let diffCount = b.toolCalls.reduce(0) { $0 + $1.diffs.count }
        return "\(ts)|\(b.status.rawValue)|\(b.promptText.count)|\(b.responseMarkdown.count)|\(b.toolCalls.count)|\(diffCount)|\(lastTool)|\(respHead)|\(respTail)"
    }

    private static func fnv1a64<S: Sequence>(_ bytes: S) -> UInt64 where S.Element == UInt8 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in bytes { h ^= UInt64(b); h &*= 0x100000001b3 }
        return h
    }

    static let dataNote = "The user attached these local datasets/files to this canvas. You may inspect, analyze, or script against them directly using their exact paths."

    /// Cards on `doc` (excluding the new block) that carry a prompt.
    static func otherBlocks(in doc: CanvasDocument, excluding blockId: UUID) -> [BlockNode] {
        doc.blocks.filter { $0.id != blockId && !$0.promptText.isEmpty && !$0.status.isActive }
            .sorted { $0.createdAt < $1.createdAt }
    }

    static func activeData(_ doc: CanvasDocument) -> [CanvasDataItem] {
        doc.dataItems.filter(\.includeInContext)
    }

    static func dataSignature(_ doc: CanvasDocument) -> String {
        activeData(doc).map(\.contextSignature).joined(separator: ";")
    }

    // MARK: Entry point

    /// - Parameters:
    ///   - reusingSession: the warm session's snapshot when the parent session is reused (Case B), else nil (Case A).
    static func buildPrompt(doc: CanvasDocument, blockId: UUID, reusingSession known: SessionContextSnapshot?,
                            focusedBlockIds: Set<UUID> = [],
                            knowledgeItems: [ProjectKnowledgeItem] = [],
                            budget: Int = maxTotalContextChars) -> CanvasPromptResult {
        guard let block = doc.block(blockId) else {
            return CanvasPromptResult(text: "", snapshot: SessionContextSnapshot(canvasId: doc.id, seenBlockIds: [], dataSignature: ""))
        }
        let others = otherBlocks(in: doc, excluding: blockId)
        let data = activeData(doc)
        let rawSig = dataSignature(doc)
        let signature = knowledgeItems.isEmpty
            ? rawSig
            : rawSig + "|k:" + knowledgeItems.map(\.id).joined(separator: ",")
        let lineage = BranchContextBuilder.ancestorChain(parentId: block.parentId, in: doc.blocks)
        let fingerprints = Dictionary(uniqueKeysWithValues: others.map { ($0.id, blockFingerprint($0)) })
        let snapshot = SessionContextSnapshot(canvasId: doc.id, seenBlockFingerprints: fingerprints, dataSignature: signature)

        let focusCards = others.filter { focusedBlockIds.contains($0.id) }
        let focusSection = focusCards.isEmpty ? "" : renderCards(focusCards, budget: min(10_000, budget / 2), tag: "focused_cards", doc: doc)
        let knowledgeSection = knowledgeItems.isEmpty ? "" : renderKnowledge(knowledgeItems, budget: min(knowledgeBudget, max(0, budget / 4)))

        // Branch-only canvases keep the V1 behaviour (lineage preamble only when needed).
        if doc.contextScope == .branchOnly {
            if (known != nil || lineage.isEmpty) && focusSection.isEmpty && knowledgeSection.isEmpty {
                return CanvasPromptResult(text: block.promptText, snapshot: snapshot)
            }
            let base = (!lineage.isEmpty && known == nil)
                ? BranchContextBuilder.buildPrompt(chain: lineage, newPrompt: block.promptText, budget: max(400, budget - knowledgeSection.count - focusSection.count))
                : block.promptText
            let combined = knowledgeSection + focusSection + base
            return CanvasPromptResult(text: combined, snapshot: snapshot)
        }

        // Case B — warm session: send only new/edited/removed cards + changed data.
        if let known, known.canvasId == doc.id {
            let lineageIds = Set(lineage.map(\.id))
            let unseen = others.filter { b in
                guard !lineageIds.contains(b.id), !focusedBlockIds.contains(b.id) else { return false }
                guard let prevFP = known.seenBlockFingerprints[b.id] else { return true }
                if prevFP == "*" { return false }
                return prevFP != blockFingerprint(b)
            }
            let currentIds = Set(doc.blocks.map(\.id))
            let removedCount = known.seenBlockFingerprints.keys.reduce(into: 0) { count, id in
                if !currentIds.contains(id) { count += 1 }
            }
            let dataChanged = signature != known.dataSignature
            if unseen.isEmpty && !dataChanged && focusSection.isEmpty && removedCount == 0 {
                return CanvasPromptResult(text: block.promptText, snapshot: snapshot)
            }
            var body = ""
            if removedCount > 0 {
                body += "<canvas_removed count=\"\(removedCount)\">Previously visible canvas card(s) were deleted or undone.</canvas_removed>\n"
            }
            if dataChanged {
                body += renderData(data, budget: dataBudget)
                body += knowledgeSection
            }
            if !unseen.isEmpty {
                body += renderCards(unseen, budget: min(othersBudget, max(0, budget - body.count)), tag: "new_canvas_cards", doc: doc)
            }
            body += focusSection
            let text = "<canvas_update canvas_title=\"\(attr(doc.title))\" total_cards=\"\(doc.blocks.count)\">\n"
                + "Since your last turn, the following changed or was explicitly focused on this canvas.\n"
                + body + "</canvas_update>\n\n<user_prompt>\n\(block.promptText)\n</user_prompt>"
            return CanvasPromptResult(text: text, snapshot: snapshot)
        }

        // Case A — fresh session.
        let lineageIds = Set(lineage.map(\.id))
        let excludedFromOther = lineageIds.union(focusedBlockIds)
        let nonLineage = others.filter { !excludedFromOther.contains($0.id) }
        if nonLineage.isEmpty && data.isEmpty && lineage.isEmpty && focusSection.isEmpty && knowledgeSection.isEmpty {
            return CanvasPromptResult(text: block.promptText, snapshot: snapshot)
        }
        let scale = Double(max(0, budget)) / Double(maxTotalContextChars)
        var body = ""
        if !data.isEmpty { body += renderData(data, budget: Int(Double(dataBudget) * scale)) }
        if !knowledgeSection.isEmpty { body += knowledgeSection }
        let lineageBody = lineage.isEmpty ? "" : renderLineage(lineage, budget: Int(Double(lineageBudget) * scale))
        let remaining = max(0, budget - body.count - lineageBody.count - focusSection.count - 220)
        if !nonLineage.isEmpty {
            body += renderCards(nonLineage, budget: min(Int(Double(othersBudget) * scale), remaining), tag: "other_canvas_cards", doc: doc)
        }
        body += lineageBody
        body += focusSection
        let wrapper = "<canvas_context canvas_title=\"\(attr(doc.title))\" total_cards=\"\(doc.blocks.count)\">\n"
            + "These are the other cards and data on the user's current canvas. Use them as shared project context.\n"
            + body + "</canvas_context>\n\n<user_prompt>\n\(block.promptText)\n</user_prompt>"
        return CanvasPromptResult(text: wrapper, snapshot: snapshot)
    }

    static func renderKnowledge(_ items: [ProjectKnowledgeItem], budget: Int) -> String {
        guard !items.isEmpty, budget > 80 else { return "" }
        let header = "<project_knowledge>\n"
        let footer = "</project_knowledge>\n"
        var remaining = max(0, budget - header.count - footer.count)
        var chunks: [String] = []
        for item in items where remaining > 40 {
            let tag = "<item kind=\"\(item.kind.rawValue)\" title=\"\(attr(item.title))\">\n"
            let close = "\n</item>\n"
            let avail = max(0, remaining - tag.count - close.count)
            guard avail >= 24 else { break }
            let body = item.content.count > avail ? String(item.content.prefix(avail)) + "…" : item.content
            let chunk = tag + body + close
            chunks.append(chunk)
            remaining = max(0, remaining - chunk.count)
        }
        guard !chunks.isEmpty else { return "" }
        return header + chunks.joined() + footer
    }

    // MARK: Sections

    static func renderData(_ items: [CanvasDataItem], budget: Int) -> String {
        guard !items.isEmpty else { return "" }
        var lines: [String] = []
        var used = 0
        for item in items {
            var line = "- [INPUT] \(item.path) (\(item.isDirectory ? "folder" : formatBytes(item.byteSize))"
            if let s = item.schemaSummary, !s.isEmpty { line += ", " + s.replacingOccurrences(of: "\n", with: " · ") }
            line += ")"
            if used + line.count > budget {
                line = String(line.prefix(max(0, budget - used)))
                if line.count < 40 { lines.append("- (\(items.count - lines.count) more item(s) omitted for length)"); break }
            }
            lines.append(line)
            used += line.count + 1
        }
        return "<canvas_data>\n\(dataNote)\n" + lines.joined(separator: "\n") + "\n</canvas_data>\n"
    }

    /// Newest cards get the most detail; older ones keep the full prompt plus bounded tool summaries and answer text.
    static func renderCards(_ cards: [BlockNode], budget: Int, tag: String, doc: CanvasDocument) -> String {
        guard !cards.isEmpty, budget > 0 else { return "" }
        let indexById = Dictionary(doc.blocks.sorted { $0.createdAt < $1.createdAt }.enumerated().map { ($1.id, $0 + 1) },
                                   uniquingKeysWith: { a, _ in a })
        var remaining = budget - (tag.count * 2 + 8)
        var rendered: [String] = []
        var omitted = 0
        let maxToolCap = tag == "focused_cards" ? maxToolSummaryCharsPerCard : maxOtherCardToolSummaryChars
        for (offset, b) in cards.enumerated().reversed() {
            let left = offset + 1
            let share = remaining / max(1, left)
            let isNewest = rendered.isEmpty
            let toolBudget = min(maxToolCap, max(0, share / 3))
            let toolSummary = renderToolSummary(for: b, budget: toolBudget)
            let rawAnswerLimit = isNewest ? max(olderAnswerChars, share - b.promptText.count - toolSummary.count - 120) : olderAnswerChars
            let card = renderCard(b, index: indexById[b.id] ?? 0,
                                  answerLimit: min(rawAnswerLimit, max(0, share - toolSummary.count - 160)),
                                  toolSummary: toolSummary)
            if card.count > remaining {
                if remaining < 240 { omitted = left; break }
                rendered.append(String(card.prefix(remaining - 20)) + "…</card>")
                remaining = 0
                omitted = offset
                break
            }
            rendered.append(card)
            remaining -= card.count + 1
        }
        var out = "<\(tag)>\n"
        if omitted > 0 { out += "(\(omitted) older card\(omitted == 1 ? "" : "s") omitted for length)\n" }
        out += rendered.reversed().joined(separator: "\n") + "\n</\(tag)>\n"
        return out
    }

    static func renderCard(_ b: BlockNode, index: Int, answerLimit: Int, toolSummary: String = "") -> String {
        let answer = b.responseMarkdown.isEmpty ? "(no response text)" : clip(b.responseMarkdown, answerLimit)
        var s = "<card id=\"\(index)\" agent=\"\(b.agent.displayName)\" created=\"\(timeString(b.createdAt))\">\n"
        s += "<user>\(BranchContextBuilder.condense(b.promptText, to: 4_000))</user>\n<assistant>\(answer)</assistant>"
        if !toolSummary.isEmpty {
            s += "\n\(toolSummary)"
        } else {
            let files = b.touchedFiles
            if !files.isEmpty { s += "\n<files>\(files.prefix(12).joined(separator: ", "))</files>" }
        }
        return s + "\n</card>"
    }

    static func renderLineage(_ chain: [BlockNode], budget: Int) -> String {
        guard !chain.isEmpty else { return "" }
        var remaining = max(0, budget - 60)
        var turns: [String] = []
        var omitted = 0
        for (offset, b) in chain.enumerated().reversed() {
            let share = remaining / max(1, offset + 1)
            // The parent (newest) keeps as much as possible.
            let limit = turns.isEmpty ? max(share, min(remaining, budget * 2 / 3)) : share
            if limit < 200 { omitted = offset + 1; break }
            let toolBudget = min(maxToolSummaryCharsPerCard, turns.isEmpty ? maxToolSummaryCharsPerCard : max(0, limit / 3))
            let toolSummary = renderToolSummary(for: b, budget: toolBudget)
            let prompt = BranchContextBuilder.condense(b.promptText, to: max(120, (limit - toolSummary.count) / 4))
            let answer = BranchContextBuilder.condense(b.responseMarkdown.isEmpty ? "(no response text)" : b.responseMarkdown,
                                                       to: max(0, limit - prompt.count - toolSummary.count - 90))
            var t = "<turn index=\"\(offset + 1)\" agent=\"\(b.agent.displayName)\">\n<user>\(prompt)</user>\n<assistant>\(answer)</assistant>"
            if !toolSummary.isEmpty { t += "\n\(toolSummary)" }
            t += "\n</turn>"
            if t.count > limit { t = String(t.prefix(max(0, limit - 8))) + "\n</turn>" }
            turns.append(t)
            remaining -= t.count + 1
        }
        var out = "<active_branch_lineage>\n"
        if omitted > 0 { out += "(\(omitted) earlier turn\(omitted == 1 ? "" : "s") omitted for length)\n" }
        return out + turns.reversed().joined(separator: "\n") + "\n</active_branch_lineage>\n"
    }

    /// Bounded `<tool_summary>` containing edited paths, command/tool statuses, and compact diff/output snippets.
    static func renderToolSummary(for block: BlockNode, budget: Int) -> String {
        let openTag = "<tool_summary>\n"
        let closeTag = "\n</tool_summary>"
        let overhead = openTag.count + closeTag.count
        guard !block.toolCalls.isEmpty, budget >= overhead + 32 else { return "" }

        let bodyCap = budget - overhead
        var lines: [String] = []
        var used = 0

        func appendLine(_ line: String) -> Bool {
            let sep = lines.isEmpty ? 0 : 1
            let avail = bodyCap - used - sep
            guard avail >= 16 else { return false }
            let finalLine = line.count > avail ? String(line.prefix(max(1, avail - 1))) + "…" : line
            lines.append(finalLine)
            used += sep + finalLine.count
            return true
        }

        let files = block.touchedFiles
        if !files.isEmpty {
            _ = appendLine("Files: \(files.prefix(12).joined(separator: ", "))")
        }

        for tool in block.toolCalls {
            let kind = tool.kind ?? "tool"
            let header = "- [\(kind):\(tool.status)] \(tool.title)"
            guard appendLine(header) else { break }
            let remaining = bodyCap - used
            guard remaining >= 40 else { break }

            if !tool.diffs.isEmpty {
                for diff in tool.diffs {
                    let left = bodyCap - used
                    guard left >= 36 else { break }
                    let excerpt = compactDiffExcerpt(diff, limit: min(360, left - 24))
                    let diffLine = "  diff \(diff.path): \(excerpt)"
                    if !appendLine(diffLine) { break }
                }
            } else {
                let outTrimmed = tool.outputText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !outTrimmed.isEmpty {
                    let singleLine = outTrimmed.replacingOccurrences(of: "\n", with: " ⏎ ")
                    let condensed = BranchContextBuilder.condense(singleLine, to: min(320, max(24, bodyCap - used - 14)))
                    _ = appendLine("  output: \(condensed)")
                }
            }
        }

        guard !lines.isEmpty else { return "" }
        let full = openTag + lines.joined(separator: "\n") + closeTag
        if full.count <= budget { return full }
        let trimmedBody = String(lines.joined(separator: "\n").prefix(max(0, bodyCap - 1))) + "…"
        return openTag + trimmedBody + closeTag
    }

    private static func compactDiffExcerpt(_ diff: FileDiffRecord, limit: Int) -> String {
        let cap = max(32, limit)
        guard let oldText = diff.oldText else {
            let cleanNew = diff.newText.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\n", with: " ⏎ ")
            return BranchContextBuilder.condense("+ " + cleanNew, to: cap)
        }
        let oldLines = oldText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let newLines = diff.newText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let oldSet = Set(oldLines)
        let newSet = Set(newLines)
        var changed: [String] = []
        for l in oldLines where !newSet.contains(l) && !l.trimmingCharacters(in: .whitespaces).isEmpty {
            changed.append("- " + l.trimmingCharacters(in: .whitespaces))
            if changed.count >= 6 { break }
        }
        for l in newLines where !oldSet.contains(l) && !l.trimmingCharacters(in: .whitespaces).isEmpty {
            changed.append("+ " + l.trimmingCharacters(in: .whitespaces))
            if changed.count >= 12 { break }
        }
        if changed.isEmpty {
            changed.append("edited (\(oldLines.count) → \(newLines.count) lines)")
        }
        return BranchContextBuilder.condense(changed.joined(separator: " | "), to: cap)
    }

    // MARK: Helpers

    static func clip(_ s: String, _ n: Int) -> String {
        guard n > 0 else { return "…" }
        return s.count > n ? String(s.prefix(n)) + "…" : s
    }

    static func attr(_ s: String) -> String {
        s.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\n", with: " ")
    }

    private static let timeLock = NSLock()
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    static func timeString(_ d: Date) -> String {
        timeLock.lock(); defer { timeLock.unlock() }
        return timeFormatter.string(from: d)
    }

    static func formatBytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }
}
