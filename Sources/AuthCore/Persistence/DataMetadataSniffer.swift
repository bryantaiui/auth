import Foundation

/// Lightweight, bounded metadata for Data panel items. Never reads more than `maxBytes` of any file.
enum DataMetadataSniffer {
    static let maxBytes = 8192
    static let maxDirectoryEntries = 50

    struct Result: Equatable, Sendable {
        var isDirectory: Bool
        var byteSize: Int64
        var summary: String
        /// Bytes actually read from disk (≤ `maxBytes`; tests assert this).
        var bytesRead: Int
    }

    static let tableExts: Set<String> = ["csv", "tsv"]
    static let jsonExts: Set<String> = ["json", "jsonl", "ndjson"]
    static let textExts: Set<String> = ["txt", "md", "markdown", "py", "swift", "js", "ts", "r", "sql", "yaml", "yml",
                                         "toml", "ini", "log", "sh", "html", "css", "xml", "ipynb", "rs", "go", "c", "h", "cpp", "java", "kt", "rb"]

    /// Synchronous sniff (call from a background queue).
    static func sniff(path: String) -> Result {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else {
            return Result(isDirectory: false, byteSize: 0, summary: "Missing file", bytesRead: 0)
        }
        if isDir.boolValue { return sniffDirectory(path) }
        let size = (try? fm.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? 0
        let ext = (path as NSString).pathExtension.lowercased()
        let kindLabel = ext.isEmpty ? "File" : ext.uppercased()

        guard tableExts.contains(ext) || jsonExts.contains(ext) || textExts.contains(ext) else {
            return Result(isDirectory: false, byteSize: size, summary: "\(kindLabel) · \(format(size))", bytesRead: 0)
        }
        let data = readHead(path)
        let text = String(decoding: data, as: UTF8.self)
        let truncated = size > Int64(data.count)
        let summary: String
        if tableExts.contains(ext) {
            summary = summarizeTable(text, separator: ext == "tsv" ? "\t" : ",", label: kindLabel, truncated: truncated)
        } else if jsonExts.contains(ext) {
            summary = summarizeJSON(text, label: kindLabel, jsonl: ext != "json")
        } else {
            summary = summarizeText(text, label: kindLabel, size: size, sampleBytes: data.count, truncated: truncated)
        }
        return Result(isDirectory: false, byteSize: size, summary: summary, bytesRead: data.count)
    }

    /// Async wrapper that runs on a utility queue and completes on the main queue.
    static func sniffAsync(path: String, completion: @escaping @Sendable (Result) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let r = sniff(path: path)
            DispatchQueue.main.async { completion(r) }
        }
    }

    static func readHead(_ path: String) -> Data {
        guard let h = FileHandle(forReadingAtPath: path) else { return Data() }
        defer { try? h.close() }
        return (try? h.read(upToCount: maxBytes)) ?? Data()
    }

    // MARK: Formats

    static func summarizeTable(_ text: String, separator: Character, label: String, truncated: Bool) -> String {
        var lines = text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline).map(String.init)
        if truncated, lines.count > 1 { lines.removeLast() } // last line may be cut mid-row
        guard let header = lines.first else { return "\(label) · empty" }
        let cols = splitRow(header, separator)
        var s = "\(label) · \(cols.count) col\(cols.count == 1 ? "" : "s"): " + cols.prefix(40).joined(separator: ", ")
        let samples = lines.dropFirst().prefix(2)
        for row in samples { s += "\nrow: " + String(row.prefix(240)) }
        return s
    }

    static func splitRow(_ line: String, _ sep: Character) -> [String] {
        var out: [String] = []
        var cur = ""
        var quoted = false
        for ch in line {
            if ch == "\"" { quoted.toggle(); continue }
            if ch == sep && !quoted { out.append(cur.trimmingCharacters(in: .whitespaces)); cur = ""; continue }
            cur.append(ch)
        }
        out.append(cur.trimmingCharacters(in: .whitespaces))
        return out
    }

    static func summarizeJSON(_ text: String, label: String, jsonl: Bool) -> String {
        let firstChunk: String
        if jsonl, let line = text.split(whereSeparator: \.isNewline).first { firstChunk = String(line) } else { firstChunk = text }
        if let data = firstChunk.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            if let dict = obj as? [String: Any] {
                return "\(label) · keys: " + dict.keys.sorted().prefix(40).joined(separator: ", ")
            }
            if let arr = obj as? [Any] {
                if let first = arr.first as? [String: Any] {
                    return "\(label) · array of objects, keys: " + first.keys.sorted().prefix(40).joined(separator: ", ")
                }
                return "\(label) · array (\(arr.count) items in sample)"
            }
        }
        // Too large to parse from the head: scan for top-level-looking keys.
        let keys = topLevelKeyGuess(firstChunk)
        return keys.isEmpty ? "\(label) · (large document)" : "\(label) · keys: " + keys.joined(separator: ", ")
    }

    static func topLevelKeyGuess(_ s: String) -> [String] {
        var keys: [String] = []
        var depth = 0
        var inString = false
        var escape = false
        var current = ""
        var lastString: String?
        for ch in s {
            if inString {
                if escape { escape = false; current.append(ch); continue }
                if ch == "\\" { escape = true; continue }
                if ch == "\"" { inString = false; lastString = current; current = ""; continue }
                current.append(ch)
                continue
            }
            switch ch {
            case "\"": inString = true
            case "{", "[": depth += 1; lastString = nil
            case "}", "]": depth -= 1; lastString = nil
            case ":":
                if depth == 1, let k = lastString, !keys.contains(k) { keys.append(k) }
                lastString = nil
            case ",": lastString = nil
            default: break
            }
            if keys.count >= 40 { break }
        }
        return keys
    }

    static func summarizeText(_ text: String, label: String, size: Int64, sampleBytes: Int, truncated: Bool) -> String {
        let all = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let nonEmpty = all.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(5)
        var lineCount = all.count
        if truncated, sampleBytes > 0 {
            lineCount = Int((Double(all.count) / Double(sampleBytes)) * Double(size))
        }
        var s = "\(label) · \(truncated ? "~" : "")\(lineCount) line\(lineCount == 1 ? "" : "s")"
        for l in nonEmpty { s += "\n" + String(l.prefix(160)) }
        return s
    }

    static func sniffDirectory(_ path: String) -> Result {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: [.isDirectoryKey],
                                    options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles]) else {
            return Result(isDirectory: true, byteSize: 0, summary: "Folder", bytesRead: 0)
        }
        var names: [String] = []
        var extCounts: [String: Int] = [:]
        var more = false
        while let url = e.nextObject() as? URL {
            if names.count >= maxDirectoryEntries { more = true; break }
            names.append(url.lastPathComponent)
            let ext = url.pathExtension.lowercased()
            extCounts[ext.isEmpty ? "other" : ext, default: 0] += 1
        }
        let kinds = extCounts.sorted { $0.value > $1.value }.prefix(6).map { "\($0.value) \($0.key)" }.joined(separator: ", ")
        var s = "Folder · \(names.count)\(more ? "+" : "") item\(names.count == 1 ? "" : "s")"
        if !kinds.isEmpty { s += " (\(kinds))" }
        if !names.isEmpty { s += "\n" + names.prefix(12).joined(separator: ", ") }
        return Result(isDirectory: true, byteSize: 0, summary: s, bytesRead: 0)
    }

    static func format(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

    static func icon(for item: CanvasDataItem) -> String {
        if item.isDirectory { return "folder.fill" }
        let ext = (item.path as NSString).pathExtension.lowercased()
        switch ext {
        case "csv", "tsv", "parquet", "xlsx", "xls", "sqlite", "db", "feather", "arrow": return "tablecells"
        case "pdf": return "doc.richtext"
        case "png", "jpg", "jpeg", "gif", "heic", "tiff", "webp", "bmp", "svg": return "photo"
        default: return "doc.text"
        }
    }
}
