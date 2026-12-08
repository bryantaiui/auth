import SwiftUI

/// Collapsible tool execution card with output and red/green diffs.
struct ToolCallCardView: View {
    let tool: ToolCallRecord
    var workspace: String?
    @State private var expanded = false
    @State private var showAllOutput = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.easeOut(duration: 0.18)) { expanded.toggle() } } label: { header }
                .buttonStyle(.plain)
            if expanded {
                Divider().overlay(Theme.divider)
                VStack(alignment: .leading, spacing: 10) {
                    if !tool.locations.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(tool.locations, id: \.self) { loc in
                                Label(display(loc), systemImage: "doc")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(Theme.textSecondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }
                    if !tool.outputText.isEmpty { output }
                    ForEach(tool.diffs) { diff in
                        DiffView(diff: diff, displayPath: display(diff.path))
                    }
                    if tool.locations.isEmpty && tool.outputText.isEmpty && tool.diffs.isEmpty {
                        Text("No output.").font(.system(size: 12)).foregroundStyle(Theme.textTertiary)
                    }
                }
                .padding(12)
            }
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.cardBorder))
    }

    private var header: some View {
        HStack(spacing: 9) {
            Image(systemName: Self.icon(for: tool.kind))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 18)
            Text(tool.title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1).truncationMode(.middle)
            if tool.autoApproved {
                Text("Auto-approved")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.success)
                    .padding(.horizontal, 6).padding(.vertical, 1.5)
                    .background(Capsule().fill(Theme.success.opacity(0.12)))
            }
            if !tool.diffs.isEmpty {
                Text("\(tool.diffs.count) diff\(tool.diffs.count == 1 ? "" : "s")")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
            }
            Spacer(minLength: 6)
            statusIcon
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
                .rotationEffect(.degrees(expanded ? 90 : 0))
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var statusIcon: some View {
        switch tool.status {
        case "completed":
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success).font(.system(size: 12))
        case "failed":
            Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.danger).font(.system(size: 12))
        case "cancelled":
            Image(systemName: "stop.circle").foregroundStyle(Theme.textTertiary).font(.system(size: 12))
        default:
            ProgressView().controlSize(.mini)
        }
    }

    private var output: some View {
        let lines = tool.outputText.split(separator: "\n", omittingEmptySubsequences: false)
        let limit = 24
        let shown = showAllOutput || lines.count <= limit ? tool.outputText : lines.prefix(limit).joined(separator: "\n")
        return VStack(alignment: .leading, spacing: 4) {
            Text(shown)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(Theme.textSecondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.codeBackground))
            if lines.count > limit {
                Button(showAllOutput ? "Show less" : "Show all \(lines.count) lines") { showAllOutput.toggle() }
                    .buttonStyle(.link).font(.system(size: 11.5))
            }
        }
    }

    private func display(_ path: String) -> String {
        guard let workspace, path.hasPrefix(workspace + "/") else { return path }
        return String(path.dropFirst(workspace.count + 1))
    }

    static func icon(for kind: String?) -> String {
        switch kind {
        case "read": return "doc.text.magnifyingglass"
        case "edit": return "pencil"
        case "delete": return "trash"
        case "move": return "arrow.right.doc.on.clipboard"
        case "search": return "magnifyingglass"
        case "execute": return "terminal"
        case "think": return "brain"
        case "fetch": return "globe"
        case "switch_mode": return "arrow.triangle.swap"
        default: return "wrench.and.screwdriver"
        }
    }
}

/// Unified red/green line diff with optional inline review comment trigger.
struct DiffView: View {
    let diff: FileDiffRecord
    let displayPath: String
    var onCommentLine: ((Int, String) -> Void)? = nil
    @State private var showAll = false
    @State private var hoveredLineId: Int? = nil

    enum Kind { case context, added, removed, gap }
    struct Line: Identifiable { let id: Int; let kind: Kind; let text: String }

    var body: some View {
        let all = Self.lines(old: diff.oldText ?? "", new: diff.newText, isNewFile: diff.oldText == nil)
        let limit = 300
        let shown = showAll ? all : Array(all.prefix(limit))
        let added = all.filter { $0.kind == .added }.count
        let removed = all.filter { $0.kind == .removed }.count
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: diff.oldText == nil ? "doc.badge.plus" : "doc.badge.ellipsis").font(.system(size: 11))
                Text(displayPath).font(.system(size: 11.5, weight: .medium, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text("+\(added)").font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.success)
                Text("−\(removed)").font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.danger)
            }
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Theme.subtleFill)

            VStack(alignment: .leading, spacing: 0) {
                ForEach(shown) { line in
                    HStack(alignment: .top, spacing: 6) {
                        if let onCommentLine, line.kind != .gap {
                            Button { onCommentLine(line.id + 1, line.text) } label: {
                                Image(systemName: "plus.bubble")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(hoveredLineId == line.id ? Theme.accent : .clear)
                                    .frame(width: 14, height: 14)
                            }
                            .buttonStyle(.plain)
                            .help("Add inline review comment to composer")
                        }
                        Text(prefix(line.kind)).foregroundStyle(color(line.kind)).frame(width: 10, alignment: .leading)
                        Text(line.text.isEmpty ? " " : line.text)
                            .foregroundStyle(line.kind == .gap ? Theme.textTertiary : Theme.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: 11.5, design: .monospaced))
                    .padding(.horizontal, 10).padding(.vertical, 1)
                    .background(background(line.kind))
                    .onHover { isIn in hoveredLineId = isIn ? line.id : (hoveredLineId == line.id ? nil : hoveredLineId) }
                }
            }
            .textSelection(.enabled)
            if all.count > limit {
                Button(showAll ? "Show less" : "Show all \(all.count) lines") { showAll.toggle() }
                    .buttonStyle(.link).font(.system(size: 11.5)).padding(8)
            }
        }
        .background(Theme.codeBackground)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.cardBorder))
    }

    private func prefix(_ k: Kind) -> String {
        switch k { case .added: return "+"; case .removed: return "−"; case .gap: return "⋯"; case .context: return " " }
    }
    private func color(_ k: Kind) -> Color {
        switch k { case .added: return Theme.success; case .removed: return Theme.danger; default: return Theme.textTertiary }
    }
    private func background(_ k: Kind) -> Color {
        switch k { case .added: return Theme.diffAdded; case .removed: return Theme.diffRemoved; default: return .clear }
    }

    /// Myers diff (stdlib `CollectionDifference`) merged into unified order, unchanged runs collapsed.
    static func lines(old: String, new: String, isNewFile: Bool, context: Int = 3) -> [Line] {
        let a = old.isEmpty && isNewFile ? [] : old.components(separatedBy: "\n")
        let b = new.components(separatedBy: "\n")
        let difference = b.difference(from: a)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var raw: [(Kind, String)] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, removed.contains(i) { raw.append((.removed, a[i])); i += 1 }
            else if j < b.count, inserted.contains(j) { raw.append((.added, b[j])); j += 1 }
            else if i < a.count, j < b.count { raw.append((.context, a[i])); i += 1; j += 1 }
            else if i < a.count { raw.append((.removed, a[i])); i += 1 }
            else { raw.append((.added, b[j])); j += 1 }
        }
        // Collapse long unchanged stretches.
        var out: [Line] = []
        var idx = 0
        var n = 0
        while idx < raw.count {
            if raw[idx].0 != .context { out.append(Line(id: n, kind: raw[idx].0, text: raw[idx].1)); n += 1; idx += 1; continue }
            var end = idx
            while end < raw.count, raw[end].0 == .context { end += 1 }
            let run = end - idx
            let leading = idx == 0 ? 0 : context
            let trailing = end == raw.count ? 0 : context
            if run > leading + trailing + 1 {
                for k in idx..<(idx + leading) { out.append(Line(id: n, kind: .context, text: raw[k].1)); n += 1 }
                out.append(Line(id: n, kind: .gap, text: "\(run - leading - trailing) unchanged lines")); n += 1
                for k in (end - trailing)..<end { out.append(Line(id: n, kind: .context, text: raw[k].1)); n += 1 }
            } else {
                for k in idx..<end { out.append(Line(id: n, kind: .context, text: raw[k].1)); n += 1 }
            }
            idx = end
        }
        return out
    }
}
