import AppKit
import SwiftUI

struct SelectedFocusView: View {
    @EnvironmentObject private var controller: WorkspaceController
    @EnvironmentObject private var session: WindowSession
    @Environment(\.dismiss) private var dismiss
    let group: CanvasGroup
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Name this focus", text: $name).frame(maxWidth: 260)
                Button("Save Focus") {
                    guard let id = session.activeCanvasId else { return }
                    let saved = CanvasGroup(id: group.id, title: name.trimmingCharacters(in: .whitespacesAndNewlines), blockIds: group.blockIds)
                    controller.editCanvasExtras(id) { extras in
                        extras.focuses.removeAll { $0.id == saved.id }
                        extras.focuses.append(saved)
                    }
                }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    if let doc = session.activeCanvas {
                        ForEach(group.blockIds, id: \.self) { id in
                            if let block = doc.block(id) {
                                FocusColumn(block: block, workspace: doc.workspacePath, buffer: controller.streamingStore.buffer(for: id))
                            }
                        }
                    }
                }
                .padding(.bottom, 10)
            }
        }
        .padding(18)
        .frame(idealWidth: 1050, idealHeight: 620)
        .onAppear { name = group.title }
    }
}

private struct FocusColumn: View {
    let block: BlockNode
    let workspace: String?
    let buffer: StreamingBlockBuffer?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    AgentIconView(provider: block.agent)
                    Text(block.agent.displayName).font(.headline)
                    Spacer()
                    StatusIndicator(status: block.status)
                }
                Text(block.promptText).font(.headline).textSelection(.enabled)
                if block.status.isActive, let buffer {
                    FocusStreamingResponse(buffer: buffer, workspace: workspace)
                } else {
                    MarkdownContentView(markdown: block.responseMarkdown, workspace: workspace)
                }
                if let error = block.errorMessage { Text(error).foregroundStyle(Theme.danger) }
            }
            .padding(13)
            .frame(width: 480, alignment: .leading)
        }
        .background(Theme.pageBackground)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

private struct FocusStreamingResponse: View {
    @ObservedObject var buffer: StreamingBlockBuffer
    var workspace: String?
    var body: some View {
        MarkdownContentView(markdown: buffer.responseMarkdown, workspace: workspace, isStreaming: true)
    }
}

struct AgentInboxView: View {
    @EnvironmentObject private var controller: WorkspaceController
    @EnvironmentObject private var session: WindowSession
    @State private var entries: [InboxEntry] = []
    @State private var loading = true

    var body: some View {
        Group {
            if loading {
                ProgressView()
            } else if entries.isEmpty {
                ContentUnavailableView("Inbox is empty", systemImage: "tray")
            } else {
                List {
                    ForEach(InboxEntry.State.allCases, id: \.self) { state in
                        let matching = entries.filter { $0.state == state }
                        if !matching.isEmpty {
                            Section(state.rawValue) {
                                ForEach(matching) { entry in
                                    Button {
                                        session.openInboxEntry(entry)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(WorkspaceController.title(from: entry.block.promptText)).lineLimit(2)
                                            Text("\(entry.canvasTitle) · \(entry.block.agent.displayName)")
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                    }.buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            RemoteApprovalsControl(mailbox: controller.remoteApprovals).padding(9).background(Theme.sidebarBackground)
        }
        .task(id: RefreshKey(summaries: controller.summaries, requests: controller.pendingPermissions.map(\.id))) {
            let next = await controller.loadInbox()
            guard !Task.isCancelled else { return }
            entries = next
            loading = false
        }
    }

    private struct RefreshKey: Equatable {
        let summaries: [CanvasSummary]
        let requests: [UUID]
    }
}

struct CanvasLibraryView: View {
    @EnvironmentObject private var controller: WorkspaceController
    @EnvironmentObject private var session: WindowSession
    @State private var title = ""
    @State private var note: CanvasNote?

    var body: some View {
        if let doc = session.activeCanvas {
            let extras = doc.extras ?? CanvasExtras()
            List {
                Section("Notes") {
                    Button("New Note") { note = CanvasNote(title: "", markdown: "") }
                    ForEach(extras.notes) { item in
                        Button(item.title) { note = item }
                            .contextMenu { Button("Delete Note", role: .destructive) {
                                controller.editCanvasExtras(doc.id) { $0.notes.removeAll { $0.id == item.id } }
                            } }
                    }
                }
                Section("Frames") {
                    TextField("Frame name", text: $title)
                    Button("Frame Selected Cards") {
                        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        let selected = doc.blocks.filter { session.selectedBlockIds.contains($0.id) }.map(\.id)
                        guard !selected.isEmpty, !name.isEmpty else { return }
                        controller.editCanvasExtras(doc.id) { $0.frames.append(CanvasGroup(title: name, blockIds: selected)) }
                        title = ""
                    }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || session.selectedBlockIds.isEmpty)
                    ForEach(extras.frames) { frame in
                        Button(frame.title) {
                            let ids = frame.blockIds.filter { doc.block($0) != nil }
                            if let first = ids.first { session.locate(first) }
                            session.selectMultiple(Set(ids), additive: false)
                        }.contextMenu { Button("Remove Frame", role: .destructive) {
                            controller.editCanvasExtras(doc.id) { $0.frames.removeAll { $0.id == frame.id } }
                        } }
                    }
                }
                Section("Saved Focuses") {
                    ForEach(extras.focuses) { focus in
                        Button(focus.title) { session.focusGroup = focus }
                            .contextMenu { Button("Remove Focus", role: .destructive) {
                                controller.editCanvasExtras(doc.id) { $0.focuses.removeAll { $0.id == focus.id } }
                            } }
                    }
                }
                Section("Bookmarks") {
                    ForEach(doc.blocks.filter { extras.bookmarks.contains($0.id) }) { block in
                        Button(WorkspaceController.title(from: block.promptText)) { session.enterPage(block.id) }
                    }
                }
            }
            .sheet(item: $note) { item in
                CanvasNoteEditor(note: item) { updated in
                    controller.editCanvasExtras(doc.id) { extras in
                        if let index = extras.notes.firstIndex(where: { $0.id == updated.id }) { extras.notes[index] = updated }
                        else { extras.notes.append(updated) }
                    }
                    note = nil
                } attach: { item in
                    session.pendingCitations.append(CitedExcerptChip(sourceTitle: item.title, excerpt: String(item.markdown.prefix(12_000))))
                    note = nil
                    session.focusComposer()
                }
            }
        } else {
            ContentUnavailableView("Open a canvas", systemImage: "square.stack")
        }
    }
}

private struct CanvasNoteEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var note: CanvasNote
    @State private var preview = false
    let save: (CanvasNote) -> Void
    let attach: (CanvasNote) -> Void

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                TextField("Title", text: $note.title)
                Toggle("Preview", isOn: $preview).toggleStyle(.button)
            }
            if preview {
                ScrollView { MarkdownContentView(markdown: note.markdown) }.frame(maxWidth: .infinity)
            } else {
                TextEditor(text: $note.markdown).font(.system(.body, design: .monospaced))
            }
            HStack {
                Button("Attach to Prompt") { attach(note) }.disabled(note.markdown.isEmpty)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    note.title = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    save(note)
                }.keyboardShortcut(.defaultAction)
                 .disabled(note.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560, height: 430)
    }
}

struct CanvasFrameOverlays: View, Equatable {
    let frames: [CanvasGroup]
    let blocks: [BlockNode]
    let heights: [UUID: CGFloat]

    var body: some View {
        ForEach(frames) { frame in
            let ids = Set(frame.blockIds)
            if let bounds = TreeLayoutEngine.boundingRect(blocks.filter { ids.contains($0.id) }, heights: heights) {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Theme.accent.opacity(0.04))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.accent.opacity(0.24)))
                    .overlay(alignment: .topLeading) {
                        Text(frame.title).font(.caption).lineLimit(1)
                            .foregroundStyle(Theme.textSecondary).padding(.horizontal, 8).padding(.top, 5)
                    }
                    .frame(width: bounds.width + 24, height: bounds.height + 40)
                    .offset(x: bounds.minX - 12, y: bounds.minY - 28)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct AgentComparisonSettings: View {
    @EnvironmentObject private var controller: WorkspaceController
    @EnvironmentObject private var agents: AgentManager
    @Environment(\.dismiss) private var dismiss
    @State private var pair = AgentComparison(left: AgentRunChoice(provider: .antigravity), right: AgentRunChoice(provider: .claude))

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Configure Ask Both").font(.headline)
            HStack(alignment: .top, spacing: 20) {
                fields("First variant", $pair.left)
                fields("Second variant", $pair.right)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    controller.updatePreferences { $0.comparison = pair }
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 530)
        .onAppear { pair = controller.configuredComparison }
    }

    private func fields(_ title: String, _ choice: Binding<AgentRunChoice>) -> some View {
        let provider = choice.wrappedValue.provider
        let catalog = agents.catalog(provider)
        let resolvedModel = choice.wrappedValue.model ?? controller.defaultModel(for: provider)
        return VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.subheadline.weight(.semibold))
            Picker("Provider", selection: choice.provider) {
                ForEach(AgentProvider.allCases) { Text($0.displayName).tag($0) }
            }.onChange(of: provider) { _, _ in
                choice.model.wrappedValue = nil
                choice.effort.wrappedValue = nil
            }
            Picker("Model", selection: choice.model) {
                Text("Provider default").tag(nil as String?)
                ForEach(catalog.modelOption?.options ?? []) { Text($0.name).tag(Optional($0.value)) }
            }.onChange(of: choice.wrappedValue.model) { _, _ in choice.effort.wrappedValue = nil }
            Picker("Effort", selection: choice.effort) {
                Text("Provider default").tag(nil as String?)
                ForEach(catalog.effortOption(for: resolvedModel)?.options ?? []) { Text($0.name).tag(Optional($0.value)) }
            }
            Button("Refresh Models") { agents.ensureCatalog(provider) }
        }.frame(maxWidth: .infinity)
    }
}
