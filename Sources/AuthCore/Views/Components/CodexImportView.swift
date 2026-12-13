import AppKit
import SwiftUI

struct CodexImportView: View {
    @EnvironmentObject private var controller: WorkspaceController
    @EnvironmentObject private var session: WindowSession
    @Environment(\.dismiss) private var dismiss
    @State private var threads: [JSONValue] = []
    @State private var recentTurns: [JSONValue] = []
    @State private var cursor: String?
    @State private var threadInput = ""
    @State private var previewedId: String?
    @State private var title = "Codex chat"
    @State private var anchor: String?
    @State private var directory: URL?
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import Codex Chat").font(.title2)
            HStack {
                TextField("Codex thread link or ID", text: $threadInput)
                Button("Preview") { perform { try await preview() } }
                    .disabled(threadInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
            }
            if previewedId != nil {
                Text(title).font(.headline)
                Picker("Continue through", selection: $anchor) {
                    ForEach(recentTurns, id: \.self) { turn in
                        Text(promptLabel(turn)).tag(turn["id"]?.string)
                    }
                }
                .disabled(busy)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(threads, id: \.self) { summary in
                            if let id = summary["id"]?.string {
                                Button(label(summary)) {
                                    threadInput = id
                                    perform { try await preview() }
                                }
                                .buttonStyle(.link)
                                .lineLimit(1)
                                .disabled(busy)
                            }
                        }
                        if cursor != nil { Button("Load More") { perform { try await loadThreads() } }.disabled(busy) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 220)
            }
            HStack {
                Text(directory?.path ?? "Choose a working directory for Auth")
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Choose Folder…") {
                    let picker = NSOpenPanel()
                    picker.canChooseDirectories = true
                    picker.canChooseFiles = false
                    picker.directoryURL = directory
                    if picker.runModal() == .OK { directory = picker.url }
                }.disabled(busy)
            }
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Use Transcript…") { chooseTranscript() }
                    .disabled(busy || directory == nil)
                Button("Cancel", role: .cancel) { dismiss() }.disabled(busy)
                Button("Continue in Auth") {
                    guard let previewedId, let anchor, let directory else { return }
                    perform {
                        let id = try await controller.importCodexChat(threadId: previewedId, turnId: anchor,
                                                                       title: title, directory: directory)
                        session.selectCanvas(id)
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(busy || anchor == nil || directory == nil || normalizedInput != previewedId)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            directory = session.activeCanvas?.workspacePath.map { URL(fileURLWithPath: $0, isDirectory: true) }
            perform { try await loadThreads() }
        }
    }

    private var normalizedInput: String {
        let input = threadInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: input), url.scheme == "codex", url.host == "threads" { return url.lastPathComponent }
        return input
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await operation() } catch { self.error = AgentManager.short(error) }
        }
    }

    private func chooseTranscript() {
        guard let directory else { return }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        picker.canChooseFiles = true
        guard picker.runModal() == .OK, let file = picker.url else { return }
        perform {
            let text = try await Task.detached(priority: .userInitiated) {
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                let limit = 1024 * 1024
                let data = try handle.read(upToCount: limit + 1) ?? Data()
                guard data.count <= limit, let text = String(data: data, encoding: .utf8),
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw ACPError.invalidResponse("Choose a UTF-8 transcript up to 1 MB.")
                }
                return text
            }.value
            let id = controller.importCodexTranscript(text, title: file.deletingPathExtension().lastPathComponent, directory: directory)
            session.selectCanvas(id)
            dismiss()
        }
    }

    private func loadThreads() async throws {
        let page = try await controller.agents.codexThreadPage(cursor: cursor)
        threads.append(contentsOf: page["data"]?.array ?? [])
        cursor = page["nextCursor"]?.string
    }

    private func preview() async throws {
        let id = normalizedInput
        let history = try await controller.agents.codexHistory(threadId: id)
        let turns = (history["turns"]?.array ?? []).filter { $0["status"]?.string == "completed" && $0["id"]?.string != nil }
        guard !turns.isEmpty else { throw ACPError.invalidResponse("This local Codex chat has no available completed turns.") }
        previewedId = id
        title = label(history["thread"] ?? .null)
        recentTurns = turns
        anchor = history["newestFirst"]?.bool == true ? turns.first?["id"]?.string : turns.last?["id"]?.string
    }

    private func label(_ thread: JSONValue) -> String {
        let value = thread["name"]?.string ?? thread["preview"]?.string ?? "Codex chat"
        return value.isEmpty ? "Codex chat" : String(value.prefix(120))
    }

    private func promptLabel(_ turn: JSONValue) -> String {
        let text = CodexProtocol.importedPrompt(turn)
        return text.isEmpty ? "Completed turn \(turn["id"]?.string ?? "")" : String(text.prefix(100))
    }
}

extension WorkspaceController {
    func importCodexTranscript(_ text: String, title: String, directory: URL) -> UUID {
        var block = BlockNode(position: .zero, agent: .codex, promptText: "Imported transcript")
        block.responseMarkdown = text
        block.status = .completed
        block.isImportedCodexHistory = true
        return createImportedCodexCanvas(title: title, cwd: directory.standardizedFileURL.path, source: nil, blocks: [block])
    }

    func importCodexChat(threadId: String, turnId: String, title: String, directory: URL) async throws -> UUID {
        let cwd = CodexProtocol.workspace(directory.path).path
        let turns = try await agents.readDesktopCodexHistory(threadId: threadId, through: turnId)
        let cards = await Task.detached(priority: .userInitiated) {
            CodexProtocol.importedBlocks(turns: turns, cwd: cwd)
        }.value
        guard !cards.isEmpty, cards.last?.codexTurnId == turnId else {
            throw ACPError.invalidResponse("Codex did not return the selected history. No canvas was imported.")
        }
        return createImportedCodexCanvas(title: title, cwd: cwd, source: threadId, blocks: cards)
    }

    private func createImportedCodexCanvas(title: String, cwd: String, source: String?, blocks: [BlockNode]) -> UUID {
        let id = createCanvasDocument(title: title)
        mutateCanvas(id) { doc in
            doc.workspacePath = cwd
            doc.defaultAgent = .codex
            doc.codexSourceThreadId = source
            doc.blocks = blocks
        }
        saveNow(id)
        return id
    }
}
