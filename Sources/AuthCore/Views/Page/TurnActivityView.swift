import SwiftUI

struct TurnActivityView: View {
    let block: BlockNode
    let workspace: String?
    let review: (() -> Void)?
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if !block.toolCalls.isEmpty {
                    Button { expanded.toggle() } label: {
                        Label(summary, systemImage: expanded ? "chevron.down" : "chevron.right")
                    }.buttonStyle(.plain)
                }
                if block.status.isActive {
                    let step = block.toolCalls.last { $0.status == "in_progress" || $0.status == "pending" }
                    let stage = block.status == .awaitingPermission ? "Waiting for approval" : "Working"
                    Text(step?.title ?? stage).lineLimit(1).foregroundStyle(.secondary)
                    Text(block.createdAt, style: .timer).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer()
                if let review { Button("Review Changes", action: review).buttonStyle(.link) }
            }.font(.caption)
            if expanded {
                ForEach(block.toolCalls) { tool in
                    ToolCallCardView(tool: tool, workspace: workspace)
                }
            }
        }
    }

    private var summary: String {
        let tools = block.toolCalls
        let reads = tools.filter { $0.kind == "read" }.count
        let edits = tools.filter { $0.kind == "edit" }.count
        let commands = tools.filter { $0.kind == "execute" }
        let failed = tools.filter { $0.status == "failed" }.count
        var pieces = ["\(tools.count) steps"]
        if reads > 0 { pieces.append("\(reads) reads") }
        if edits > 0 { pieces.append("\(edits) edits") }
        let checks = commands.filter { $0.title.range(of: #"\b(test|pytest|xcodebuild|lint|check)\b"#, options: [.regularExpression, .caseInsensitive]) != nil }
        if !checks.isEmpty {
            let passed = checks.filter { $0.status == "completed" }.count
            pieces.append("\(passed)/\(checks.count) reported checks passed")
        }
        if failed > 0 { pieces.append("\(failed) failed") }
        return pieces.joined(separator: " · ")
    }
}
