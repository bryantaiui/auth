import Foundation

struct WorktreeHandle: Equatable, Sendable {
    var path: String
    var branch: String
    var baseCommit: String
    var baseRepoPath: String
}

/// Manages isolated `git worktree` checkouts so parallel "Ask Both" coding runs
/// can edit the same repository simultaneously without file conflicts.
enum GitWorktreeEngine {
    static var worktreesRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Auth/Worktrees", isDirectory: true)
    }

    static func createVariantWorktree(
        baseRepoPath: String,
        provider: AgentProvider,
        variantGroupId: UUID,
        variantId: UUID? = nil
    ) -> WorktreeHandle? {
        guard let root = GitCheckpointEngine.repoRoot(for: baseRepoPath),
              GitCheckpointEngine.hasHeadCommit(in: root) else {
            return nil
        }
        let headRes = GitCheckpointEngine.runGit(["rev-parse", "HEAD"], in: root)
        guard headRes.status == 0 else { return nil }
        let baseCommit = headRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !baseCommit.isEmpty else { return nil }

        let groupDir = worktreesRoot.appendingPathComponent(variantGroupId.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: groupDir, withIntermediateDirectories: true)

        let name = provider.rawValue + (variantId.map { "-" + $0.uuidString.lowercased() } ?? "")
        let wtURL = groupDir.appendingPathComponent(name, isDirectory: true)
        let branch = "auth/variant-\(variantGroupId.uuidString.prefix(8).lowercased())-\(name)"

        // Remove stale leftover directory if a previous attempt crashed mid-way.
        if FileManager.default.fileExists(atPath: wtURL.path) {
            _ = GitCheckpointEngine.runGit(["worktree", "remove", "--force", wtURL.path], in: root)
            try? FileManager.default.removeItem(at: wtURL)
        }
        _ = GitCheckpointEngine.runGit(["branch", "-D", branch], in: root)

        let addRes = GitCheckpointEngine.runGit(
            ["worktree", "add", "-b", branch, wtURL.path, baseCommit],
            in: root
        )
        guard addRes.status == 0 else { return nil }

        // Propagate current dirty working tree diff + untracked files + `.worktreeinclude`/`.env` patterns.
        propagateDirtyState(from: root, to: wtURL.path, baseCommit: baseCommit)

        // Capture a baseline checkpoint inside the worktree AFTER dirty propagation so variantDiffs &
        // applyVariantToMainRepo isolate only edits produced inside this worktree (no re-create conflicts on pre-existing untracked files).
        let wtBaseRef = "refs/auth/checkpoints/wt-base-\(variantGroupId.uuidString.prefix(8).lowercased())-\(name)"
        let snapshotRef = GitCheckpointEngine.captureCheckpoint(
            in: wtURL.path,
            refName: wtBaseRef,
            message: "Auth variant base (\(provider.displayName))"
        ) ?? baseCommit

        return WorktreeHandle(
            path: wtURL.path,
            branch: branch,
            baseCommit: snapshotRef,
            baseRepoPath: root
        )
    }

    static func variantDiffs(worktreePath: String, baseCommit: String?) -> [GitDiffFile] {
        GitCheckpointEngine.workingTreeDiffs(in: worktreePath, againstRef: baseCommit ?? "HEAD")
    }

    static func applyVariantToMainRepo(
        worktreePath: String,
        baseRepoPath: String,
        baseCommit: String,
        reviewedRef: String? = nil
    ) -> Result<String, Error> {
        guard let root = GitCheckpointEngine.repoRoot(for: baseRepoPath) else {
            return .failure(NSError(domain: "AuthWorktree", code: 1, userInfo: [NSLocalizedDescriptionKey: "Workspace is not a git repository."]))
        }

        // Capture rollback safety snapshot in main repo before applying variant edits.
        let stamp = Int(Date().timeIntervalSince1970)
        _ = GitCheckpointEngine.captureCheckpoint(
            in: root,
            refName: "refs/auth/checkpoints/pre-apply-\(stamp)-\(UUID().uuidString.prefix(6))",
            message: "Pre-apply backup before merging variant from \(worktreePath)"
        )

        // Capture end snapshot in worktree using temp index so git diff only includes agent changes.
        let wtEndRef = "refs/auth/checkpoints/wt-end-\(UUID().uuidString.prefix(8).lowercased())"
        let endRef = GitCheckpointEngine.captureCheckpoint(
            in: worktreePath,
            refName: wtEndRef,
            message: "Variant end snapshot"
        )
        defer {
            if let endRef { _ = GitCheckpointEngine.runGit(["update-ref", "-d", endRef], in: worktreePath) }
        }
        if let reviewedRef {
            guard let endRef, GitCheckpointEngine.runGit(
                ["diff", "--quiet", reviewedRef, endRef, "--"], in: worktreePath
            ).status == 0 else {
                return .failure(NSError(domain: "AuthWorktree", code: 4, userInfo: [
                    NSLocalizedDescriptionKey: "The worktree changed after implementation. Run a new review before applying."
                ]))
            }
        }
        let diffArgs = endRef.map { ["diff", "--binary", baseCommit, $0] } ?? ["diff", "--binary", baseCommit]
        if endRef == nil {
            _ = GitCheckpointEngine.runGit(["add", "-N", "."], in: worktreePath)
        }
        let diffRes = GitCheckpointEngine.runGit(diffArgs, in: worktreePath)
        guard diffRes.status == 0 else {
            return .failure(NSError(domain: "AuthWorktree", code: 2, userInfo: [NSLocalizedDescriptionKey: diffRes.stderr]))
        }
        if diffRes.stdoutData.isEmpty {
            return .success("No changes in this variant.")
        }

        let applyRes = GitCheckpointEngine.runGit(
            ["apply", "--3way", "-"],
            in: root,
            stdinData: diffRes.stdoutData
        )
        if applyRes.status == 0 {
            return .success("Applied variant changes to workspace.")
        }
        let errMsg = applyRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failure(NSError(
            domain: "AuthWorktree",
            code: 3,
            userInfo: [NSLocalizedDescriptionKey: errMsg.isEmpty ? "Patch conflict when applying variant." : errMsg]
        ))
    }

    static func removeWorktree(path: String, branch: String?, baseRepoPath: String) {
        if let root = GitCheckpointEngine.repoRoot(for: baseRepoPath) {
            _ = GitCheckpointEngine.runGit(["worktree", "remove", "--force", path], in: root)
            if let branch, !branch.isEmpty {
                _ = GitCheckpointEngine.runGit(["branch", "-D", branch], in: root)
            }
        }
        try? FileManager.default.removeItem(atPath: path)
    }

    // MARK: - Dirty state propagation

    private static func propagateDirtyState(from root: String, to worktreePath: String, baseCommit: String) {
        // Apply tracked working-tree diff onto worktree so variant starts from exact user state.
        let diffRes = GitCheckpointEngine.runGit(["diff", "--binary", baseCommit], in: root)
        if diffRes.status == 0, !diffRes.stdoutData.isEmpty {
            _ = GitCheckpointEngine.runGit(["apply", "--3way", "-"], in: worktreePath, stdinData: diffRes.stdoutData)
        }

        // Copy untracked non-ignored files (up to 1 MB each).
        let untrackedRes = GitCheckpointEngine.runGit(["ls-files", "--others", "--exclude-standard", "-z"], in: root)
        if untrackedRes.status == 0 {
            let paths = untrackedRes.stdoutData.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
            for rel in paths where !rel.isEmpty {
                copyRelativeFileIfSmall(rel, from: root, to: worktreePath, maxBytes: 1_048_576)
            }
        }

        // Copy optional `.worktreeinclude` entries + root `.env*` files if present and <= 1 MB.
        let fm = FileManager.default
        let includeURL = URL(fileURLWithPath: root).appendingPathComponent(".worktreeinclude")
        if let includeText = try? String(contentsOf: includeURL, encoding: .utf8) {
            for rawLine in includeText.split(whereSeparator: \.isNewline) {
                let rel = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rel.isEmpty, !rel.hasPrefix("#") else { continue }
                copyRelativeFileIfSmall(rel, from: root, to: worktreePath, maxBytes: 1_048_576)
            }
        } else if let entries = try? fm.contentsOfDirectory(atPath: root) {
            for entry in entries where entry.hasPrefix(".env") && !entry.hasSuffix(".example") {
                copyRelativeFileIfSmall(entry, from: root, to: worktreePath, maxBytes: 1_048_576)
            }
        }
    }

    private static func copyRelativeFileIfSmall(_ rel: String, from root: String, to dstRoot: String, maxBytes: Int) {
        let src = (root as NSString).appendingPathComponent(rel)
        let dst = (dstRoot as NSString).appendingPathComponent(rel)
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: src),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let size = attrs[.size] as? Int, size <= maxBytes else {
            return
        }
        let parent = (dst as NSString).deletingLastPathComponent
        try? fm.createDirectory(atPath: parent, withIntermediateDirectories: true)
        try? fm.removeItem(atPath: dst)
        try? fm.copyItem(atPath: src, toPath: dst)
    }
}
