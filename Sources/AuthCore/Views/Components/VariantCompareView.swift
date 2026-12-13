import SwiftUI

/// Side-by-side modal comparing Antigravity vs Claude "Ask Both" worktree variants,
/// showing response previews and exact file diffs with 1-click "Apply Winner to Workspace".
struct VariantCompareView: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    let groupId: UUID

    @State private var diffsByBlock: [UUID: [GitDiffFile]] = [:]
    @State private var isLoading = true

    private var variants: [BlockNode] {
        guard let doc = session.activeCanvas else { return [] }
        return doc.blocks.filter { $0.variantGroupId == groupId }.sorted { $0.agent.rawValue < $1.agent.rawValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                AuthLogoMark(size: 18, style: .subtleCrimson)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Compare Variants")
                        .font(Theme.font(16, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Text("Isolated parallel git worktrees — pick a winner to apply to your workspace")
                        .font(Theme.font(11.5))
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                if let cid = session.activeCanvasId {
                    Button("Discard Worktrees") {
                        controller.discardVariantGroup(canvasId: cid, groupId: groupId)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(variants.contains { $0.status.isActive || $0.reviewRun?.phase == .reviewing })
                }
                Button { session.compareVariantGroupId = nil } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Theme.subtleFill))
                }
                .buttonStyle(.plain)
            }

            if variants.isEmpty {
                Text("No variant cards found for this group.")
                    .font(Theme.font(13))
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.vertical, 28)
                    .frame(maxWidth: .infinity)
            } else {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(variants) { variant in
                        variantColumn(variant)
                    }
                }
                .frame(maxHeight: 500)
            }
        }
        .padding(20)
        .frame(width: 860)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Theme.popoverBackground)
                .shadow(color: .black.opacity(0.42), radius: 32, y: 12)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Theme.popoverBorder, lineWidth: 1)
        )
        .onAppear(perform: loadDiffs)
    }

    private func variantColumn(_ block: BlockNode) -> some View {
        let files = diffsByBlock[block.id] ?? []
        let hasWorktree = block.worktreePath != nil
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                AgentIconView(provider: block.agent, size: 14)
                Text(block.agent.displayName)
                    .font(Theme.font(13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                if let m = block.modelName ?? block.modelId {
                    Text(m).font(Theme.font(10.5)).foregroundStyle(Theme.textTertiary).lineLimit(1)
                }
                Spacer()
                StatusIndicator(status: block.status)
                if let cid = session.activeCanvasId, hasWorktree, block.reviewRun == nil,
                   !variants.contains(where: { $0.status.isActive }) {
                    Button("Apply Winner") {
                        controller.applyWinningVariant(canvasId: cid, winnerBlockId: block.id)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .controlSize(.small)
                }
            }

            if !block.responseMarkdown.isEmpty {
                Text(block.responseMarkdown.prefix(420))
                    .font(Theme.font(11.5))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(5)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.subtleFill))
            }

            Divider()

            if isLoading && files.isEmpty && hasWorktree {
                ProgressView().controlSize(.small)
            } else if !hasWorktree {
                Text("Worktree already cleaned up or workspace had no commits.")
                    .font(Theme.font(11.5))
                    .foregroundStyle(Theme.textTertiary)
            } else if files.isEmpty {
                Text("No file modifications made in this variant.")
                    .font(Theme.font(11.5))
                    .foregroundStyle(Theme.textTertiary)
            } else {
                Text("\(files.count) file\(files.count == 1 ? "" : "s") modified")
                    .font(Theme.font(11, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(files) { file in
                            DiffView(
                                diff: FileDiffRecord(path: file.path, oldText: file.oldText, newText: file.newText),
                                displayPath: file.path
                            )
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.cardBorder))
    }

    private func loadDiffs() {
        let items = variants.compactMap { b -> (id: UUID, wt: String, base: String?)? in
            guard let wt = b.worktreePath else { return nil }
            return (b.id, wt, b.checkpointBeforeRef)
        }
        isLoading = true
        Task.detached(priority: .userInitiated) {
            var map: [UUID: [GitDiffFile]] = [:]
            for item in items {
                map[item.id] = GitWorktreeEngine.variantDiffs(worktreePath: item.wt, baseCommit: item.base)
            }
            let finalMap = map
            await MainActor.run {
                diffsByBlock = finalMap
                isLoading = false
            }
        }
    }
}
