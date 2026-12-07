import Foundation

/// How a new block obtains its ACP session (PLAN §5.C).
enum SessionRoute: Equatable {
    /// Case 1 — new root: fresh `session/new`, send the prompt as-is.
    case freshRoot
    /// Case 2 — linear continuation on the same agent: reuse the parent's live/resumable session.
    case reuseParent(sessionId: String)
    /// Case 3 — true branch / cross-agent / cold-resume failure: fresh session + ancestor preamble.
    case branchWithContext
}

enum SessionRouter {
    /// Pure routing decision. `parentOtherChildren` counts the parent's children *excluding* the new block.
    static func route(child: BlockNode, parent: BlockNode?, parentOtherChildren: Int, cwd: String) -> SessionRoute {
        guard let parent else { return .freshRoot }
        if parentOtherChildren == 0,
           child.agent == parent.agent,
           parent.ownsSessionTip,
           let sid = parent.acpSessionId,
           parent.status == .completed || parent.status == .cancelled,
           parent.sessionCwd == nil || parent.sessionCwd == cwd {
            return .reuseParent(sessionId: sid)
        }
        return .branchWithContext
    }
}

/// Builds the bounded `<branch_context>` preamble from the exact ancestor chain `[Root, …, Parent]`.
enum BranchContextBuilder {
    static let defaultBudget = 24_000

    /// Root → … → parent (inclusive). Never includes siblings or other branches.
    static func ancestorChain(parentId: UUID?, in blocks: [BlockNode]) -> [BlockNode] {
        let byId = Dictionary(blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var chain: [BlockNode] = []
        var seen = Set<UUID>()
        var cursor = parentId.flatMap { byId[$0] }
        while let b = cursor, seen.insert(b.id).inserted {
            chain.append(b)
            cursor = b.parentId.flatMap { byId[$0] }
        }
        return chain.reversed()
    }

    static let header = """
    You are continuing a branched conversation. Below is the exact ancestor chain leading to the user's new prompt. Treat it as prior conversation history and answer the new prompt directly.
    """

    static func renderTurn(index: Int, block: BlockNode, prompt: String, response: String) -> String {
        var s = "[Turn \(index) — User]\n\(prompt)\n\n[Turn \(index) — Assistant (\(block.agent.displayName))]\n"
        s += response.isEmpty ? "(no response text)" : response
        let files = block.touchedFiles
        if !files.isEmpty { s += "\n(Files touched: \(files.joined(separator: ", ")))" }
        return s
    }

    /// Head + tail excerpt that fits in `limit` characters.
    static func condense(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        let marker = "\n… [condensed] …\n"
        guard limit > marker.count + 40 else { return String(text.prefix(max(0, limit))) }
        let keep = limit - marker.count
        let head = keep * 3 / 5
        let tail = keep - head
        return String(text.prefix(head)) + marker + String(text.suffix(tail))
    }

    /// Full preamble + new prompt. Older turns are condensed (oldest dropped first) so the context
    /// block stays within `budget`; the immediate parent is always kept verbatim.
    static func buildPrompt(chain: [BlockNode], newPrompt: String, budget: Int = defaultBudget) -> String {
        guard let parent = chain.last else { return newPrompt }
        let older = Array(chain.dropLast())
        let parentTurn = renderTurn(index: chain.count, block: parent,
                                    prompt: parent.promptText, response: parent.responseMarkdown)
        let fixed = header.count + parentTurn.count + 64
        var remaining = max(0, budget - fixed)

        var renderedOlder: [String] = []
        let fullOlder = older.enumerated().map { i, b in
            renderTurn(index: i + 1, block: b, prompt: b.promptText, response: b.responseMarkdown)
        }
        let separators = older.count * 2
        if fullOlder.reduce(0, { $0 + $1.count }) + separators <= remaining {
            renderedOlder = fullOlder
        } else {
            // Walk newest → oldest, giving each turn an equal share of what is left.
            var picked: [String] = []
            var omitted = 0
            for (offset, b) in older.enumerated().reversed() {
                let turnsLeft = offset + 1
                let share = remaining / max(1, turnsLeft)
                if share < 400 {
                    omitted = offset + 1
                    break
                }
                let promptPart = condense(b.promptText, to: max(120, share / 4))
                let overhead = 80 + b.agent.displayName.count
                let responsePart = condense(b.responseMarkdown, to: max(0, share - promptPart.count - overhead))
                let turn = renderTurn(index: offset + 1, block: b, prompt: promptPart, response: responsePart)
                let clipped = turn.count > share ? String(turn.prefix(share)) : turn
                picked.append(clipped)
                remaining -= clipped.count + 2
            }
            if omitted > 0 { picked.append("(\(omitted) earlier turn\(omitted == 1 ? "" : "s") omitted for length)") }
            renderedOlder = picked.reversed()
        }

        var body = header + "\n\n"
        for t in renderedOlder { body += t + "\n\n" }
        body += parentTurn
        return "<branch_context>\n\(body)\n</branch_context>\n\n<user_prompt>\n\(newPrompt)\n</user_prompt>"
    }
}
