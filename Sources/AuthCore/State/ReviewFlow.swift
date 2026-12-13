import SwiftUI

struct ReviewRun: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable {
        case implementing, reviewing, waitingForApproval, approved, stopped
    }

    var phase = Phase.implementing
    var reviewerId: UUID?
}

extension WorkspaceController {
    func startReviewFlow(_ task: String, canvasId: UUID, parent: UUID?, implementer: AgentProvider) -> UUID? {
        guard let doc = documents[canvasId], doc.workspacePath != nil else {
            showToast("Attach a Git workspace before starting a review flow.", isError: true)
            return nil
        }
        if implementer == .codex && doc.codexWorkspaceWrite != true {
            showToast("Enable Codex Workspace Write for the implementation step.", isError: true)
            return nil
        }
        guard agents.state(.codex) != .missing else {
            showToast("The review flow needs Codex as its read-only reviewer.", isError: true)
            return nil
        }
        return submitPrompt(task, in: canvasId, parentId: parent, agent: implementer,
                            model: defaultModel(for: implementer), effort: defaultEffort(for: implementer),
                            reviewRun: ReviewRun())
    }

    /// Advances only the two cards belonging to this run. A failed or interrupted step cannot apply work.
    func advanceReviewFlow(canvasId: UUID, blockId: UUID, status: BlockStatus) {
        guard let doc = documents[canvasId], let block = doc.block(blockId) else { return }
        if let run = block.reviewRun, run.phase == .implementing {
            guard status == .completed, block.worktreePath != nil, block.checkpointAfterRef != nil else {
                mutateBlock(canvasId, blockId) { $0.reviewRun?.phase = .stopped }
                return
            }
            let prompt = """
            Review the implementation in this isolated worktree for the request below.
            Inspect the changes and report correctness risks, regressions, and missing checks.
            Leave all files unchanged. The user decides whether to apply the implementation.

            \(block.promptText)
            """
            let reviewer = submitPrompt(prompt, in: canvasId, parentId: blockId, agent: .codex,
                                        model: defaultModel(for: .codex), effort: defaultEffort(for: .codex),
                                        reviewSourceId: blockId)
            mutateBlock(canvasId, blockId) {
                $0.reviewRun?.phase = reviewer == nil ? .stopped : .reviewing
                $0.reviewRun?.reviewerId = reviewer
            }
        } else if let source = block.reviewSourceId, let run = doc.block(source)?.reviewRun,
                  run.phase == .reviewing, run.reviewerId == blockId {
            mutateBlock(canvasId, source) { $0.reviewRun?.phase = status == .completed ? .waitingForApproval : .stopped }
        }
    }

    func approveReviewFlow(canvasId: UUID, implementationId: UUID) {
        guard documents[canvasId]?.block(implementationId)?.reviewRun?.phase == .waitingForApproval else { return }
        applyWinningVariant(canvasId: canvasId, winnerBlockId: implementationId) { [weak self] applied in
            if applied { self?.mutateBlock(canvasId, implementationId) { $0.reviewRun?.phase = .approved } }
        }
    }
}

struct ReviewFlowBanner: View {
    @EnvironmentObject private var controller: WorkspaceController
    @EnvironmentObject private var session: WindowSession
    let block: BlockNode
    @State private var confirming = false

    var body: some View {
        if let doc = session.activeCanvas,
           let implementation = block.reviewRun != nil ? block : doc.block(block.reviewSourceId),
           let run = implementation.reviewRun {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label(label(run.phase), systemImage: "checklist")
                    Spacer()
                    if let reviewer = run.reviewerId, reviewer != block.id, doc.block(reviewer) != nil {
                        Button("Open Review") { session.navigatePage(to: reviewer, forward: true) }
                    }
                    if run.phase == .waitingForApproval, implementation.worktreePath != nil {
                        Button("Approve and Apply…") { confirming = true }
                            .buttonStyle(.borderedProminent)
                            .disabled(implementation.checkpointAfterRef == nil)
                    }
                }
                if run.phase == .waitingForApproval, implementation.checkpointAfterRef == nil {
                    Text("Waiting for the implementation snapshot.")
                        .foregroundStyle(Theme.textSecondary)
                }
                if run.phase == .stopped, implementation.worktreePath != nil {
                    Text("The isolated worktree is available in Compare Variants.")
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .font(.caption)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.subtleFill))
            .confirmationDialog("Apply the reviewed changes to the workspace?", isPresented: $confirming) {
                Button("Apply Changes") { controller.approveReviewFlow(canvasId: doc.id, implementationId: implementation.id) }
            } message: {
                Text("Auth makes a backup checkpoint before applying the worktree’s changes.")
            }
        }
    }

    private func label(_ phase: ReviewRun.Phase) -> String {
        switch phase {
        case .implementing: return "Implementing in an isolated worktree"
        case .reviewing: return "Codex is reviewing the worktree"
        case .waitingForApproval: return "Review complete · awaiting your decision"
        case .approved: return "Reviewed changes applied"
        case .stopped: return "Review flow stopped"
        }
    }
}

struct LaunchReviewFlowView: View {
    @EnvironmentObject private var controller: WorkspaceController
    @EnvironmentObject private var session: WindowSession
    @Environment(\.dismiss) private var dismiss
    @State private var task = ""
    @State private var agent = AgentProvider.antigravity

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Implement and Review").font(.headline)
            Picker("Implementer", selection: $agent) {
                ForEach(AgentProvider.allCases) { Text($0.displayName).tag($0) }
            }
            TextField("Describe the change", text: $task, axis: .vertical).lineLimit(3...8)
            Text("The implementer works in a Git worktree. Codex reviews it with read-only access. You decide what to apply.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Start") {
                    guard let id = session.activeCanvasId,
                          let child = controller.startReviewFlow(task, canvasId: id,
                                                                parent: session.pageBlockId ?? session.selectedBlockId, implementer: agent)
                    else { return }
                    session.enterPage(child)
                    dismiss()
                }.keyboardShortcut(.defaultAction)
                .disabled(task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20).frame(width: 510)
        .onAppear { agent = session.composerAgent }
    }
}
