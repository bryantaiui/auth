import Foundation

/// Plain-Markdown export of a canvas (tree order: each root followed by its descendants, depth-first).
enum CanvasExporter {
    static func markdown(for doc: CanvasDocument) -> String {
        var out = "# \(doc.title)\n"
        var meta: [String] = ["\(doc.blocks.count) card\(doc.blocks.count == 1 ? "" : "s")"]
        if let ws = doc.workspacePath { meta.append("Folder: `\(ws)`") }
        out += "\n_" + meta.joined(separator: " · ") + "_\n"
        if !doc.dataItems.isEmpty {
            out += "\n## Data\n\n"
            for item in doc.dataItems { out += "- `\(item.path)`\(item.includeInContext ? "" : " (excluded from context)")\n" }
        }
        let byParent = Dictionary(grouping: doc.blocks, by: \.parentId)
        let roots = (byParent[nil] ?? []).sorted { $0.createdAt < $1.createdAt }
        var counter = 0
        func walk(_ b: BlockNode, path: [Int]) {
            counter += 1
            let label = path.map(String.init).joined(separator: ".")
            out += "\n---\n\n## \(label). \(WorkspaceController.title(from: b.promptText))\n\n"
            out += "_\(b.agent.displayName)\(b.modelName.map { " · \($0)" } ?? "")_\n\n"
            out += "**Prompt**\n\n" + quote(b.promptText) + "\n\n"
            out += "**Response**\n\n" + (b.responseMarkdown.isEmpty ? "_(no response)_" : b.responseMarkdown) + "\n"
            let kids = (byParent[b.id] ?? []).sorted { $0.createdAt < $1.createdAt }
            for (i, k) in kids.enumerated() { walk(k, path: path + [i + 1]) }
        }
        for (i, r) in roots.enumerated() { walk(r, path: [i + 1]) }
        return out
    }

    static func markdown(for block: BlockNode) -> String {
        "## \(WorkspaceController.title(from: block.promptText))\n\n**Prompt**\n\n" + quote(block.promptText)
            + "\n\n**Response**\n\n" + block.responseMarkdown + "\n"
    }

    static func quote(_ s: String) -> String {
        s.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")
    }
}
