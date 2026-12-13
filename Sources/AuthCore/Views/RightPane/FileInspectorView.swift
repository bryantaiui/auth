import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct FileInspection: Identifiable, Equatable, Sendable {
    var id = UUID()
    let path: String
    let line: Int?
    let workspace: String?

    func load() throws -> [String] {
        let parts = FileChipResolver.splitLineSuffix(path)
        let resolved: URL?
        if parts.0.hasPrefix("/") {
            resolved = URL(fileURLWithPath: parts.0)
        } else if let workspace {
            let root = URL(fileURLWithPath: workspace).resolvingSymlinksInPath()
            let candidate = root.appendingPathComponent(parts.0).standardizedFileURL.resolvingSymlinksInPath()
            resolved = WorkspaceController.isInside(candidate.path, root: root.path) ? candidate : nil
        } else {
            resolved = nil
        }
        guard let file = resolved, (try file.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        let limit = 512 * 1024
        let content = try reader.read(upToCount: limit + 1) ?? Data()
        guard content.count <= limit, !content.contains(0), let text = String(data: content, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        return text.components(separatedBy: .newlines)
    }
}

struct FileInspectorView: View {
    @EnvironmentObject private var session: WindowSession
    @State private var lines: [String] = []
    @State private var error: String?
    @State private var first: Int?
    @State private var last: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Open Text File…", action: chooseFile)
                Spacer()
                Button("Attach Lines", action: attach).disabled(first == nil || lines.isEmpty)
            }.padding(9)
            if let file = session.inspectedFile {
                Text(file.path).font(.caption).lineLimit(1).truncationMode(.middle).padding(.horizontal, 9)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(Theme.danger).padding()
            } else if !lines.isEmpty {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(lines.indices, id: \.self) { i in
                                Button {
                                    if NSEvent.modifierFlags.contains(.shift), first != nil { last = i }
                                    else { first = i; last = i }
                                } label: {
                                    HStack(alignment: .top, spacing: 8) {
                                        Text(String(i + 1)).foregroundStyle(.secondary).frame(width: 36, alignment: .trailing)
                                        Text(lines[i]).frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .font(.system(size: 11, design: .monospaced))
                                    .padding(3)
                                    .background(range?.contains(i) == true ? Theme.accent.opacity(0.15) : .clear)
                                }
                                .buttonStyle(.plain).id(i)
                            }
                        }.padding(.horizontal, 5)
                    }
                    .onChange(of: lines.count, initial: true) { _, _ in
                        if let first { scroll.scrollTo(first, anchor: .center) }
                    }
                    .onChange(of: session.inspectedFile?.id) { _, _ in
                        if let first { scroll.scrollTo(first, anchor: .center) }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .task(id: session.inspectedFile?.id) {
            first = nil
            last = nil
            lines = []
            error = nil
            guard let file = session.inspectedFile else { return }
            do {
                let loaded = try await Task.detached(priority: .userInitiated) { try file.load() }.value
                guard !Task.isCancelled else { return }
                let line = file.line ?? FileChipResolver.splitLineSuffix(file.path).1
                if let line, !loaded.isEmpty { first = min(max(0, line - 1), loaded.count - 1); last = first }
                lines = loaded
            } catch {
                if !Task.isCancelled { self.error = "Could not read this file as UTF-8 text (512 KB limit)." }
            }
        }
    }

    private var range: ClosedRange<Int>? {
        guard let first, let last else { return nil }
        return min(first, last)...max(first, last)
    }

    private func chooseFile() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.text, .sourceCode]
        if let root = session.activeCanvas?.workspacePath { picker.directoryURL = URL(fileURLWithPath: root) }
        if picker.runModal() == .OK, let file = picker.url { session.inspectFile(path: file.path) }
    }

    private func attach() {
        guard let file = session.inspectedFile, let range, lines.indices.contains(range.upperBound) else { return }
        let excerpt = String(lines[range].prefix(150).joined(separator: "\n").prefix(12_000))
        session.pendingCitations.append(CitedExcerptChip(sourceTitle: "\(file.path):\(range.lowerBound + 1)", excerpt: excerpt))
        session.focusComposer()
    }
}

private struct InspectMarkdownFileKey: EnvironmentKey {
    static let defaultValue: ((String, Int?) -> Void)? = nil
}

extension EnvironmentValues {
    var inspectMarkdownFile: ((String, Int?) -> Void)? {
        get { self[InspectMarkdownFileKey.self] }
        set { self[InspectMarkdownFileKey.self] = newValue }
    }
}
