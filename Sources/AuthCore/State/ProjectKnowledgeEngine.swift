import Foundation

enum KnowledgeKind: String, Codable, Equatable, Sendable {
    case repoRule = "rule"
    case skill = "skill"
    case learnedLesson = "lesson"

    var label: String {
        switch self {
        case .repoRule: return "Rule"
        case .skill: return "Skill"
        case .learnedLesson: return "Lesson"
        }
    }

    var icon: String {
        switch self {
        case .repoRule: return "book.closed"
        case .skill: return "sparkles"
        case .learnedLesson: return "lightbulb"
        }
    }
}

struct ProjectKnowledgeItem: Identifiable, Equatable, Hashable, Sendable {
    var id: String
    var kind: KnowledgeKind
    var title: String
    var sourcePath: String?
    var content: String
}

/// Bounded, non-symlink scanner for repository rules (`.cursorrules`, `.cursor/rules/`, `.windsurfrules`,
/// `.clinerules`, `copilot-instructions.md`), installed skills (`SKILL.md`), and canvas lessons.
enum ProjectKnowledgeEngine {
    static let maxFileBytes = 16 * 1024
    static let maxItems = 24
    static let maxLessons = 12

    static func allAvailable(workspacePath: String?, blocks: [BlockNode]) -> [ProjectKnowledgeItem] {
        var items: [ProjectKnowledgeItem] = []
        if let workspacePath {
            items.append(contentsOf: scanWorkspace(workspacePath))
        }
        items.append(contentsOf: scanUserGlobalSkills(existingIds: Set(items.map(\.id))))
        items.append(contentsOf: extractLessons(from: blocks))
        return Array(items.prefix(maxItems + maxLessons))
    }

    static func scanWorkspace(_ rootPath: String) -> [ProjectKnowledgeItem] {
        let rootURL = URL(fileURLWithPath: rootPath).standardizedFileURL
        guard !isSymlink(rootURL) else { return [] }
        let resolvedRoot = rootURL.resolvingSymlinksInPath().path
        var results: [ProjectKnowledgeItem] = []

        let fixedRules: [(rel: String, title: String)] = [
            (".cursorrules", ".cursorrules"),
            (".windsurfrules", ".windsurfrules"),
            (".clinerules", ".clinerules"),
            (".github/copilot-instructions.md", "copilot-instructions.md"),
            ("CLAUDE.md", "CLAUDE.md"),
            ("AGENTS.md", "AGENTS.md")
        ]
        for rule in fixedRules {
            let candidate = rootURL.appendingPathComponent(rule.rel)
            if let text = readSafeTextFile(candidate, confinedTo: resolvedRoot) {
                results.append(ProjectKnowledgeItem(
                    id: "rule:\(rule.rel)",
                    kind: .repoRule,
                    title: rule.title,
                    sourcePath: candidate.path,
                    content: text
                ))
            }
        }

        // Scan `.cursor/rules/*.md` and `.cursor/rules/*.mdc`
        let cursorRulesDir = rootURL.appendingPathComponent(".cursor/rules", isDirectory: true)
        if !isSymlink(cursorRulesDir),
           let entries = try? FileManager.default.contentsOfDirectory(at: cursorRulesDir, includingPropertiesForKeys: [.isSymbolicLinkKey]) {
            for url in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let ext = url.pathExtension.lowercased()
                guard ext == "md" || ext == "mdc" else { continue }
                if let text = readSafeTextFile(url, confinedTo: resolvedRoot) {
                    results.append(ProjectKnowledgeItem(
                        id: "rule:.cursor/rules/\(url.lastPathComponent)",
                        kind: .repoRule,
                        title: url.lastPathComponent,
                        sourcePath: url.path,
                        content: text
                    ))
                }
                if results.count >= maxItems { return results }
            }
        }

        // Scan repo skills: `.claude/skills/*/SKILL.md`, `.gemini/skills/*/SKILL.md`, `.agents/skills/*/SKILL.md`
        for dir in [".claude/skills", ".gemini/skills", ".agents/skills"] {
            let skillsRoot = rootURL.appendingPathComponent(dir, isDirectory: true)
            let discovered = scanSkillsDirectory(skillsRoot, confinedTo: resolvedRoot, idPrefix: "skill:repo:\(dir)")
            results.append(contentsOf: discovered)
            if results.count >= maxItems { break }
        }
        return Array(results.prefix(maxItems))
    }

    private static let globalSkillsLock = NSLock()
    nonisolated(unsafe) private static var cachedGlobalSkillsEntry: (built: Date, items: [ProjectKnowledgeItem])?
    nonisolated(unsafe) private static var globalSkillsInFlight = false

    static func cachedUserGlobalSkills(ttl: TimeInterval = 120) -> [ProjectKnowledgeItem] {
        let now = Date()
        globalSkillsLock.lock()
        let existing = cachedGlobalSkillsEntry
        let isFresh = existing.map { now.timeIntervalSince($0.built) < ttl } ?? false
        if !isFresh && !globalSkillsInFlight {
            globalSkillsInFlight = true
            globalSkillsLock.unlock()
            DispatchQueue.global(qos: .utility).async {
                let items = scanUserGlobalSkills()
                globalSkillsLock.lock()
                cachedGlobalSkillsEntry = (Date(), items)
                globalSkillsInFlight = false
                globalSkillsLock.unlock()
            }
            return existing?.items ?? []
        }
        globalSkillsLock.unlock()
        return existing?.items ?? []
    }

    static func scanUserGlobalSkills(existingIds: Set<String> = []) -> [ProjectKnowledgeItem] {
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        var out: [ProjectKnowledgeItem] = []
        var seen = existingIds
        for rel in [".claude/skills", ".gemini/skills", ".agents/skills"] {
            let dirURL = home.appendingPathComponent(rel, isDirectory: true)
            for item in scanSkillsDirectory(dirURL, confinedTo: dirURL.resolvingSymlinksInPath().path, idPrefix: "skill:user:\(rel)") {
                if seen.insert(item.id).inserted { out.append(item) }
                if out.count >= maxItems { return out }
            }
        }
        return out
    }

    static func extractLessons(from blocks: [BlockNode]) -> [ProjectKnowledgeItem] {
        let prefixes = ["always ", "never ", "prefer ", "avoid ", "make sure to ", "do not "]
        var seen = Set<String>()
        var out: [ProjectKnowledgeItem] = []

        for block in blocks where block.status == .completed && !block.promptText.isEmpty {
            for rawLine in block.promptText.split(whereSeparator: \.isNewline) {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                let lower = line.lowercased()
                guard line.count >= 14, line.count <= 260 else { continue }
                if prefixes.contains(where: { lower.hasPrefix($0) }), seen.insert(lower).inserted {
                    let shortTitle = line.count > 48 ? String(line.prefix(47)) + "…" : line
                    out.append(ProjectKnowledgeItem(
                        id: "lesson:\(fnv1a64Hex(lower))",
                        kind: .learnedLesson,
                        title: shortTitle,
                        sourcePath: nil,
                        content: line
                    ))
                    if out.count >= maxLessons { return out }
                }
            }
        }
        return out
    }

    private static func fnv1a64Hex(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h ^= UInt64(b); h &*= 0x100000001b3 }
        return String(h, radix: 16)
    }

    // MARK: - Safe filesystem helpers

    private static func scanSkillsDirectory(_ dirURL: URL, confinedTo rootPath: String, idPrefix: String) -> [ProjectKnowledgeItem] {
        guard !isSymlink(dirURL),
              let subdirs = try? FileManager.default.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
              ) else {
            return []
        }
        var out: [ProjectKnowledgeItem] = []
        for sub in subdirs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard !isSymlink(sub) else { continue }
            let skillMD = sub.appendingPathComponent("SKILL.md")
            if let text = readSafeTextFile(skillMD, confinedTo: rootPath) {
                out.append(ProjectKnowledgeItem(
                    id: "\(idPrefix)/\(sub.lastPathComponent)",
                    kind: .skill,
                    title: sub.lastPathComponent,
                    sourcePath: skillMD.path,
                    content: text
                ))
            }
        }
        return out
    }

    private static func isSymlink(_ url: URL) -> Bool {
        let vals = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
        return vals?.isSymbolicLink == true
    }

    private static func readSafeTextFile(_ url: URL, confinedTo rootPath: String) -> String? {
        guard FileManager.default.fileExists(atPath: url.path), !isSymlink(url) else { return nil }
        let resolved = url.resolvingSymlinksInPath().path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard resolved == rootPath || resolved.hasPrefix(prefix) else { return nil }
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        guard let data = try? fh.read(upToCount: maxFileBytes),
              !data.prefix(2048).contains(0) else { return nil }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
