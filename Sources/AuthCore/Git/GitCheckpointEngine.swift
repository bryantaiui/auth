import Foundation

struct GitStatusSummary: Equatable, Sendable {
    var branch: String
    var isDirty: Bool
    var changedFiles: [String]
    var ahead: Int
    var behind: Int
}

struct GitDiffFile: Identifiable, Equatable, Sendable {
    var id: String { path }
    var path: String
    var status: String      // M, A, D, R
    var additions: Int
    var deletions: Int
    var oldText: String?
    var newText: String
    var isBinary: Bool = false
}

/// Non-blocking Git checkpoint & diff engine built on `/usr/bin/git`.
/// All checkpoint captures use an isolated temporary `GIT_INDEX_FILE` so the user's real `.git/index` is never modified.
enum GitCheckpointEngine {
    static let maxDiffFiles = 64
    static let maxFileBytes = 256 * 1024

    // MARK: - Process runner

    struct CommandResult: Sendable {
        var status: Int32
        var stdout: String
        var stderr: String
        var stdoutData: Data
    }

    static func runGitAsync(
        _ args: [String],
        in repoPath: String,
        extraEnv: [String: String] = [:],
        stdinData: Data? = nil,
        timeout: TimeInterval = 20
    ) async -> CommandResult {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: runGit(args, in: repoPath, extraEnv: extraEnv, stdinData: stdinData, timeout: timeout))
            }
        }
    }

    static func runGit(
        _ args: [String],
        in repoPath: String,
        extraEnv: [String: String] = [:],
        stdinData: Data? = nil,
        timeout: TimeInterval = 20
    ) -> CommandResult {
        let gitURL = URL(fileURLWithPath: "/usr/bin/git")
        let proc = Process()
        let outPipe = Pipe()
        let errPipe = Pipe()
        let inPipe = stdinData != nil ? Pipe() : nil
        proc.executableURL = gitURL
        proc.arguments = args
        proc.currentDirectoryURL = URL(fileURLWithPath: repoPath)

        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["LC_ALL"] = "C"
        for (k, v) in extraEnv { env[k] = v }
        proc.environment = env
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        if let inPipe { proc.standardInput = inPipe }

        let sem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in sem.signal() }

        do {
            try proc.run()
        } catch {
            return CommandResult(status: -1, stdout: "", stderr: error.localizedDescription, stdoutData: Data())
        }

        if let inPipe, let stdinData {
            inPipe.fileHandleForWriting.write(stdinData)
            try? inPipe.fileHandleForWriting.close()
        }

        // Drain pipes concurrently with wait so >64KB output cannot deadlock.
        var outData = Data()
        var errData = Data()
        let readGroup = DispatchGroup()
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        if sem.wait(timeout: .now() + timeout) == .timedOut {
            proc.terminate()
            _ = sem.wait(timeout: .now() + 1)
        }
        _ = readGroup.wait(timeout: .now() + 2)

        return CommandResult(
            status: proc.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self),
            stdoutData: outData
        )
    }

    // MARK: - Repo status

    static func repoRoot(for path: String) -> String? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        let res = runGit(["rev-parse", "--show-toplevel"], in: path)
        guard res.status == 0 else { return nil }
        let trimmed = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func isGitRepo(_ path: String) -> Bool {
        repoRoot(for: path) != nil
    }

    static func hasHeadCommit(in repoPath: String) -> Bool {
        runGit(["rev-parse", "--verify", "HEAD"], in: repoPath).status == 0
    }

    static func statusSummary(in repoPath: String) -> GitStatusSummary? {
        guard let root = repoRoot(for: repoPath) else { return nil }
        let res = runGit(["status", "--porcelain=v1", "--branch"], in: root)
        guard res.status == 0 else { return nil }

        var branch = "HEAD"
        var ahead = 0
        var behind = 0
        var changed: [String] = []

        for line in res.stdout.split(whereSeparator: \.isNewline).map(String.init) {
            if line.hasPrefix("## ") {
                let header = String(line.dropFirst(3))
                if let dots = header.range(of: "...") {
                    branch = String(header[..<dots.lowerBound])
                    if let bracketStart = header.firstIndex(of: "["), let bracketEnd = header.firstIndex(of: "]") {
                        let meta = String(header[header.index(after: bracketStart)..<bracketEnd])
                        for part in meta.split(separator: ",") {
                            let p = part.trimmingCharacters(in: .whitespaces)
                            if p.hasPrefix("ahead "), let n = Int(p.dropFirst(6)) { ahead = n }
                            if p.hasPrefix("behind "), let n = Int(p.dropFirst(7)) { behind = n }
                        }
                    }
                } else {
                    branch = header.replacingOccurrences(of: "No commits yet on ", with: "")
                }
            } else if line.count >= 4 {
                let filePart = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if let arrow = filePart.range(of: " -> ") {
                    changed.append(String(filePart[arrow.upperBound...]))
                } else {
                    changed.append(filePart)
                }
            }
        }
        return GitStatusSummary(
            branch: branch,
            isDirty: !changed.isEmpty,
            changedFiles: changed,
            ahead: ahead,
            behind: behind
        )
    }

    // MARK: - Hidden-ref Checkpoints (`refs/auth/checkpoints/...`)

    static func captureCheckpoint(in repoPath: String, refName: String, message: String) -> String? {
        guard let root = repoRoot(for: repoPath) else { return nil }
        let tempIdx = FileManager.default.temporaryDirectory
            .appendingPathComponent("auth-git-idx-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempIdx) }

        // Resolve actual .git dir (works for both normal repos and worktrees where .git is a file).
        let gitDirRes = runGit(["rev-parse", "--git-dir"], in: root)
        if gitDirRes.status == 0 {
            let rawGitDir = gitDirRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedGitDir = rawGitDir.hasPrefix("/") ? rawGitDir : (root as NSString).appendingPathComponent(rawGitDir)
            let realIndex = (resolvedGitDir as NSString).appendingPathComponent("index")
            if FileManager.default.fileExists(atPath: realIndex) {
                try? FileManager.default.copyItem(atPath: realIndex, toPath: tempIdx.path)
            }
        }

        let env = ["GIT_INDEX_FILE": tempIdx.path]
        let addRes = runGit(["add", "-A"], in: root, extraEnv: env)
        guard addRes.status == 0 else { return nil }

        let treeRes = runGit(["write-tree"], in: root, extraEnv: env)
        guard treeRes.status == 0 else { return nil }
        let treeOid = treeRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !treeOid.isEmpty else { return nil }

        var commitArgs = ["commit-tree", treeOid]
        let headRes = runGit(["rev-parse", "--verify", "HEAD"], in: root)
        if headRes.status == 0 {
            let headOid = headRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !headOid.isEmpty { commitArgs += ["-p", headOid] }
        }
        commitArgs += ["-m", message]

        let commitRes = runGit(commitArgs, in: root)
        guard commitRes.status == 0 else { return nil }
        let commitOid = commitRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !commitOid.isEmpty else { return nil }

        let updateRes = runGit(["update-ref", refName, commitOid], in: root)
        guard updateRes.status == 0 else { return nil }
        return refName
    }

    static func restoreCheckpoint(in repoPath: String, ref: String) -> Bool {
        guard let root = repoRoot(for: repoPath) else { return false }
        guard runGit(["rev-parse", "--verify", ref], in: root).status == 0 else { return false }

        // Always create a safety backup before touching the working tree.
        let stamp = Int(Date().timeIntervalSince1970)
        _ = captureCheckpoint(
            in: root,
            refName: "refs/auth/checkpoints/pre-restore-\(stamp)-\(UUID().uuidString.prefix(6))",
            message: "Pre-restore automatic backup before restoring \(ref)"
        )

        // Identify files that should exist in target snapshot.
        let targetTreeRes = runGit(["ls-tree", "-r", "--name-only", "-z", ref], in: root)
        guard targetTreeRes.status == 0 else { return false }
        let targetFiles = Set(parseNullDelimitedPaths(targetTreeRes.stdoutData))

        // Identify current tracked + non-ignored untracked files; NEVER delete `.gitignore`d files.
        let currentRes = runGit(["ls-files", "-co", "--exclude-standard", "-z"], in: root)
        if currentRes.status == 0 {
            let currentFiles = parseNullDelimitedPaths(currentRes.stdoutData)
            for relPath in currentFiles where !targetFiles.contains(relPath) {
                let full = (root as NSString).appendingPathComponent(relPath)
                try? FileManager.default.removeItem(atPath: full)
            }
        }

        // Restore working tree from snapshot without clobbering user's staged `.git/index`.
        if targetFiles.isEmpty { return true }
        let restoreRes = runGit(["restore", "--source", ref, "--worktree", "--", "."], in: root)
        return restoreRes.status == 0
    }

    // MARK: - Diffs

    static func diffRefs(in repoPath: String, from fromRef: String, to toRef: String) -> [GitDiffFile] {
        guard let root = repoRoot(for: repoPath) else { return [] }
        let nsRes = runGit(["diff", "--name-status", fromRef, toRef], in: root)
        guard nsRes.status == 0 else { return [] }
        let limited = Array(parseNameStatus(nsRes.stdout).prefix(maxDiffFiles))
        var specs: [String] = []
        specs.reserveCapacity(limited.count * 2)
        for entry in limited {
            if entry.status != "A" { specs.append("\(fromRef):\(entry.path)") }
            if entry.status != "D" { specs.append("\(toRef):\(entry.path)") }
        }
        let blobs = batchShowFiles(in: root, objectSpecs: specs)
        return buildDiffFiles(
            in: root,
            entries: limited,
            oldContent: { path in blobs["\(fromRef):\(path)"] },
            newContent: { path in blobs["\(toRef):\(path)"] }
        )
    }

    static func workingTreeDiffs(in repoPath: String, againstRef: String = "HEAD") -> [GitDiffFile] {
        guard let root = repoRoot(for: repoPath) else { return [] }
        var entries: [(status: String, path: String)] = []

        if runGit(["rev-parse", "--verify", againstRef], in: root).status == 0 {
            let tracked = runGit(["diff", "--name-status", againstRef], in: root)
            if tracked.status == 0 {
                entries.append(contentsOf: parseNameStatus(tracked.stdout))
            }
        }

        let untracked = runGit(["ls-files", "--others", "--exclude-standard", "-z"], in: root)
        if untracked.status == 0 {
            let seen = Set(entries.map(\.path))
            for p in parseNullDelimitedPaths(untracked.stdoutData) where !seen.contains(p) {
                entries.append(("A", p))
            }
        }

        let limited = Array(entries.prefix(maxDiffFiles))
        let specs = limited.compactMap { $0.status == "A" ? nil : "\(againstRef):\($0.path)" }
        let blobs = batchShowFiles(in: root, objectSpecs: specs)
        return buildDiffFiles(
            in: root,
            entries: limited,
            oldContent: { path in blobs["\(againstRef):\(path)"] },
            newContent: { path in readDiskFile(in: root, path: path) }
        )
    }

    // MARK: - Private helpers

    private static func buildDiffFiles(
        in root: String,
        entries: [(status: String, path: String)],
        oldContent: (String) -> Data?,
        newContent: (String) -> Data?
    ) -> [GitDiffFile] {
        var out: [GitDiffFile] = []
        for entry in entries.prefix(maxDiffFiles) {
            let oldData = entry.status == "A" ? nil : oldContent(entry.path)
            let newData = entry.status == "D" ? nil : newContent(entry.path)

            if isLikelyBinary(oldData) || isLikelyBinary(newData) {
                out.append(GitDiffFile(
                    path: entry.path,
                    status: entry.status,
                    additions: 0,
                    deletions: 0,
                    oldText: nil,
                    newText: "[Binary file]",
                    isBinary: true
                ))
                continue
            }

            let oldStr = oldData.map { boundedUTF8($0) }
            let newStr = newData.map { boundedUTF8($0) } ?? ""
            let stats = lineStats(old: oldStr, new: newStr)
            out.append(GitDiffFile(
                path: entry.path,
                status: entry.status,
                additions: stats.additions,
                deletions: stats.deletions,
                oldText: oldStr,
                newText: newStr,
                isBinary: false
            ))
        }
        return out
    }

    /// Reads all requested `<ref>:<path>` blobs in a single `git cat-file --batch` invocation.
    private static func batchShowFiles(in root: String, objectSpecs: [String]) -> [String: Data] {
        guard !objectSpecs.isEmpty else { return [:] }
        let stdinStr = objectSpecs.joined(separator: "\n") + "\n"
        let res = runGit(["cat-file", "--batch"], in: root, stdinData: Data(stdinStr.utf8))
        guard res.status == 0 else { return [:] }

        let data = res.stdoutData
        var out: [String: Data] = [:]
        out.reserveCapacity(objectSpecs.count)
        var pos = data.startIndex
        for spec in objectSpecs {
            guard pos < data.endIndex,
                  let nl = data[pos...].firstIndex(of: 0x0A) else { break }
            let header = String(decoding: data[pos..<nl], as: UTF8.self)
            pos = data.index(after: nl)
            if header.hasSuffix(" missing") {
                continue
            }
            guard let sizeStr = header.split(separator: " ").last,
                  let size = Int(sizeStr),
                  size >= 0 else { break }
            let avail = data.distance(from: pos, to: data.endIndex)
            let readCount = min(size, avail)
            let blobEnd = data.index(pos, offsetBy: readCount)
            let capEnd = data.index(pos, offsetBy: min(readCount, maxFileBytes + 1))
            out[spec] = Data(data[pos..<capEnd])
            pos = blobEnd
            if pos < data.endIndex && data[pos] == 0x0A {
                pos = data.index(after: pos)
            }
        }
        return out
    }

    private static func readDiskFile(in root: String, path: String) -> Data? {
        let full = (root as NSString).appendingPathComponent(path)
        guard let fh = FileHandle(forReadingAtPath: full) else { return nil }
        defer { try? fh.close() }
        return try? fh.read(upToCount: maxFileBytes)
    }

    private static func boundedUTF8(_ data: Data) -> String {
        if data.count > maxFileBytes {
            return String(decoding: data.prefix(maxFileBytes), as: UTF8.self) + "\n… [truncated]"
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func isLikelyBinary(_ data: Data?) -> Bool {
        guard let data else { return false }
        return data.prefix(4096).contains(0)
    }

    private static func parseNameStatus(_ text: String) -> [(status: String, path: String)] {
        var out: [(String, String)] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "\t")
            guard parts.count >= 2 else { continue }
            let code = String(parts[0].prefix(1))
            let path = parts.count >= 3 ? String(parts[2]) : String(parts[1])
            out.append((code, path))
        }
        return out
    }

    private static func parseNullDelimitedPaths(_ data: Data) -> [String] {
        guard !data.isEmpty else { return [] }
        return data.split(separator: 0).compactMap {
            let s = String(decoding: $0, as: UTF8.self)
            return s.isEmpty ? nil : s
        }
    }

    private static func lineStats(old: String?, new: String) -> (additions: Int, deletions: Int) {
        let oldLines = (old ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let newLines = new.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if old == nil { return (newLines.count, 0) }
        if new.isEmpty { return (0, oldLines.count) }
        let diff = newLines.difference(from: oldLines)
        var adds = 0
        var dels = 0
        for change in diff {
            switch change {
            case .insert: adds += 1
            case .remove: dels += 1
            }
        }
        return (adds, dels)
    }
}

extension GitCheckpointEngine {
    enum FileUndoResult: Sendable { case restored, changedSinceTurn, unavailable }

    static func undoFile(in workspace: String, path: String, before: String, after: String) -> FileUndoResult {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard let root = repoRoot(for: workspace), !components.isEmpty,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.lowercased() != ".git" }),
              before.hasPrefix("refs/auth/checkpoints/"), after.hasPrefix("refs/auth/checkpoints/") else { return .unavailable }
        let rootURL = URL(fileURLWithPath: root, isDirectory: true).resolvingSymlinksInPath()
        let target = rootURL.appendingPathComponent(path)
        guard target.resolvingSymlinksInPath().path == target.path,
              runGit(["check-ignore", "-q", "--", path], in: root).status == 1 else { return .unavailable }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("auth-file-undo-\(UUID())", isDirectory: true)
        do { try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false) } catch { return .unavailable }
        defer { try? FileManager.default.removeItem(at: temp) }
        let env = ["GIT_INDEX_FILE": temp.appendingPathComponent("index").path]

        func matchesAfter() -> Bool {
            for command in [
                ["read-tree", after],
                ["--literal-pathspecs", "add", "-A", "--", path],
                ["--literal-pathspecs", "diff", "--cached", "--quiet", after, "--", path]
            ] {
                let outcome = runGit(command, in: root, extraEnv: env)
                // An already absent deleted file is not in the temporary index.
                if command.contains("add"), outcome.status != 0,
                   !FileManager.default.fileExists(atPath: target.path),
                   runGit(["cat-file", "-e", "\(after):\(path)"], in: root).status != 0 { continue }
                guard outcome.status == 0 else { return false }
            }
            return true
        }

        let patch = runGit(["--literal-pathspecs", "diff", "--no-ext-diff", "--no-renames", "--binary",
                            before, after, "--", path], in: root)
        guard patch.status == 0, !patch.stdoutData.isEmpty else { return .unavailable }
        guard matchesAfter() else { return .changedSinceTurn }
        let patchURL = temp.appendingPathComponent("undo.patch")
        do { try patch.stdoutData.write(to: patchURL, options: .atomic) } catch { return .unavailable }
        guard runGit(["apply", "--reverse", "--check", patchURL.path], in: root).status == 0,
              captureCheckpoint(in: root, refName: "refs/auth/checkpoints/pre-file-undo-\(UUID())",
                                message: "Auth backup before undoing \(path)") != nil else { return .unavailable }
        guard matchesAfter() else { return .changedSinceTurn }
        return runGit(["apply", "--reverse", patchURL.path], in: root).status == 0 ? .restored : .unavailable
    }
}
