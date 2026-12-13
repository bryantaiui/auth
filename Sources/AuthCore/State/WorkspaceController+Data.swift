import AppKit
import Foundation

/// Data panel attachments (V2 §5.5). Paths are only ever referenced; contents are never loaded into RAM.
extension WorkspaceController {
    static let uploadWarningBytes: Int64 = 500 * 1024 * 1024

    /// Adds linked references (zero copy) and sniffs each in the background.
    @discardableResult
    func addDataItems(_ urls: [URL], to canvasId: UUID, storage: DataStorageKind = .linkedReference) -> [UUID] {
        ensureLoaded(canvasId)
        guard documents[canvasId] != nil else { return [] }
        var added: [UUID] = []
        var items: [CanvasDataItem] = []
        let existing = Set(documents[canvasId]?.dataItems.map(\.path) ?? [])
        for url in urls {
            let path = url.standardizedFileURL.path
            guard !existing.contains(path), !items.contains(where: { $0.path == path }) else { continue }
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
            let size = exists && !isDir.boolValue
                ? ((try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? 0) : 0
            let item = CanvasDataItem(displayName: url.lastPathComponent, path: path, isDirectory: isDir.boolValue,
                                      byteSize: size, storageKind: storage)
            items.append(item)
            added.append(item.id)
        }
        guard !items.isEmpty else { return [] }
        mutateCanvas(canvasId) { $0.dataItems.append(contentsOf: items) }
        saveNow(canvasId)
        for item in items { refreshDataSummary(item.id, canvasId: canvasId) }
        return added
    }

    /// Copies files into `Data/<canvasId>/` (managed copy), then attaches them.
    func uploadDataFiles(_ urls: [URL], to canvasId: UUID) {
        let dir = store.dataDirectory(for: canvasId)
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var copied: [URL] = []
        for url in urls {
            var dest = dir.appendingPathComponent(url.lastPathComponent)
            var n = 2
            while fm.fileExists(atPath: dest.path) {
                let base = url.deletingPathExtension().lastPathComponent
                let ext = url.pathExtension
                dest = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
                n += 1
            }
            do {
                try fm.copyItem(at: url, to: dest)
                copied.append(dest)
            } catch {
                showToast("Couldn't copy \(url.lastPathComponent): \(error.localizedDescription)", isError: true)
            }
        }
        if !copied.isEmpty {
            addDataItems(copied, to: canvasId, storage: .managedCopy)
            showToast("Uploaded \(copied.count) item\(copied.count == 1 ? "" : "s") to Data")
        }
    }

    /// Background-copy variant used by the UI so copying multi-hundred-MB datasets never blocks the main thread.
    func uploadDataFilesAsync(_ urls: [URL], to canvasId: UUID) {
        let dir = store.dataDirectory(for: canvasId)
        ioQueue.async { [weak self] in
            let fm = FileManager.default
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var copied: [URL] = []
            var firstError: String?
            for url in urls {
                var dest = dir.appendingPathComponent(url.lastPathComponent)
                var n = 2
                while fm.fileExists(atPath: dest.path) {
                    let base = url.deletingPathExtension().lastPathComponent
                    let ext = url.pathExtension
                    dest = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
                    n += 1
                }
                do {
                    try fm.copyItem(at: url, to: dest)
                    copied.append(dest)
                } catch {
                    if firstError == nil { firstError = "Couldn't copy \(url.lastPathComponent): \(error.localizedDescription)" }
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let firstError { self.showToast(firstError, isError: true) }
                    if !copied.isEmpty {
                        self.addDataItems(copied, to: canvasId, storage: .managedCopy)
                        self.showToast("Uploaded \(copied.count) item\(copied.count == 1 ? "" : "s") to Data")
                    }
                }
            }
        }
    }

    /// Total size of the given files (folders count as zero) — used for the >500 MB upload warning.
    nonisolated static func totalFileSize(_ urls: [URL]) -> Int64 {
        urls.reduce(0) { sum, u in
            sum + ((try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? NSNumber)?.int64Value ?? 0)
        }
    }

    func refreshDataSummary(_ itemId: UUID, canvasId: UUID) {
        guard let item = documents[canvasId]?.dataItems.first(where: { $0.id == itemId }) else { return }
        DataMetadataSniffer.sniffAsync(path: item.path) { [weak self] r in
            MainActor.assumeIsolated {
                guard let self, self.documents[canvasId]?.dataItems.contains(where: { $0.id == itemId }) == true else { return }
                self.mutateCanvas(canvasId, touch: false) { doc in
                    guard let i = doc.dataItems.firstIndex(where: { $0.id == itemId }) else { return }
                    doc.dataItems[i].schemaSummary = r.summary
                    doc.dataItems[i].isDirectory = r.isDirectory
                    if !r.isDirectory { doc.dataItems[i].byteSize = r.byteSize }
                }
                self.scheduleSave(canvasId)
            }
        }
    }

    func setDataItemIncluded(_ itemId: UUID, canvasId: UUID, _ included: Bool) {
        mutateCanvas(canvasId, touch: false) { doc in
            guard let i = doc.dataItems.firstIndex(where: { $0.id == itemId }) else { return }
            doc.dataItems[i].includeInContext = included
        }
        scheduleSave(canvasId)
    }

    /// Removes the attachment. Linked originals are never touched; managed copies inside Auth's Data dir are deleted.
    func removeDataItem(_ itemId: UUID, canvasId: UUID) {
        guard let item = documents[canvasId]?.dataItems.first(where: { $0.id == itemId }) else { return }
        mutateCanvas(canvasId) { $0.dataItems.removeAll { $0.id == itemId } }
        saveNow(canvasId)
        if item.storageKind == .managedCopy {
            let root = store.dataDirectory(for: canvasId).standardizedFileURL.path + "/"
            let path = URL(fileURLWithPath: item.path).standardizedFileURL.path
            if path.hasPrefix(root) { try? FileManager.default.removeItem(atPath: path) }
        }
    }

    /// Folder where agents write outputs for this canvas (workspace or scratch).
    func outputDirectory(for canvasId: UUID) -> URL {
        if let ws = documents[canvasId]?.workspacePath { return URL(fileURLWithPath: ws, isDirectory: true) }
        return store.scratchDirectory(for: canvasId)
    }
}
