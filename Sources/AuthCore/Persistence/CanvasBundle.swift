import AppKit
import UniformTypeIdentifiers

struct CanvasBundle: Codable, Sendable {
    struct Attachment: Codable, Sendable {
        var id: UUID
        var name: String
        var bytes: Data
    }

    var version = 1
    var canvas: CanvasDocument
    var attachments: [Attachment]
    static let maxBytes = 64 * 1024 * 1024

    static func read(_ url: URL) throws -> Self {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes else { throw CocoaError(.fileReadTooLarge) }
        let bundle = try CanvasStore.makeDecoder().decode(Self.self, from: data)
        guard bundle.version == 1, Set(bundle.canvas.blocks.map(\.id)).count == bundle.canvas.blocks.count,
              Set(bundle.attachments.map(\.id)).count == bundle.attachments.count,
              bundle.attachments.reduce(0, { $0 + $1.bytes.count }) <= maxBytes / 2 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return bundle
    }

    static func managedAttachments(in doc: CanvasDocument) -> [CanvasDataItem] {
        doc.dataItems.filter { $0.storageKind == .managedCopy && !$0.isDirectory }
    }

    static func save(_ doc: CanvasDocument, attachmentIds: Set<UUID>, to url: URL) throws {
        var included: [Attachment] = []
        if !attachmentIds.isEmpty {
            var remaining = maxBytes / 2
            for item in managedAttachments(in: doc) where attachmentIds.contains(item.id) {
                let file = URL(fileURLWithPath: item.path)
                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values.isRegularFile == true, let size = values.fileSize, size <= remaining else {
                    throw CocoaError(.fileReadTooLarge)
                }
                let reader = try FileHandle(forReadingFrom: file)
                defer { try? reader.close() }
                let bytes = try reader.read(upToCount: remaining + 1) ?? Data()
                guard bytes.count <= remaining else { throw CocoaError(.fileReadTooLarge) }
                remaining -= bytes.count
                included.append(Attachment(id: item.id, name: item.displayName, bytes: bytes))
            }
        }
        var copy = doc
        copy.workspacePath = nil
        copy.dataItems = copy.dataItems.filter { item in included.contains { $0.id == item.id } }
        copy.dataItems = copy.dataItems.map { var item = $0; item.path = ""; return item }
        detach(&copy)
        let data = try CanvasStore.makeEncoder().encode(CanvasBundle(canvas: copy, attachments: included))
        guard data.count <= maxBytes else { throw CocoaError(.fileReadTooLarge) }
        try data.write(to: url, options: .atomic)
    }

    static func detach(_ doc: inout CanvasDocument) {
        doc.workspacePath = nil
        doc.codexWorkspaceWrite = nil
        doc.codexSourceThreadId = nil
        doc.sessionSnapshots = nil
        for i in doc.blocks.indices {
            doc.blocks[i].acpSessionId = nil
            doc.blocks[i].sessionCwd = nil
            doc.blocks[i].reviewRun = nil
            doc.blocks[i].reviewSourceId = nil
            doc.blocks[i].codexTurnId = nil
            doc.blocks[i].ownsSessionTip = false
            doc.blocks[i].worktreePath = nil
            doc.blocks[i].worktreeBranch = nil
            doc.blocks[i].variantGroupId = nil
            doc.blocks[i].checkpointBeforeRef = nil
            doc.blocks[i].checkpointAfterRef = nil
            if doc.blocks[i].status.isActive { doc.blocks[i].status = .cancelled }
            if var revisions = doc.blocks[i].revisions {
                for j in revisions.indices {
                    revisions[j].codexThreadId = nil
                    revisions[j].codexTurnId = nil
                    if revisions[j].status.isActive { revisions[j].status = .cancelled }
                }
                doc.blocks[i].revisions = revisions
            }
        }
    }

    func materialize(in store: CanvasStore) throws -> CanvasDocument {
        var doc = canvas
        Self.detach(&doc)
        doc.id = UUID()
        doc.isArchived = false
        doc.isPinned = false
        doc.permissionPolicy = .requestReview
        let ids = Dictionary(uniqueKeysWithValues: doc.blocks.map { ($0.id, UUID()) })
        for i in doc.blocks.indices {
            doc.blocks[i].id = ids[doc.blocks[i].id]!
            doc.blocks[i].parentId = doc.blocks[i].parentId.flatMap { ids[$0] }
            doc.blocks[i].focusedBlockIds = doc.blocks[i].focusedBlockIds?.compactMap { ids[$0] }
            doc.blocks[i].mergeSourceIds = doc.blocks[i].mergeSourceIds?.compactMap { ids[$0] }
        }
        let parentById = Dictionary(uniqueKeysWithValues: doc.blocks.map { ($0.id, $0.parentId) })
        var checked = Set<UUID>()
        for block in doc.blocks {
            var trail = Set<UUID>()
            var cursor: UUID? = block.id
            while let current = cursor, !checked.contains(current) {
                guard trail.insert(current).inserted else { throw CocoaError(.fileReadCorruptFile) }
                cursor = parentById[current] ?? nil
            }
            checked.formUnion(trail)
        }
        doc.connectors = doc.connectors.compactMap { conn in
            guard let from = ids[conn.fromBlockId], let to = ids[conn.toBlockId] else { return nil }
            var copy = conn
            copy.id = UUID()
            copy.fromBlockId = from
            copy.toBlockId = to
            return copy
        }
        if var extras = doc.extras {
            for i in extras.focuses.indices { extras.focuses[i].blockIds = extras.focuses[i].blockIds.compactMap { ids[$0] } }
            for i in extras.frames.indices { extras.frames[i].blockIds = extras.frames[i].blockIds.compactMap { ids[$0] } }
            extras.bookmarks = Set(extras.bookmarks.compactMap { ids[$0] })
            doc.extras = extras
        }
        let dir = store.dataDirectory(for: doc.id)
        doc.dataItems = []
        do {
            if !attachments.isEmpty { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
            for file in attachments {
                let base = URL(fileURLWithPath: file.name).lastPathComponent
                let name = base.isEmpty || base == "." || base == ".." ? "Attachment" : base
                let dest = dir.appendingPathComponent(file.id.uuidString + "-" + String(name.prefix(100)))
                try file.bytes.write(to: dest, options: .atomic)
                doc.dataItems.append(CanvasDataItem(displayName: name, path: dest.path, byteSize: Int64(file.bytes.count), storageKind: .managedCopy))
            }
            try store.saveCanvas(doc)
        } catch {
            if !attachments.isEmpty { try? FileManager.default.removeItem(at: dir) }
            throw error
        }
        return doc
    }
}

extension WindowSession {
    func exportCanvasBundle() {
        guard let doc = activeCanvas else { return }
        let picker = NSSavePanel()
        picker.allowedContentTypes = [.json]
        picker.nameFieldStringValue = doc.title + ".authcanvas.json"
        let choices = CanvasBundle.managedAttachments(in: doc).map { file in
            (file.id, NSButton(checkboxWithTitle: file.displayName, target: nil, action: nil))
        }
        if !choices.isEmpty {
            let label = NSTextField(labelWithString: "Include managed files (up to 32 MB total)")
            let stack = NSStackView(views: [label] + choices.map { $0.1 })
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 5
            stack.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 370, height: min(155, 35 + 22 * choices.count)))
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = true
            stack.setFrameSize(stack.fittingSize)
            scroll.documentView = stack
            picker.accessoryView = scroll
        }
        guard picker.runModal() == .OK, let url = picker.url else { return }
        let included = Set(choices.compactMap { $0.1.state == .on ? $0.0 : nil })
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { try CanvasBundle.save(doc, attachmentIds: included, to: url) }.value
                controller.showToast("Canvas bundle exported")
            } catch { controller.showToast(error.localizedDescription, isError: true) }
        }
    }

    func importCanvasBundle() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.json]
        guard picker.runModal() == .OK, let url = picker.url else { return }
        let store = controller.store
        Task {
            do {
                let doc = try await Task.detached(priority: .userInitiated) {
                    try CanvasBundle.read(url).materialize(in: store)
                }.value
                controller.documents[doc.id] = doc
                controller.summaries.insert(doc.summary, at: 0)
                controller.saveNow(doc.id)
                selectCanvas(doc.id)
                controller.showToast("Canvas imported. Attach its workspace folder to continue.")
            } catch { controller.showToast(error.localizedDescription, isError: true) }
        }
    }
}
