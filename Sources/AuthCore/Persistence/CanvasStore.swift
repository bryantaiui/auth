import Foundation

/// Atomic JSON persistence rooted at `~/Library/Application Support/Auth/`.
///
/// Layout:
/// - `index.json` — `[CanvasSummary]`
/// - `canvases/<uuid>.json` — full `CanvasDocument`
/// - `Scratch/<uuid>/` — empty safe `cwd` for unbound canvases
/// - `preferences.json`
final class CanvasStore: @unchecked Sendable {
    let root: URL
    private let fm = FileManager.default
    private let ioLock = NSLock()

    static var defaultRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Auth", isDirectory: true)
    }

    init(root: URL = CanvasStore.defaultRoot) {
        self.root = root
        try? fm.createDirectory(at: canvasesDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: scratchRoot, withIntermediateDirectories: true)
    }

    var canvasesDir: URL { root.appendingPathComponent("canvases", isDirectory: true) }
    var scratchRoot: URL { root.appendingPathComponent("Scratch", isDirectory: true) }
    /// Managed copies of uploaded Data panel files (`Data/<canvasId>/`).
    var dataRoot: URL { root.appendingPathComponent("Data", isDirectory: true) }
    func dataDirectory(for id: UUID) -> URL { dataRoot.appendingPathComponent(id.uuidString, isDirectory: true) }
    var indexURL: URL { root.appendingPathComponent("index.json") }
    var preferencesURL: URL { root.appendingPathComponent("preferences.json") }
    var catalogCacheURL: URL { root.appendingPathComponent("catalog_cache.json") }
    func canvasURL(_ id: UUID) -> URL { canvasesDir.appendingPathComponent("\(id.uuidString).json") }

    // MARK: Coding

    static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }

    static func makeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// Atomic write: data is written once to a staging temp file and swapped into place.
    func atomicWrite(_ data: Data, to url: URL) throws {
        ioLock.lock(); defer { ioLock.unlock() }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try data.write(to: tmp)
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: url)
            }
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }

    // MARK: Index

    func loadIndex() -> [CanvasSummary] {
        if let data = try? Data(contentsOf: indexURL),
           let list = try? Self.makeDecoder().decode([CanvasSummary].self, from: data) {
            // Keep only entries whose document still exists.
            let valid = list.filter { fm.fileExists(atPath: canvasURL($0.id).path) }
            if valid.count == list.count { return valid.sorted { $0.updatedAt > $1.updatedAt } }
        }
        return rebuildIndex()
    }

    @discardableResult
    func rebuildIndex() -> [CanvasSummary] {
        let files = (try? fm.contentsOfDirectory(at: canvasesDir, includingPropertiesForKeys: nil)) ?? []
        let summaries = files
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> CanvasSummary? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return (try? Self.makeDecoder().decode(CanvasDocument.self, from: data))?.summary
            }
            .sorted { $0.updatedAt > $1.updatedAt }
        try? saveIndex(summaries)
        return summaries
    }

    func saveIndex(_ summaries: [CanvasSummary]) throws {
        try atomicWrite(Self.makeEncoder().encode(summaries), to: indexURL)
    }

    // MARK: Canvases

    func loadCanvas(_ id: UUID) -> CanvasDocument? {
        guard let data = try? Data(contentsOf: canvasURL(id)) else { return nil }
        return try? Self.makeDecoder().decode(CanvasDocument.self, from: data)
    }

    func saveCanvas(_ doc: CanvasDocument) throws {
        try atomicWrite(Self.makeEncoder().encode(doc), to: canvasURL(doc.id))
    }

    func deleteCanvas(_ id: UUID) {
        ioLock.lock(); defer { ioLock.unlock() }
        try? fm.removeItem(at: canvasURL(id))
        // Managed Data copies belong to Auth (never the user's linked originals).
        try? fm.removeItem(at: dataDirectory(for: id))
        let scratch = scratchRoot.appendingPathComponent(id.uuidString, isDirectory: true)
        // Only remove the scratch dir if it is empty (never delete agent-created content silently).
        if let items = try? fm.contentsOfDirectory(atPath: scratch.path), items.isEmpty {
            try? fm.removeItem(at: scratch)
        }
    }

    /// Empty per-canvas directory used as a safe `cwd` when no workspace folder is attached.
    func scratchDirectory(for id: UUID) -> URL {
        let url = scratchRoot.appendingPathComponent(id.uuidString, isDirectory: true)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: Preferences

    func loadPreferences() -> Preferences {
        guard let data = try? Data(contentsOf: preferencesURL),
              let prefs = try? Self.makeDecoder().decode(Preferences.self, from: data) else { return Preferences() }
        return prefs
    }

    func savePreferences(_ prefs: Preferences) throws {
        try atomicWrite(Self.makeEncoder().encode(prefs), to: preferencesURL)
    }

    // MARK: Catalog cache (instant picker without spawning ACP)

    func loadCatalogCache() -> [AgentProvider: AgentCatalog] {
        guard let data = try? Data(contentsOf: catalogCacheURL),
              let raw = try? Self.makeDecoder().decode([String: AgentCatalog].self, from: data) else { return [:] }
        var out: [AgentProvider: AgentCatalog] = [:]
        for (k, v) in raw {
            if let p = AgentProvider(rawValue: k) { out[p] = v }
        }
        return out
    }

    func saveCatalogCache(_ catalogs: [AgentProvider: AgentCatalog]) throws {
        let keyed = Dictionary(uniqueKeysWithValues: catalogs.map { ($0.key.rawValue, $0.value) })
        try atomicWrite(Self.makeEncoder().encode(keyed), to: catalogCacheURL)
    }
}
