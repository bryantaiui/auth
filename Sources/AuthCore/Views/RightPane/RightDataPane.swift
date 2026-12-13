import AppKit
import SwiftUI

/// Kaggle-style Data tool: Input (linked/uploaded files), Output (agent files) and Table of contents.
struct RightDataPane: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    @State private var inputOpen = true
    @State private var outputOpen = true
    @State private var tocOpen = true
    @State private var knowledgeOpen = true
    @State private var outputs: [OutputFile] = []
    @State private var knowledgeItems: [ProjectKnowledgeItem] = []
    @State private var tocEntries: [TableOfContents.Entry] = []
    @State private var dropTargeted = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let doc = session.activeCanvas {
                    inputSection(doc)
                    outputSection(doc)
                    tocSection(doc)
                    knowledgeSection(doc)
                }
            }
            .padding(12)
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            session.attachDroppedFiles(files)
            return true
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .onAppear {
            refreshOutputs()
            refreshKnowledge()
            refreshTOC()
        }
        .onChange(of: session.activeCanvasId) { _, _ in
            refreshOutputs()
            refreshKnowledge()
            refreshTOC()
        }
        .onChange(of: session.activeCanvas?.updatedAt) { _, _ in
            refreshTOC()
        }
    }

    // MARK: Input

    private func inputSection(_ doc: CanvasDocument) -> some View {
        HubSection(title: "Input", count: doc.dataItems.count, isOpen: $inputOpen) {
            HStack(spacing: 8) {
                pillButton("+ Add Input", help: "Link files or folders in place (no copy)") { session.addDataInputs() }
                pillButton("↑ Upload", help: "Copy files into Auth's Data folder for this canvas") { session.uploadDataFiles() }
                Spacer()
            }
            .padding(.vertical, 4)
            if doc.dataItems.isEmpty {
                Text("Drop files here, or add datasets and folders. Agents get their exact paths and a short schema summary.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4).padding(.vertical, 6)
            }
            ForEach(doc.dataItems) { item in
                DataItemRow(item: item, canvasId: doc.id)
            }
        }
    }

    private func pillButton(_ title: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Capsule().fill(Theme.subtleFill))
                .overlay(Capsule().strokeBorder(Theme.hairline))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: Output

    private func outputSection(_ doc: CanvasDocument) -> some View {
        let dir = controller.outputDirectory(for: doc.id)
        let touched = Set(doc.blocks.flatMap(\.touchedFiles).map { URL(fileURLWithPath: $0).lastPathComponent })
        return HubSection(title: "Output", count: outputs.count, isOpen: $outputOpen) {
            HStack(spacing: 6) {
                Image(systemName: "folder").font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                Text((dir.path as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                    .lineLimit(1).truncationMode(.head)
                Spacer()
                Button(action: refreshOutputs) {
                    Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textSecondary)
                .help("Refresh")
            }
            .padding(.horizontal, 4).padding(.vertical, 2)
            if outputs.isEmpty { HubEmptyRow(text: "No files yet") }
            ForEach(outputs.prefix(100)) { f in
                OutputRow(file: f, highlighted: touched.contains(f.name), canvasId: doc.id)
            }
        }
    }

    private func refreshOutputs() {
        guard let id = session.activeCanvasId else { outputs = []; return }
        OutputFile.list(controller.outputDirectory(for: id)) { outputs = $0 }
    }

    // MARK: Table of contents

    private func tocSection(_ doc: CanvasDocument) -> some View {
        let entries = tocEntries
        return HubSection(title: "Table of contents", count: entries.count, isOpen: $tocOpen) {
            if entries.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "list.bullet.rectangle").font(.system(size: 22, weight: .light)).foregroundStyle(Theme.textTertiary)
                    Text("No sections yet — start prompting on the canvas")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.textTertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
            }
            ForEach(entries) { e in
                Button { session.locate(e.blockId) } label: {
                    HStack(spacing: 6) {
                        if e.level == 0 {
                            Image(systemName: "rectangle.on.rectangle").font(.system(size: 10)).foregroundStyle(Theme.textTertiary)
                        }
                        Text(e.title)
                            .font(.system(size: e.level == 0 ? 12.5 : 12, weight: e.level == 0 ? .semibold : .regular))
                            .foregroundStyle(e.level == 0 ? Theme.textPrimary : Theme.textSecondary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.leading, CGFloat(4 + e.level * 14)).padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Card titles + their Markdown `#` / `##` headings, in tree order.
enum TableOfContents {
    struct Entry: Identifiable, Equatable {
        let id: String
        let blockId: UUID
        let title: String
        let level: Int
    }

    static func entries(for doc: CanvasDocument) -> [Entry] {
        var out: [Entry] = []
        let ordered = doc.blocks.sorted { $0.createdAt < $1.createdAt }
        for b in ordered {
            out.append(Entry(id: b.id.uuidString, blockId: b.id, title: WorkspaceController.title(from: b.promptText), level: 0))
            for (i, h) in headings(in: b.responseMarkdown).enumerated() {
                out.append(Entry(id: "\(b.id.uuidString)-\(i)", blockId: b.id, title: h.title, level: h.level))
            }
        }
        return out
    }

    static func headings(in markdown: String) -> [(title: String, level: Int)] {
        var result: [(String, Int)] = []
        var inFence = false
        for raw in markdown.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") { inFence.toggle(); continue }
            guard !inFence else { continue }
            if line.hasPrefix("## ") {
                result.append((String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces), 2))
            } else if line.hasPrefix("# ") {
                result.append((String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces), 1))
            }
            if result.count >= 40 { break }
        }
        return result
    }
}

struct DataItemRow: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    let item: CanvasDataItem
    let canvasId: UUID
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: DataMetadataSniffer.icon(for: item))
                .font(.system(size: 13))
                .foregroundStyle(item.includeInContext ? Theme.accent : Theme.textTertiary)
                .frame(width: 18)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.displayName).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Text(item.isDirectory ? "Folder" : DataMetadataSniffer.format(item.byteSize))
                        .font(.system(size: 10.5)).foregroundStyle(Theme.textTertiary)
                    if item.storageKind == .managedCopy {
                        Text("copy").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Theme.textTertiary)
                            .padding(.horizontal, 4).background(Capsule().fill(Theme.subtleFill))
                    }
                }
                if let summary = item.schemaSummary?.split(separator: "\n").first {
                    Text(String(summary)).font(.system(size: 11)).foregroundStyle(Theme.textTertiary).lineLimit(1)
                } else {
                    Text("Reading…").font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                }
            }
            Spacer(minLength: 4)
            if hovering {
                HStack(spacing: 2) {
                    icon(item.includeInContext ? "eye" : "eye.slash", item.includeInContext ? "Included in AI context" : "Hidden from AI context") {
                        controller.setDataItemIncluded(item.id, canvasId: canvasId, !item.includeInContext)
                    }
                    icon("doc.viewfinder", "Open") { NSWorkspace.shared.open(URL(fileURLWithPath: item.path)) }
                    icon("doc.on.doc", "Copy Path") { session.copyToPasteboard(item.path, toast: "Path copied") }
                    icon("folder", "Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
                    }
                    icon("trash", item.storageKind == .managedCopy ? "Remove (deletes Auth's copy)" : "Remove link (original untouched)") {
                        controller.removeDataItem(item.id, canvasId: canvasId)
                    }
                }
            } else if !item.includeInContext {
                Image(systemName: "eye.slash").font(.system(size: 10.5)).foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? Theme.popoverHover : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(item.path + (item.schemaSummary.map { "\n" + $0 } ?? ""))
    }

    private func icon(_ name: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 11)).frame(width: 22, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.textSecondary)
        .help(help)
    }
}

struct OutputRow: View {
    private static let relativeFormatter = RelativeDateTimeFormatter()

    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    let file: OutputFile
    let highlighted: Bool
    let canvasId: UUID
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: file.isDirectory ? "folder" : "doc")
                .font(.system(size: 11.5))
                .foregroundStyle(highlighted ? Theme.accent : Theme.textTertiary)
                .frame(width: 18)
            Text(file.name).font(.system(size: 12.5)).foregroundStyle(Theme.textPrimary).lineLimit(1)
            Spacer(minLength: 4)
            Text(Self.relativeFormatter.localizedString(for: file.modified, relativeTo: Date()))
                .font(.system(size: 10.5)).foregroundStyle(Theme.textTertiary).lineLimit(1)
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Theme.popoverHover : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { NSWorkspace.shared.open(file.url) }
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(file.url) }
            Button("Copy Path") { session.copyToPasteboard(file.url.path, toast: "Path copied") }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
            Button("Move to Input") { controller.addDataItems([file.url], to: canvasId) }
        }
    }
}

extension RightDataPane {
    private func knowledgeSection(_ doc: CanvasDocument) -> some View {
        let enabled = Set(doc.enabledKnowledgeIds)
        return HubSection(title: "Knowledge & Rules", count: knowledgeItems.count, isOpen: $knowledgeOpen) {
            if knowledgeItems.isEmpty {
                Text("No .cursorrules, skills, or “Always/Never/Prefer” lessons found for this canvas.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 4).padding(.vertical, 6)
            } else {
                ForEach(knowledgeItems) { item in
                    HStack(spacing: 8) {
                        Image(systemName: item.kind.icon)
                            .font(.system(size: 11.5))
                            .foregroundStyle(enabled.contains(item.id) ? Theme.accent : Theme.textTertiary)
                            .frame(width: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.textPrimary)
                                .lineLimit(1)
                            Text(item.kind.label)
                                .font(.system(size: 10))
                                .foregroundStyle(Theme.textTertiary)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { enabled.contains(item.id) },
                            set: { _ in controller.toggleKnowledgeItem(item.id, in: doc.id) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                    }
                    .padding(.horizontal, 4).padding(.vertical, 3)
                }
            }
        }
    }

    private func refreshTOC() {
        tocEntries = session.activeCanvas.map { TableOfContents.entries(for: $0) } ?? []
    }

    private func refreshKnowledge() {
        guard let doc = session.activeCanvas else {
            knowledgeItems = []
            return
        }
        let ws = doc.workspacePath
        let blocks = doc.blocks
        Task.detached(priority: .utility) {
            let items = ProjectKnowledgeEngine.allAvailable(workspacePath: ws, blocks: blocks)
            await MainActor.run { knowledgeItems = items }
        }
    }
}
