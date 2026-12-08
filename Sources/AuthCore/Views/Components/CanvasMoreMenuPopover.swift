import AppKit
import SwiftUI

/// Antigravity-style ⋮ menu (220pt) with inline drill-down sub-pages and a ‹ Back header.
struct CanvasMoreMenuPopover: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    var onRename: () -> Void
    var onClose: () -> Void

    enum Page: Equatable {
        case root, split, copy, fork, theme, scope, splitPicker
        var title: String {
            switch self {
            case .root: return ""
            case .split: return "Split"
            case .copy: return "Copy"
            case .fork: return "Fork"
            case .theme: return "Theme"
            case .scope: return "Context Scope"
            case .splitPicker: return "Split Another Canvas"
            }
        }
    }

    @State private var page: Page = .root

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if page != .root { backHeader }
            Group {
                switch page {
                case .root: rootPage
                case .split: splitPage
                case .copy: copyPage
                case .fork: forkPage
                case .theme: themePage
                case .scope: scopePage
                case .splitPicker: splitPickerPage
                }
            }
            .transition(.asymmetric(insertion: .move(edge: page == .root ? .leading : .trailing).combined(with: .opacity),
                                    removal: .opacity))
        }
        .frame(width: 220, alignment: .leading)
        .animation(.easeOut(duration: 0.16), value: page)
        .onExitCommand { if page == .root { onClose() } else { page = .root } }
        .background {
            // NSPopover swallows Esc before `onExitCommand`; a cancel-action button wins, so Esc
            // steps back to the root page instead of dismissing the whole menu.
            if page != .root {
                Button("") { page = .root }
                    .keyboardShortcut(.cancelAction)
                    .opacity(0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private var doc: CanvasDocument? { session.activeCanvas }

    private var backHeader: some View {
        Button { page = page == .splitPicker ? .split : .root } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left").font(.system(size: 10, weight: .bold))
                Text(page.title).font(.system(size: 12, weight: .semibold))
                Spacer()
            }
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Pages

    @ViewBuilder private var rootPage: some View {
        VStack(alignment: .leading, spacing: 2) {
            row("Rename", "pencil") { onClose(); onRename() }
            if let doc {
                row(doc.isPinned ? "Unpin" : "Pin", doc.isPinned ? "pin.slash" : "pin") {
                    onClose(); controller.setPinned(doc.id, !doc.isPinned)
                }
                row(doc.isArchived ? "Unarchive" : "Archive", "archivebox") {
                    onClose(); session.setArchived(doc.id, !doc.isArchived)
                }
            }
            PopoverDivider()
            drill("Split", "rectangle.split.2x1", .split)
            PopoverDivider()
            drill("Copy", "doc.on.doc", .copy)
            drill("Fork", "arrow.triangle.branch", .fork)
            PopoverDivider()
            drill("Theme", "circle.lefthalf.filled", .theme)
            drill("Context Scope", "square.stack.3d.up", .scope)
            row("Settings…", "gearshape", shortcut: "⌘,") { onClose(); AppDelegate.shared?.showSettings(nil) }
            row("Command Palette…", "command", shortcut: "⌘⇧P") {
                onClose()
                DispatchQueue.main.async { session.openPalette(.all) }
            }
        }
    }

    @ViewBuilder private var splitPage: some View {
        VStack(alignment: .leading, spacing: 2) {
            row("Split Right in Sidebar", "sidebar.right") {
                onClose()
                if let id = doc?.id { session.openSplit(id) }
            }
            row("Open in New Window", "macwindow.badge.plus", shortcut: "⌘⇧N") {
                onClose()
                if let id = doc?.id { AppDelegate.shared?.openCanvasInNewWindow(id) }
            }
            row("Split Another Canvas…", "rectangle.split.2x1", chevron: true) { page = .splitPicker }
        }
    }

    @ViewBuilder private var splitPickerPage: some View {
        let others = controller.sortedSummaries.filter { $0.id != session.activeCanvasId && !$0.isArchived }
        if others.isEmpty {
            Text("No other canvases yet")
                .font(.system(size: 12)).foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 10).padding(.vertical, 8)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(others) { s in
                        row(s.title, s.isPinned ? "pin.fill" : "square.on.square") { onClose(); session.openSplit(s.id) }
                    }
                }
            }
            .frame(maxHeight: 280)
        }
    }

    @ViewBuilder private var copyPage: some View {
        VStack(alignment: .leading, spacing: 2) {
            row("Copy Canvas as Markdown", "doc.richtext") { onClose(); session.copyCanvasMarkdown() }
            row("Copy Selected Block", "rectangle.on.rectangle") { onClose(); session.copySelectedBlockMarkdown() }
                .disabled(session.selectedBlockId == nil && session.pageBlockId == nil)
            row("Copy Workspace Path", "folder") { onClose(); session.copyWorkspacePath() }
        }
    }

    @ViewBuilder private var forkPage: some View {
        VStack(alignment: .leading, spacing: 2) {
            row("Duplicate Canvas", "plus.square.on.square") {
                onClose()
                if let id = doc?.id { session.duplicateCanvas(id) }
            }
            row("Fork Selected Branch to New Canvas", "arrow.triangle.branch") {
                onClose()
                if let id = session.pageBlockId ?? session.selectedBlockId { session.forkSubtreeToNewCanvas(id) }
            }
            .disabled(session.selectedBlockId == nil && session.pageBlockId == nil)
        }
    }

    @ViewBuilder private var themePage: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(AppearanceMode.allCases, id: \.self) { mode in
                PopoverRow(title: mode.label, isSelected: controller.preferences.appearance == mode, action: {
                    controller.updatePreferences { $0.appearance = mode }
                    AppDelegate.shared?.refreshWindowAppearance()
                }) {
                    Image(systemName: mode.iconName).frame(width: 16).foregroundStyle(Theme.textSecondary)
                }
            }
        }
    }

    @ViewBuilder private var scopePage: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(CanvasContextScope.allCases, id: \.self) { scope in
                PopoverRow(title: scope.label,
                           subtitle: scope == .fullCanvas ? "Every prompt sees all cards + Data" : "Only the reply's ancestor chain",
                           isSelected: (doc?.contextScope ?? .fullCanvas) == scope,
                           action: { session.setContextScope(scope) }) {
                    Image(systemName: scope == .fullCanvas ? "square.grid.3x3" : "arrow.triangle.branch")
                        .frame(width: 16).foregroundStyle(Theme.textSecondary)
                }
            }
        }
    }

    // MARK: Rows

    private func row(_ title: String, _ icon: String, shortcut: String? = nil, chevron: Bool = false,
                     action: @escaping () -> Void) -> some View {
        MoreMenuRow(title: title, icon: icon, shortcut: shortcut, chevron: chevron, action: action)
    }

    private func drill(_ title: String, _ icon: String, _ target: Page) -> some View {
        MoreMenuRow(title: title, icon: icon, shortcut: nil, chevron: true) { page = target }
    }
}

private struct MoreMenuRow: View {
    let title: String
    let icon: String
    let shortcut: String?
    let chevron: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 16)
                    .foregroundStyle(Theme.textSecondary)
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(isEnabled ? Theme.textPrimary : Theme.textTertiary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if let shortcut {
                    Text(shortcut).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.textTertiary)
                }
                if chevron {
                    Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .bold)).foregroundStyle(Theme.textTertiary)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering && isEnabled ? Theme.popoverHover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
