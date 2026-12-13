import AppKit
import SwiftUI

struct CanvasGroup: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var title: String
    var blockIds: [UUID]
}

struct CanvasNote: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var title: String
    var markdown: String = ""
}

struct CanvasExtras: Codable, Equatable, Sendable {
    var focuses: [CanvasGroup] = []
    var frames: [CanvasGroup] = []
    var notes: [CanvasNote] = []
    var bookmarks: Set<UUID> = []
}

struct AgentRunChoice: Codable, Equatable, Sendable {
    var provider: AgentProvider
    var model: String?
    var effort: String?
}

struct AgentComparison: Codable, Equatable, Sendable {
    var left: AgentRunChoice
    var right: AgentRunChoice
}

struct InboxEntry: Identifiable, Equatable, Sendable {
    enum State: String, CaseIterable { case approval = "Needs approval", working = "Working", failed = "Failed", done = "Done" }
    var canvasId: UUID
    var canvasTitle: String
    var block: BlockNode
    var state: State
    var id: String { "\(canvasId)/\(block.id)" }

    static func entries(in documents: [CanvasDocument], approvalIds: Set<UUID>) -> [InboxEntry] {
        documents.flatMap { doc in
            doc.blocks.compactMap { block -> InboxEntry? in
                let state: State
                if approvalIds.contains(block.id) { state = .approval }
                else if block.status.isActive { state = .working }
                else if block.status == .error { state = .failed }
                else if block.status == .completed || block.status == .cancelled { state = .done }
                else { return nil }
                return InboxEntry(canvasId: doc.id, canvasTitle: doc.title, block: block, state: state)
            }
        }.sorted { $0.block.updatedAt > $1.block.updatedAt }
    }
}

extension WorkspaceController {
    func editCanvasExtras(_ id: UUID, _ edit: (inout CanvasExtras) -> Void) {
        mutateCanvas(id) { doc in
            var extras = doc.extras ?? CanvasExtras()
            edit(&extras)
            doc.extras = extras
        }
    }

    func loadInbox() async -> [InboxEntry] {
        let stored = summaries.filter { !$0.isArchived && documents[$0.id] == nil }.map(\.id)
        let store = store
        let cached = await Task.detached(priority: .utility) {
            stored.compactMap { store.loadCanvas($0) }
        }.value
        let current = documents.values.filter { !$0.isArchived }
        let merged = Array(current) + cached.filter { documents[$0.id] == nil }
        return InboxEntry.entries(in: merged, approvalIds: Set(pendingPermissions.compactMap(\.blockId)))
    }
}

extension WindowSession {
    func focusSelected() {
        guard let doc = activeCanvas else { return }
        let selected = doc.blocks.filter { selectedBlockIds.contains($0.id) }.map(\.id)
        guard !selected.isEmpty else { return }
        if selected.count == 1 { enterPage(selected[0]); return }
        focusGroup = doc.extras?.focuses.first { Set($0.blockIds) == Set(selected) }
            ?? CanvasGroup(title: "", blockIds: selected)
    }

    func openInboxEntry(_ entry: InboxEntry) {
        if activeCanvasId != entry.canvasId { selectCanvas(entry.canvasId) }
        if activeCanvas?.block(entry.block.id) != nil { enterPage(entry.block.id) }
    }

    func inspectFile(path: String, line: Int? = nil, relativeTo workspace: String? = nil) {
        inspectedFile = FileInspection(path: path, line: line, workspace: workspace ?? activeCanvas?.workspacePath)
        openRightPane(.files)
    }
}

extension WorkspaceController {
    var configuredComparison: AgentComparison {
        preferences.comparison ?? AgentComparison(left: AgentRunChoice(provider: .antigravity),
                                                  right: AgentRunChoice(provider: .claude))
    }
}

extension WindowSession {
    func toggleBookmark(_ blockId: UUID) {
        guard let id = activeCanvasId else { return }
        controller.editCanvasExtras(id) {
            if !$0.bookmarks.insert(blockId).inserted { $0.bookmarks.remove(blockId) }
        }
    }
}

extension WindowSession {
    func resumeCodexInTerminal(_ block: BlockNode) {
        guard block.agent == .codex, block.ownsSessionTip, let id = block.acpSessionId,
              let cwd = block.sessionCwd, controller.sessionOwners[id] == nil,
              !controller.terminalCodexThreads.contains(id), !terminal.isRunning else {
            controller.showToast("Finish the turn and close the current terminal before resuming Codex.", isError: true)
            return
        }
        guard let executable = BinaryResolver.resolve(.codex, override: controller.preferences.binaryOverride(for: .codex)) else {
            controller.showToast("Codex executable is unavailable.", isError: true)
            return
        }
        controller.terminalCodexThreads.insert(id)
        Task {
            do {
                let resumed = await controller.agents.ensureSession(.codex, sessionId: id, cwd: cwd, expectedTurnId: block.codexTurnId)
                guard resumed else { throw ACPError.invalidResponse("This saved Codex turn is no longer its thread tip.") }
                try await controller.agents.detachCodexThreadForTerminal(id)
                if terminal.resumeCodex(threadId: id, directory: cwd, executable: executable, home: controller.agents.codexHome) {
                    openRightPane(.terminal)
                    terminal.focusToken += 1
                } else {
                    controller.terminalCodexThreads.remove(id)
                }
            } catch {
                controller.terminalCodexThreads.remove(id)
                controller.showToast(AgentManager.short(error), isError: true)
            }
        }
    }
}
