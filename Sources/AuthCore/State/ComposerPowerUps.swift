import Foundation
import SwiftUI

struct StashedPrompt: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var canvasId: UUID
    var text: String
    var createdAt: Date = Date()
}

/// Manages persistent stashed composer drafts (`prompt_stash.json`) and in-session sent-prompt
/// history for `↑`/`↓` recall.
@MainActor
final class PromptStashStore: ObservableObject {
    @Published private(set) var stashes: [UUID: StashedPrompt] = [:]
    @Published private(set) var historyByCanvas: [UUID: [String]] = [:]

    private let stashURL: URL
    private let ioQueue = DispatchQueue(label: "auth.promptstash.io", qos: .utility)

    nonisolated static let maxHistoryPerCanvas = 50

    init(rootDirectory: URL) {
        self.stashURL = rootDirectory.appendingPathComponent("prompt_stash.json")
        if let data = try? Data(contentsOf: stashURL),
           let loaded = try? CanvasStore.makeDecoder().decode([StashedPrompt].self, from: data) {
            for item in loaded { stashes[item.canvasId] = item }
        }
    }

    func stash(_ text: String, for canvasId: UUID) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        stashes[canvasId] = StashedPrompt(canvasId: canvasId, text: text)
        persist()
    }

    func popStash(for canvasId: UUID) -> String? {
        guard let item = stashes.removeValue(forKey: canvasId) else { return nil }
        persist()
        return item.text
    }

    func clearStash(for canvasId: UUID) {
        guard stashes.removeValue(forKey: canvasId) != nil else { return }
        persist()
    }

    func recordHistory(_ prompt: String, for canvasId: UUID) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var list = historyByCanvas[canvasId] ?? []
        if list.last != trimmed {
            list.append(trimmed)
            if list.count > Self.maxHistoryPerCanvas {
                list.removeFirst(list.count - Self.maxHistoryPerCanvas)
            }
            historyByCanvas[canvasId] = list
        }
    }

    func history(for canvasId: UUID) -> [String] {
        historyByCanvas[canvasId] ?? []
    }

    private func persist() {
        let items = Array(stashes.values).sorted { $0.createdAt > $1.createdAt }
        let url = stashURL
        ioQueue.async {
            if let data = try? CanvasStore.makeEncoder().encode(items) {
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: url, options: .atomic)
            }
        }
    }
}

// MARK: - Composer Tokens (@files / @cards / /commands / $skills)

enum ComposerTokenKind: Equatable, Sendable {
    case mention    // @
    case slash      // /
    case skill      // $
}

struct ComposerActiveToken: Equatable, Sendable {
    var kind: ComposerTokenKind
    var query: String
    var utf16Location: Int
    var utf16Length: Int
}

struct ComposerSuggestion: Identifiable, Equatable, Sendable {
    enum Payload: Equatable, Sendable {
        case filePath(String)
        case cardTitle(id: UUID, title: String)
        case quickCommand(QuickCommand)
        case skill(name: String, content: String)
    }

    var id: String
    var title: String
    var subtitle: String
    var icon: String
    var payload: Payload
}

enum ComposerMentionParser {
    /// Detects a trailing `@query`, `/query`, or `$query` token at the end of `text`
    /// so the autocomplete popover can offer instant completions.
    static func activeToken(in text: String) -> ComposerActiveToken? {
        guard !text.isEmpty else { return nil }
        let ns = text as NSString
        var start = ns.length
        while start > 0 {
            let ch = ns.character(at: start - 1)
            if ch == 32 || ch == 10 || ch == 9 || ch == 13 { // whitespace
                break
            }
            start -= 1
        }
        let len = ns.length - start
        guard len >= 1 else { return nil }
        let lead = ns.character(at: start)
        let kind: ComposerTokenKind
        switch lead {
        case 64: kind = .mention   // '@'
        case 47: kind = .slash     // '/'
        case 36: kind = .skill     // '$'
        default: return nil
        }
        let query = ns.substring(with: NSRange(location: start + 1, length: len - 1))
        if kind == .slash && query.contains("/") { return nil } // ignore file paths like `/usr/bin`
        return ComposerActiveToken(
            kind: kind,
            query: query,
            utf16Location: start,
            utf16Length: len
        )
    }

    /// Replaces the trailing `activeToken` with `replacement`.
    static func replacingActiveToken(in text: String, token: ComposerActiveToken, with replacement: String) -> String {
        let ns = text as NSString
        guard token.utf16Location + token.utf16Length <= ns.length else { return text }
        let prefix = ns.substring(to: token.utf16Location)
        return prefix + replacement
    }

    /// Extracts explicit `@path/to/file.ext` mentions written in the prompt.
    static func extractReferencedFiles(from text: String) -> [String] {
        let pattern = #"(?:^|\s)@([A-Za-z0-9_.\-/~]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var seen = Set<String>()
        var out: [String] = []
        for m in matches where m.numberOfRanges >= 2 {
            let value = ns.substring(with: m.range(at: 1))
            if (value.contains(".") || value.contains("/")) && seen.insert(value).inserted {
                out.append(value)
            }
        }
        return out
    }
}

/// Formats structured composer attachments (`<review_comments>`, `<cited_excerpts>`, `<referenced_files>`)
/// cleanly around the user's raw prompt text.
enum ComposerPromptFormatter {
    static func format(
        prompt: String,
        reviewComments: [ReviewCommentChip],
        citations: [CitedExcerptChip],
        referencedFiles: [String]
    ) -> String {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reviewComments.isEmpty || !citations.isEmpty || !referencedFiles.isEmpty else {
            return trimmed
        }

        var parts: [String] = []
        if !reviewComments.isEmpty {
            var block = "<review_comments>\n"
            for rc in reviewComments {
                let loc = rc.lineNumber.map { "\(rc.filePath):\($0)" } ?? rc.filePath
                block += "<comment location=\"\(loc)\">\n"
                if !rc.linePreview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    block += "<code_line>\(rc.linePreview.trimmingCharacters(in: .whitespacesAndNewlines))</code_line>\n"
                }
                block += "\(rc.comment)\n</comment>\n"
            }
            block += "</review_comments>"
            parts.append(block)
        }

        if !citations.isEmpty {
            var block = "<cited_excerpts>\n"
            for c in citations {
                block += "<excerpt source=\"\(c.sourceTitle)\">\n\(c.excerpt)\n</excerpt>\n"
            }
            block += "</cited_excerpts>"
            parts.append(block)
        }

        if !referencedFiles.isEmpty {
            var block = "<referenced_files>\n"
            for f in referencedFiles {
                block += "<file>\(f)</file>\n"
            }
            block += "</referenced_files>"
            parts.append(block)
        }

        if !trimmed.isEmpty { parts.append(trimmed) }
        return parts.joined(separator: "\n\n")
    }
}
