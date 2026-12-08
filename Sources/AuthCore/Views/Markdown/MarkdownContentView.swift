import AppKit
import SwiftUI

/// Eye-friendly native renderer for `MarkdownParser` output.
struct MarkdownContentView: View, Equatable {
    let markdown: String
    var bodySize: CGFloat = Theme.bodySize
    var selectable: Bool = true
    /// Attached workspace folder (resolves file-path chips).
    var workspace: String? = nil

    static func == (lhs: MarkdownContentView, rhs: MarkdownContentView) -> Bool {
        lhs.markdown == rhs.markdown && lhs.bodySize == rhs.bodySize
            && lhs.selectable == rhs.selectable && lhs.workspace == rhs.workspace
    }

    var body: some View {
        let blocks = MarkdownRenderCache.shared.parsedBlocks(for: markdown)
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                MDBlockView(block: block, bodySize: bodySize, depth: 0, selectable: selectable, workspace: workspace)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, RichInlineText.openURL)
    }
}

private struct ConditionalTextSelection: ViewModifier {
    let enabled: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.textSelection(.enabled) } else { content }
    }
}

private extension View {
    func conditionalTextSelection(_ enabled: Bool) -> some View {
        modifier(ConditionalTextSelection(enabled: enabled))
    }
}

struct MDBlockView: View {
    @Environment(\.colorScheme) private var colorScheme
    let block: MDBlock
    let bodySize: CGFloat
    let depth: Int
    var selectable: Bool = true
    var workspace: String? = nil

    private var isDark: Bool { colorScheme == .dark }

    private func inline(_ text: String, size: CGFloat) -> Text {
        let ver = workspace.map { WorkspaceFileIndex.shared.version(for: $0) } ?? 0
        let attr = MarkdownRenderCache.shared.inlineAttributed(text, size: size, workspace: workspace,
                                                              indexVersion: ver, isDark: isDark)
        return RichInlineText.text(attr, isDark: isDark, fontSize: size)
    }

    var body: some View {
        switch block {
        case .heading(let level, let text):
            inline(text, size: headingSize(level))
                .font(Theme.font(headingSize(level), weight: level <= 2 ? .bold : .semibold))
                .foregroundStyle(Theme.textPrimary)
                .padding(.top, level <= 2 ? 6 : 2)
                .conditionalTextSelection(selectable)
                .fixedSize(horizontal: false, vertical: true)

        case .paragraph(let text):
            inline(text, size: bodySize)
                .font(Theme.font(bodySize))
                .lineSpacing(bodySize * 1.55 - bodySize * 1.2)
                .foregroundStyle(Theme.textPrimary)
                .conditionalTextSelection(selectable)
                .fixedSize(horizontal: false, vertical: true)

        case .mathBlock(let tex):
            MathBlockView(tex: tex, bodySize: bodySize)

        case .code(let language, let code, let closed):
            CodeBlockView(language: language, code: code, isLive: !closed, selectable: selectable)

        case .quote(let inner):
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 1.5).fill(Theme.accent.opacity(0.45)).frame(width: 3)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(inner.enumerated()), id: \.offset) { _, b in
                        MDBlockView(block: b, bodySize: bodySize, depth: depth, selectable: selectable, workspace: workspace)
                    }
                }
                .foregroundStyle(Theme.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)

        case .callout(let kind, let inner):
            CalloutView(kind: kind, blocks: inner, bodySize: bodySize, depth: depth, selectable: selectable, workspace: workspace)

        case .list(let ordered, let start, let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        marker(ordered: ordered, number: start + idx, checked: item.checked)
                            .frame(minWidth: ordered ? 22 : 12, alignment: .trailing)
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(item.blocks.enumerated()), id: \.offset) { _, b in
                                MDBlockView(block: b, bodySize: bodySize, depth: depth + 1, selectable: selectable, workspace: workspace)
                            }
                        }
                    }
                }
            }

        case .table(let header, let alignments, let rows):
            TableBlockView(header: header, alignments: alignments, rows: rows, bodySize: bodySize, selectable: selectable, workspace: workspace)

        case .rule:
            Rectangle().fill(Theme.divider).frame(height: 1).padding(.vertical, 6)
        }
    }

    private func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return 24
        case 2: return 20
        case 3: return 17
        default: return 15.5
        }
    }

    @ViewBuilder
    private func marker(ordered: Bool, number: Int, checked: Bool?) -> some View {
        if let checked {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .font(.system(size: bodySize * 0.9))
                .foregroundStyle(checked ? Theme.accent : Theme.textTertiary)
        } else if ordered {
            Text("\(number).")
                .font(.system(size: bodySize).monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
        } else {
            Text(depth % 2 == 0 ? "•" : "◦")
                .font(.system(size: bodySize, weight: .bold))
                .foregroundStyle(Theme.textTertiary)
        }
    }
}

/// Recessed, syntax-highlighted code block: language icon + label, line count, wrap toggle, Copy with checkmark.
struct CodeBlockView: View {
    let language: String?
    let code: String
    var isLive = false
    var selectable = true
    @State private var copied = false
    @State private var wrap = false
    @State private var hoveringCopy = false

    var body: some View {
        let lines = code.isEmpty ? 0 : code.split(separator: "\n", omittingEmptySubsequences: false).count
        let icon = FileTypeIcon.forLanguage(language)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: icon.symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(icon.color)
                Text(SyntaxHighlighter.displayName(language))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                if lines > 0 {
                    Text("\(lines) line\(lines == 1 ? "" : "s")")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                }
                if isLive {
                    ProgressView().controlSize(.mini)
                }
                Spacer()
                Button { wrap.toggle() } label: {
                    Image(systemName: wrap ? "text.alignleft" : "arrow.left.and.right.text.vertical")
                        .font(.system(size: 10.5, weight: .medium))
                        .frame(width: 20, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(wrap ? Theme.accent : Theme.textTertiary)
                .help(wrap ? "Don't wrap lines" : "Wrap long lines")
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { copied = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { withAnimation(.easeOut(duration: 0.2)) { copied = false } }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark.circle.fill" : "doc.on.doc")
                            .contentTransition(.symbolEffect(.replace))
                        Text(copied ? "Copied" : "Copy")
                    }
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(hoveringCopy || copied ? Theme.popoverHover : .clear))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(copied ? Theme.success : Theme.textSecondary)
                .onHover { hoveringCopy = $0 }
            }
            .padding(.leading, 12).padding(.trailing, 8).padding(.vertical, 5)
            .background(Theme.codeHeaderBackground)
            Rectangle().fill(Theme.hairline).frame(height: 1)

            codeBody
        }
        .background(Theme.codeBlockBackground)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hairline))
    }

    @ViewBuilder private var codeBody: some View {
        let highlighted = MarkdownRenderCache.shared.highlightedCode(code, language: language)
        let text = Text(code.isEmpty ? AttributedString(" ") : highlighted)
            .font(Theme.monoFont(12.5))
            .foregroundStyle(Theme.codePlain)
            .lineSpacing(4)
            .conditionalTextSelection(selectable)
        if wrap {
            text
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        } else {
            ScrollView(.horizontal, showsIndicators: true) {
                text
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(12)
            }
        }
    }
}

/// GitHub/Antigravity admonition: soft tinted card, 3pt colored left bar, icon + uppercase label.
struct CalloutView: View {
    let kind: CalloutKind
    let blocks: [MDBlock]
    let bodySize: CGFloat
    let depth: Int
    var selectable = true
    var workspace: String?

    var body: some View {
        let color = Theme.calloutColor(kind)
        HStack(alignment: .top, spacing: 0) {
            Rectangle().fill(color).frame(width: 3)
            VStack(alignment: .leading, spacing: 8) {
                Label(kind.label, systemImage: kind.icon)
                    .font(.system(size: 11.5, weight: .bold))
                    .tracking(0.4)
                    .foregroundStyle(color)
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in
                    MDBlockView(block: b, bodySize: bodySize, depth: depth, selectable: selectable, workspace: workspace)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(color.opacity(0.09))
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct TableBlockView: View {
    @Environment(\.colorScheme) private var colorScheme
    let header: [String]
    let alignments: [MDAlign]
    let rows: [[String]]
    let bodySize: CGFloat
    var selectable: Bool = true
    var workspace: String? = nil

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(header.indices, id: \.self) { c in cell(header[c], c, bold: true) }
            }
            .background(Theme.subtleFill)
            ForEach(rows.indices, id: \.self) { r in
                Divider().gridCellUnsizedAxes(.horizontal)
                GridRow {
                    ForEach(header.indices, id: \.self) { c in cell(c < rows[r].count ? rows[r][c] : "", c, bold: false) }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.cardBorder))
        .fixedSize(horizontal: false, vertical: true)
    }

    private func cell(_ text: String, _ column: Int, bold: Bool) -> some View {
        let align = column < alignments.count ? alignments[column] : .left
        let isDark = colorScheme == .dark
        return RichInlineText.text(InlineMarkdown.render(text, size: bodySize - 1, workspace: workspace),
                                   isDark: isDark, fontSize: bodySize - 1)
            .font(.system(size: bodySize - 1, weight: bold ? .semibold : .regular))
            .foregroundStyle(Theme.textPrimary)
            .multilineTextAlignment(align == .right ? .trailing : (align == .center ? .center : .leading))
            .conditionalTextSelection(selectable)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: align == .right ? .trailing : (align == .center ? .center : .leading))
            .gridColumnAlignment(align == .right ? .trailing : (align == .center ? .center : .leading))
    }
}
