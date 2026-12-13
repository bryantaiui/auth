import Foundation

enum PlanExecutionMode: String, CaseIterable, Identifiable, Sendable {
    case branchChildren = "branch"
    case parallelSwarm = "parallel"
    case sequentialQueue = "queue"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .branchChildren: return "Branch Children"
        case .parallelSwarm: return "Parallel Swarm"
        case .sequentialQueue: return "Sequential Queue"
        }
    }
}

enum PlanAgentAssignment: String, CaseIterable, Identifiable, Sendable {
    case alternate = "alternate"
    case antigravityOnly = "antigravity"
    case claudeOnly = "claude"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .alternate: return "Alternate Antigravity ↔ Claude"
        case .antigravityOnly: return "Antigravity"
        case .claudeOnly: return "Claude"
        }
    }

    func agent(forStepIndex index: Int, defaultAgent: AgentProvider) -> AgentProvider {
        switch self {
        case .antigravityOnly: return .antigravity
        case .claudeOnly: return .claude
        case .alternate:
            return index % 2 == 0 ? defaultAgent : defaultAgent.opposite
        }
    }
}

struct PlanStep: Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var index: Int
    var title: String
    var body: String
    var isCompleted: Bool = false
}

/// Extracts actionable numbered/checkbox/heading steps from an assistant markdown response
/// so users can launch parallel branches or a sequential queue directly from a plan card.
enum PlanExtractor {
    static let maxSteps = 24

    private final class CacheEntry: NSObject {
        let updatedAt: Date
        let count: Int
        let steps: [PlanStep]
        init(updatedAt: Date, count: Int, steps: [PlanStep]) {
            self.updatedAt = updatedAt
            self.count = count
            self.steps = steps
        }
    }

    private static let stepCache: NSCache<NSUUID, CacheEntry> = {
        let c = NSCache<NSUUID, CacheEntry>()
        c.countLimit = 128
        return c
    }()

    static func cachedSteps(for blockId: UUID, updatedAt: Date, markdown: String) -> [PlanStep] {
        let key = blockId as NSUUID
        if let hit = stepCache.object(forKey: key),
           hit.updatedAt == updatedAt,
           hit.count == markdown.utf8.count {
            return hit.steps
        }
        let steps = extractSteps(from: markdown)
        stepCache.setObject(CacheEntry(updatedAt: updatedAt, count: markdown.utf8.count, steps: steps), forKey: key)
        return steps
    }

    static func extractSteps(from markdown: String) -> [PlanStep] {
        let lines = markdown.components(separatedBy: .newlines)
        var steps: [PlanStep] = []
        var inCodeFence = false

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inCodeFence.toggle()
                continue
            }
            if inCodeFence { continue }

            if let parsed = parseStepLine(trimmed) {
                let cleanTitle = stripMarkdownFormatting(parsed.text)
                guard !cleanTitle.isEmpty else { continue }
                let idx = steps.count + 1
                let title = cleanTitle.count > 88 ? String(cleanTitle.prefix(87)) + "…" : cleanTitle
                steps.append(PlanStep(
                    index: idx,
                    title: title,
                    body: parsed.text,
                    isCompleted: parsed.checked
                ))
                if steps.count >= maxSteps { break }
            }
        }
        return steps
    }

    private static func parseStepLine(_ line: String) -> (text: String, checked: Bool)? {
        // 1. Checkboxes: "- [ ] Do X" / "* [x] Done"
        if line.hasPrefix("- [ ] ") || line.hasPrefix("* [ ] ") {
            return (String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces), false)
        }
        if line.hasPrefix("- [x] ") || line.hasPrefix("- [X] ") || line.hasPrefix("* [x] ") || line.hasPrefix("* [X] ") {
            return (String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces), true)
        }

        // 2. Numbered lists: "1. Do X" or "1) Do X"
        if let range = line.range(of: #"^\d+[\.\)]\s+"#, options: .regularExpression) {
            let text = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : (text, false)
        }

        // 3. Explicit step headings: "## Step 1: Foo" / "### 1. Bar" / "#### Phase 2 — Baz"
        if let range = line.range(of: #"^#{2,4}\s+(?:(?:Step|Phase|Wave|Task)\s+\d+[:.\-\s]+|\d+[\.\)]\s+)"#, options: [.regularExpression, .caseInsensitive]) {
            let text = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : (text, false)
        }
        return nil
    }

    private static func stripMarkdownFormatting(_ s: String) -> String {
        s.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
