import AppKit
import SwiftUI

/// Right-hand Git Changes & Checkpoint Diff panel: inspects working tree changes or a block's
/// pre/post-turn snapshot, supports 1-click checkpoint restore, and lets users add inline line comments.
struct RightDiffPane: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession

    enum DiffScope: String, CaseIterable {
        case workingTree = "Working Tree"
        case blockSnapshot = "Block Turn"
    }

    @State private var scope: DiffScope = .workingTree
    @State private var gitStatus: GitStatusSummary?
    @State private var diffs: [GitDiffFile] = []
    @State private var isLoading = false
    @State private var confirmRestoreUseAfter: Bool? = nil

    private var selectedBlock: BlockNode? {
        guard let doc = session.activeCanvas else { return nil }
        return doc.block(session.pageBlockId ?? session.selectedBlockId)
    }

    private var activeRepoPath: String? {
        selectedBlock?.worktreePath ?? session.activeCanvas?.workspacePath
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            controlsHeader
            Rectangle().fill(Theme.divider).frame(height: 1)

            if !session.pendingReviewComments.isEmpty {
                reviewCommentsStrip
                Rectangle().fill(Theme.divider).frame(height: 1)
            }

            if activeRepoPath == nil {
                emptyState("Attach a workspace folder to inspect Git changes and turn snapshots.", icon: "folder.badge.questionmark")
            } else if isLoading && diffs.isEmpty {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Inspecting repository changes…")
                        .font(Theme.font(12))
                        .foregroundStyle(Theme.textTertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if diffs.isEmpty {
                emptyState(scope == .blockSnapshot ? "No file diff recorded for this block turn." : "Working tree is clean.", icon: "checkmark.circle")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(diffs) { file in
                            DiffView(
                                diff: FileDiffRecord(path: file.path, oldText: file.oldText, newText: file.newText),
                                displayPath: file.path,
                                onCommentLine: { lineNumber, preview in
                                    promptForLineComment(file: file.path, lineNumber: lineNumber, preview: preview)
                                }
                            )
                        }
                    }
                    .padding(12)
                }
            }
        }
        .onAppear(perform: reload)
        .onChange(of: session.activeCanvasId) { _, _ in reload() }
        .onChange(of: session.selectedBlockId) { _, _ in reload() }
        .onChange(of: session.pageBlockId) { _, _ in reload() }
        .onChange(of: scope) { _, _ in reload() }
        .confirmationDialog("Restore workspace snapshot?", isPresented: Binding(
            get: { confirmRestoreUseAfter != nil },
            set: { if !$0 { confirmRestoreUseAfter = nil } }
        )) {
            Button("Restore Snapshot", role: .destructive) {
                if let cid = session.activeCanvasId, let bid = selectedBlock?.id, let useAfter = confirmRestoreUseAfter {
                    controller.restoreBlockCheckpoint(canvasId: cid, blockId: bid, useAfter: useAfter)
                }
                confirmRestoreUseAfter = nil
            }
            Button("Cancel", role: .cancel) { confirmRestoreUseAfter = nil }
        } message: {
            Text("Auth saves an automatic pre-restore backup checkpoint before reverting files, leaving .gitignored files untouched.")
        }
    }

    private var controlsHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let st = gitStatus {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.branch").font(.system(size: 11, weight: .semibold))
                        Text(st.branch).font(Theme.font(11.5, weight: .semibold))
                        if st.isDirty {
                            Text("· \(st.changedFiles.count) changed")
                                .font(Theme.font(11))
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Theme.subtleFill))
                } else {
                    Text(activeRepoPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "No workspace")
                        .font(Theme.font(11.5, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Button(action: reload) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Theme.subtleFill))
                }
                .buttonStyle(.plain)
                .help("Refresh Git diff")
            }

            HStack(spacing: 8) {
                Picker("", selection: $scope) {
                    ForEach(DiffScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if let b = selectedBlock, b.checkpointBeforeRef != nil {
                    Button {
                        confirmRestoreUseAfter = false
                    } label: {
                        Label("Revert Before", systemImage: "clock.arrow.circlepath")
                            .font(Theme.font(11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Restore workspace files to the snapshot captured before this turn")
                }
            }
        }
        .padding(10)
    }

    private var reviewCommentsStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(session.pendingReviewComments.count) inline review comment\(session.pendingReviewComments.count == 1 ? "" : "s") queued for composer")
                    .font(Theme.font(11, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Spacer()
                Button("Focus Composer") { session.focusComposer() }
                    .buttonStyle(.plain)
                    .font(Theme.font(11, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                Button("Clear") { session.pendingReviewComments.removeAll() }
                    .buttonStyle(.plain)
                    .font(Theme.font(11))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Theme.accent.opacity(0.06))
    }

    private func emptyState(_ text: String, icon: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 24))
                .foregroundStyle(Theme.textTertiary)
            Text(text)
                .font(Theme.font(12.5))
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func promptForLineComment(file: String, lineNumber: Int, preview: String) {
        let alert = NSAlert()
        alert.messageText = "Comment on \(URL(fileURLWithPath: file).lastPathComponent):\(lineNumber)"
        alert.informativeText = preview.trimmingCharacters(in: .whitespaces)
        let tf = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        tf.placeholderString = "Write review instruction for agent…"
        alert.accessoryView = tf
        alert.addButton(withTitle: "Add Comment")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            session.addReviewComment(filePath: file, lineNumber: lineNumber, linePreview: preview, comment: tf.stringValue)
        }
    }

    private func reload() {
        guard let repoPath = activeRepoPath else {
            gitStatus = nil
            diffs = []
            return
        }
        let currentScope = scope
        let beforeRef = selectedBlock?.checkpointBeforeRef
        let afterRef = selectedBlock?.checkpointAfterRef
        isLoading = true
        Task.detached(priority: .userInitiated) {
            let status = GitCheckpointEngine.statusSummary(in: repoPath)
            let files: [GitDiffFile]
            if currentScope == .blockSnapshot, let beforeRef {
                if let afterRef {
                    files = GitCheckpointEngine.diffRefs(in: repoPath, from: beforeRef, to: afterRef)
                } else {
                    files = GitCheckpointEngine.workingTreeDiffs(in: repoPath, againstRef: beforeRef)
                }
            } else {
                files = GitCheckpointEngine.workingTreeDiffs(in: repoPath)
            }
            await MainActor.run {
                gitStatus = status
                diffs = files
                isLoading = false
            }
        }
    }
}
