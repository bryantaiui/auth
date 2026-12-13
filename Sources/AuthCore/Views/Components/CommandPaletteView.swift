import AppKit
import SwiftUI

/// What the palette searches: every command, or only the blocks of the active canvas (⌘F).
enum CommandPaletteScope: Equatable, Sendable {
    case all
    case blocks
}

enum PaletteGroup: Int, CaseIterable, Comparable, Sendable {
    case app, canvas, agents, canvases, blocks

    var title: String {
        switch self {
        case .app: return "App & Settings"
        case .canvas: return "Canvas & Layout"
        case .agents: return "Agents & Models"
        case .canvases: return "Canvases"
        case .blocks: return "Blocks"
        }
    }

    static func < (a: PaletteGroup, b: PaletteGroup) -> Bool { a.rawValue < b.rawValue }
}

struct PaletteCommand: Identifiable {
    let id: String
    let title: String
    var subtitle: String? = nil
    let group: PaletteGroup
    var icon: String = "command"
    var agentIcon: AgentProvider? = nil
    var swatch: CardColor? = nil
    var shortcut: String? = nil
    /// Extra searchable text (stored pre-lowercased at init so filtering never allocates per keystroke).
    let keywords: String
    let lowerTitle: String
    let lowerSubtitle: String?
    let lowerKeywords: String
    let action: @MainActor () -> Void

    init(id: String, title: String, subtitle: String? = nil, group: PaletteGroup,
         icon: String = "command", agentIcon: AgentProvider? = nil, swatch: CardColor? = nil,
         shortcut: String? = nil, keywords: String = "", action: @escaping @MainActor () -> Void) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.group = group
        self.icon = icon
        self.agentIcon = agentIcon
        self.swatch = swatch
        self.shortcut = shortcut
        self.keywords = keywords
        self.lowerTitle = title.lowercased()
        self.lowerSubtitle = subtitle?.lowercased()
        self.lowerKeywords = keywords.lowercased()
        self.action = action
    }
}

// MARK: - Fuzzy matching

enum FuzzyMatcher {
    /// Subsequence match with bonuses for word starts, consecutive runs, prefixes and substrings.
    /// Returns nil when `query` is not a subsequence of `candidate`. Whitespace in the query is ignored
    /// for the subsequence walk but used for the substring bonus.
    static func score(_ query: String, _ candidate: String) -> Int? {
        let qTrim = query.trimmingCharacters(in: .whitespaces).lowercased()
        return scoreNormalized(qTrim: qTrim, qChars: Array(qTrim.filter { !$0.isWhitespace }), candidate: candidate, lowerCandidate: candidate.lowercased())
    }

    static func scoreNormalized(qTrim: String, qChars q: [Character], candidate: String, lowerCandidate lc: String) -> Int? {
        if q.isEmpty { return 0 }
        let original = Array(candidate)
        let c = Array(lc)
        guard c.count == original.count else { return fallbackScore(qTrim, lc) }
        var score = 0
        var qi = 0
        var last = -1
        var streak = 0
        var i = 0
        while i < c.count && qi < q.count {
            if c[i] == q[qi] {
                var s = 1
                if i == 0 {
                    s += 10
                } else {
                    let prev = original[i - 1]
                    if !prev.isLetter && !prev.isNumber { s += 7 }
                    else if prev.isLowercase && original[i].isUppercase { s += 5 }
                }
                if last == i - 1 && last >= 0 {
                    streak += 1
                    s += 4 * streak
                } else {
                    streak = 0
                    if last >= 0 { s -= min(i - last - 1, 4) }
                }
                score += s
                last = i
                qi += 1
            }
            i += 1
        }
        guard qi == q.count else { return nil }
        if lc.hasPrefix(qTrim) {
            score += 25
        } else if let r = lc.range(of: qTrim) {
            let prev = lc[lc.index(before: r.lowerBound)]
            score += (!prev.isLetter && !prev.isNumber) ? 15 : 4
        }
        score -= min(c.count / 16, 6)
        return score
    }

    private static func fallbackScore(_ q: String, _ c: String) -> Int? {
        c.contains(q) ? 10 : nil
    }

    /// Best score of a command: the title counts fully, subtitle/keywords at a discount.
    static func score(_ query: String, command: PaletteCommand) -> Int? {
        let qTrim = query.trimmingCharacters(in: .whitespaces).lowercased()
        return scorePrepared(qTrim: qTrim, qChars: Array(qTrim.filter { !$0.isWhitespace }), command: command)
    }

    static func scorePrepared(qTrim: String, qChars: [Character], command: PaletteCommand) -> Int? {
        if let s = scoreNormalized(qTrim: qTrim, qChars: qChars, candidate: command.title, lowerCandidate: command.lowerTitle) {
            return s + 40
        }
        if let sub = command.subtitle, let lsub = command.lowerSubtitle,
           let s = scoreNormalized(qTrim: qTrim, qChars: qChars, candidate: sub, lowerCandidate: lsub) {
            return s / 2 + 10
        }
        if !command.lowerKeywords.isEmpty, command.lowerKeywords.contains(qTrim) { return 8 }
        return nil
    }
}

// MARK: - Model

@MainActor
final class CommandPaletteModel: ObservableObject {
    weak var session: WindowSession?

    @Published var query = "" { didSet { if query != oldValue { refilter() } } }
    @Published private(set) var results: [PaletteCommand] = []
    @Published var highlighted = 0
    @Published private(set) var scope: CommandPaletteScope = .all
    private var commands: [PaletteCommand] = []
    var cachedCommandCount: Int { commands.count }

    static let maxResults = 200

    init(session: WindowSession?) {
        self.session = session
    }

    func open(scope: CommandPaletteScope) {
        self.scope = scope
        commands = buildCommands(scope: scope)
        if query.isEmpty { refilter() } else { query = "" }
        highlighted = 0
    }

    func close() {
        commands.removeAll()
        results.removeAll()
        query = ""
        highlighted = 0
    }

    func refilter() {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty {
            results = Array(commands.prefix(Self.maxResults))
        } else {
            let qChars = Array(q.filter { !$0.isWhitespace })
            results = commands
                .compactMap { cmd in FuzzyMatcher.scorePrepared(qTrim: q, qChars: qChars, command: cmd).map { (cmd, $0) } }
                .sorted { a, b in a.1 != b.1 ? a.1 > b.1 : a.0.group < b.0.group }
                .prefix(Self.maxResults)
                .map(\.0)
        }
        highlighted = results.isEmpty ? 0 : min(highlighted, results.count - 1)
        if !q.isEmpty { highlighted = 0 }
    }

    func move(_ delta: Int) {
        guard !results.isEmpty else { return }
        highlighted = (highlighted + delta + results.count) % results.count
    }

    func runHighlighted() {
        guard results.indices.contains(highlighted) else { return }
        run(results[highlighted])
    }

    func run(_ command: PaletteCommand) {
        session?.closePalette()
        // Let the palette's field resign before the action moves focus / opens windows.
        DispatchQueue.main.async { MainActor.assumeIsolated { command.action() } }
    }

    // MARK: Commands

    func buildCommands(scope: CommandPaletteScope) -> [PaletteCommand] {
        guard let c = session else { return [] }
        if scope == .blocks { return blockCommands(c) }
        return appCommands(c) + canvasCommands(c) + agentCommands(c) + canvasListCommands(c) + blockCommands(c)
    }

    private func appCommands(_ c: WindowSession) -> [PaletteCommand] {
        weak var sessionRef = c
        var out: [PaletteCommand] = [
            PaletteCommand(id: "app.inbox", title: "Agent Inbox", group: .app, icon: "tray") {
                sessionRef?.openRightPane(.inbox)
            },
            PaletteCommand(id: "app.files", title: "File Viewer", group: .app, icon: "doc.text") {
                sessionRef?.openRightPane(.files)
            },
            PaletteCommand(id: "app.library", title: "Canvas Library", group: .app, icon: "bookmark") {
                sessionRef?.openRightPane(.library)
            },
            PaletteCommand(id: "app.focus", title: "Focus Selected Cards", group: .app, icon: "rectangle.split.2x1") {
                sessionRef?.focusSelected()
            },
            PaletteCommand(id: "app.reviewFlow", title: "Implement and Review", group: .app, icon: "checklist") {
                sessionRef?.showReviewFlow = true
            },
            PaletteCommand(id: "app.comparison", title: "Configure Ask Both", group: .app, icon: "rectangle.split.2x1") {
                sessionRef?.showComparisonSettings = true
            },
            PaletteCommand(id: "app.exportCanvasBundle", title: "Export Canvas Bundle…", group: .app, icon: "square.and.arrow.up") {
                sessionRef?.exportCanvasBundle()
            },
            PaletteCommand(id: "app.importCanvasBundle", title: "Import Canvas Bundle…", group: .app, icon: "square.and.arrow.down") {
                sessionRef?.importCanvasBundle()
            },
            PaletteCommand(id: "app.settings", title: "Open Settings", group: .app, icon: "gearshape", shortcut: "⌘,",
                           keywords: "preferences") { AppDelegate.shared?.showSettings(nil) },
            PaletteCommand(id: "app.importCodex", title: "Import Codex Chat", group: .app, icon: "square.and.arrow.down",
                           keywords: "continue local desktop thread") { sessionRef?.showCodexImport = true },
            PaletteCommand(id: "app.newCanvas", title: "New Canvas", group: .app, icon: "plus.square.on.square", shortcut: "⌘N") {
                sessionRef?.newCanvas()
            },
            PaletteCommand(id: "app.newWindow", title: "Open Canvas in New Window", group: .app, icon: "macwindow.badge.plus",
                           shortcut: "⌘⇧N", keywords: "window multi") {
                if let id = sessionRef?.activeCanvasId { AppDelegate.shared?.openCanvasInNewWindow(id) }
            },
            PaletteCommand(id: "app.rightPane", title: c.rightPaneVisible ? "Hide Right Panel" : "Show Right Panel",
                           group: .app, icon: "sidebar.right", shortcut: "⌘⌥B", keywords: "toggle hub auxiliary") { sessionRef?.toggleRightPane() },
            PaletteCommand(id: "app.dataPane", title: "Open Data Panel", group: .app, icon: "tablecells", shortcut: "⌘⇧D",
                           keywords: "dataset files input attach") { sessionRef?.openRightPane(.data) },
            PaletteCommand(id: "app.diffPane", title: "Open Changes & Diff Panel", group: .app, icon: "doc.text.magnifyingglass", shortcut: "⌘⇧G",
                           keywords: "git diff checkpoint revert review") { sessionRef?.toggleDiffPane() },
            PaletteCommand(id: "app.chatDock", title: c.chatDockMode == .rightSidebar ? "Dock Chat to Bottom Bar" : "Toggle Chat Sidebar",
                           group: .app, icon: "bubble.right", shortcut: "⌘L", keywords: "chat sidebar dock composer") {
                sessionRef?.toggleChatDockMode()
            },
            PaletteCommand(id: "app.usage", title: "View Usage (Antigravity vs Claude)",
                           group: .app, icon: "gauge.with.needle", keywords: "usage tokens requests stats") {
                sessionRef?.showUsageModal = true
            },
            PaletteCommand(id: "app.jumpAttention", title: "Jump to Next Canvas Needing Attention",
                           group: .app, icon: "bell.badge", shortcut: "⌘⇧A", keywords: "attention unread permission blocked") {
                sessionRef?.controller.jumpToNextAttentionCanvas()
            },
            PaletteCommand(id: "app.perfHud", title: c.preferences.showPerformanceHUD ? "Hide Performance HUD" : "Show Performance HUD",
                           group: .app, icon: "speedometer", shortcut: "⌘⇧I", keywords: "fps memory cpu promotion") {
                sessionRef?.controller.updatePreferences { $0.showPerformanceHUD.toggle() }
            },
            PaletteCommand(id: "app.sleepAgents", title: "Sleep Idle Agents Now",
                           group: .app, icon: "moon.zzz", keywords: "memory cpu acp hibernate") {
                guard let sessionRef else { return }
                let n = sessionRef.controller.sleepIdleAgentsNow()
                sessionRef.controller.showToast(n > 0 ? "Put \(n) idle agent\(n == 1 ? "" : "s") to sleep" : "No idle agents running", icon: "moon.zzz")
            },
            PaletteCommand(id: "app.attach", title: "Attach Folder…", group: .app, icon: "folder.badge.plus", shortcut: "⌘O",
                           keywords: "workspace open directory") { sessionRef?.chooseWorkspaceFolder() },
            PaletteCommand(id: "app.sidebar", title: c.preferences.sidebarVisible ? "Hide Sidebar" : "Show Sidebar",
                           group: .app, icon: "sidebar.left", shortcut: "⌘B", keywords: "toggle") { sessionRef?.toggleSidebar() },
            PaletteCommand(id: "app.terminal", title: c.preferences.terminalVisible ? "Hide Terminal" : "Show Terminal",
                           group: .app, icon: "terminal", shortcut: "⌃`", keywords: "toggle shell console pty") { sessionRef?.toggleTerminal() },
            PaletteCommand(id: "app.focusComposer", title: "Focus Composer", group: .app, icon: "text.cursor", shortcut: "⌘K",
                           keywords: "prompt chat input ask") { sessionRef?.focusComposer() },
            PaletteCommand(id: "app.searchBlocks", title: "Search Blocks…", group: .app, icon: "magnifyingglass", shortcut: "⌘F",
                           keywords: "find") { sessionRef?.openPalette(.blocks) },
        ]
        if c.activeCanvas?.workspacePath != nil {
            out.append(PaletteCommand(id: "app.terminalCd", title: "Open Canvas Folder in Terminal Pane", group: .app,
                                      icon: "terminal.fill", keywords: "cd shell") { sessionRef?.showTerminal(cdToWorkspace: true) })
            out.append(PaletteCommand(id: "app.reveal", title: "Reveal Canvas Folder in Finder", group: .app, icon: "folder") {
                if let id = sessionRef?.activeCanvasId { sessionRef?.controller.revealWorkspace(id) }
            })
        }
        for mode in AppearanceMode.allCases {
            out.append(PaletteCommand(id: "app.appearance.\(mode.rawValue)", title: "Appearance: \(mode.label)",
                                      subtitle: c.preferences.appearance == mode ? "Current" : nil, group: .app,
                                      icon: mode == .dark ? "moon" : (mode == .light ? "sun.max" : "circle.lefthalf.filled"),
                                      keywords: "theme dark light mode") {
                sessionRef?.controller.updatePreferences { $0.appearance = mode }
                AppDelegate.shared?.refreshWindowAppearance()
            })
        }
        for cmd in c.controller.preferences.quickCommands {
            out.append(PaletteCommand(
                id: "cmd.quick.\(cmd.id.uuidString)",
                title: "/\(cmd.trigger) — \(cmd.title)",
                group: .app,
                icon: "command",
                keywords: "quick command slash template \(cmd.trigger)"
            ) {
                guard let sessionRef else { return }
                let existing = sessionRef.composerDraftText
                sessionRef.composerDraftText = cmd.expand(input: existing, selection: nil)
                sessionRef.focusComposer()
            })
        }
        return out
    }

    private func canvasCommands(_ c: WindowSession) -> [PaletteCommand] {
        guard let doc = c.activeCanvas else { return [] }
        weak var sessionRef = c
        var out: [PaletteCommand] = [
            PaletteCommand(id: "canvas.pin", title: doc.isPinned ? "Unpin Canvas" : "Pin Canvas", group: .canvas,
                           icon: doc.isPinned ? "pin.slash" : "pin", keywords: "favorite") {
                sessionRef?.controller.setPinned(doc.id, !doc.isPinned)
            },
            PaletteCommand(id: "canvas.archive", title: doc.isArchived ? "Unarchive Canvas" : "Archive Canvas", group: .canvas,
                           icon: "archivebox", keywords: "hide") { sessionRef?.setArchived(doc.id, !doc.isArchived) },
            PaletteCommand(id: "canvas.copyMarkdown", title: "Copy Canvas as Markdown", group: .canvas, icon: "doc.on.doc",
                           keywords: "export clipboard") { sessionRef?.copyCanvasMarkdown() },
        ]
        for policy in PermissionPolicy.allCases {
            out.append(PaletteCommand(
                id: "canvas.permission.\(policy.rawValue)",
                title: "Permissions: \(policy.shortLabel)",
                subtitle: doc.permissionPolicy == policy ? "Current · \(policy.longLabel)" : policy.longLabel,
                group: .canvas,
                icon: policy.iconName,
                keywords: "permission policy auto turbo default review ask"
            ) {
                sessionRef?.setPolicy(policy)
                sessionRef?.controller.updatePreferences { $0.defaultPermissionPolicy = policy }
            })
        }
        if c.isPageMode {
            out.append(PaletteCommand(id: "canvas.back", title: "Back to Canvas", group: .canvas, icon: "arrow.down.right.and.arrow.up.left",
                                      shortcut: "esc") { sessionRef?.exitPage() })
        } else {
            out += [
                PaletteCommand(id: "canvas.fit", title: "Fit All", group: .canvas, icon: "arrow.up.left.and.arrow.down.right", shortcut: "⌘1",
                               keywords: "zoom overview") { sessionRef?.fitAll() },
                PaletteCommand(id: "canvas.tidy", title: "Tidy Tree", group: .canvas, icon: "rectangle.3.group", shortcut: "⌘⇧L",
                               keywords: "layout arrange") { sessionRef?.tidy() },
                PaletteCommand(id: "canvas.actual", title: "Actual Size", group: .canvas, icon: "1.magnifyingglass", shortcut: "⌘0",
                               keywords: "zoom reset 100%") { sessionRef?.resetZoom() },
                PaletteCommand(id: "canvas.zoomIn", title: "Zoom In", group: .canvas, icon: "plus.magnifyingglass", shortcut: "⌘=") {
                    AppDelegate.shared?.zoomIn(nil)
                },
                PaletteCommand(id: "canvas.zoomOut", title: "Zoom Out", group: .canvas, icon: "minus.magnifyingglass", shortcut: "⌘-") {
                    AppDelegate.shared?.zoomOut(nil)
                },
                PaletteCommand(id: "canvas.undo",
                               title: c.controller.undoLabel(in: c.activeCanvasId).map { "Undo \($0)" } ?? "Undo",
                               group: .canvas, icon: "arrow.uturn.backward",
                               shortcut: "⌘Z", keywords: "revert restore ⌃Z") { sessionRef?.undoCanvas() },
                PaletteCommand(id: "canvas.redo",
                               title: c.controller.redoLabel(in: c.activeCanvasId).map { "Redo \($0)" } ?? "Redo",
                               group: .canvas, icon: "arrow.uturn.forward",
                               shortcut: "⌘⇧Z", keywords: "redo ⌃Y ⌃⇧Z") { sessionRef?.redoCanvas() },
                PaletteCommand(id: "canvas.selectAll", title: "Select All Cards", group: .canvas, icon: "checkmark.square.on.square",
                               shortcut: "⌘A", keywords: "multi select marquee") { sessionRef?.selectAllBlocks() },
                PaletteCommand(id: "canvas.askBoth", title: "Ask Both Agents (Antigravity + Claude)",
                               group: .canvas, icon: "rectangle.split.2x1", keywords: "dual parallel compare") {
                    guard let sessionRef else { return }
                    let draft = sessionRef.composerDraftText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !draft.isEmpty {
                        sessionRef.composerDraftText = ""
                        _ = sessionRef.submitDualPrompt(draft, parentId: sessionRef.selectedBlockId)
                    } else {
                        sessionRef.focusComposer()
                        sessionRef.controller.showToast("Type a prompt then click Both", icon: "rectangle.split.2x1")
                    }
                },
            ]
            if c.selectedBlockIds.count >= 2 {
                out.append(PaletteCommand(id: "canvas.merge", title: "Merge Selected Cards with AI", group: .canvas,
                                          icon: "sparkles.rectangle.stack", keywords: "combine summarize") {
                    guard let sessionRef else { return }
                    sessionRef.mergeSelectedBlocks(instruction: "Synthesize and merge these selected cards into one clear summary.",
                                                   keepOriginals: true, agent: sessionRef.composerAgent, model: nil, effort: nil)
                })
                out.append(PaletteCommand(id: "canvas.combine", title: "Quick Combine Selected Cards", group: .canvas,
                                          icon: "arrow.triangle.merge", keywords: "concatenate local instant") {
                    sessionRef?.quickCombineSelectedBlocks(keepOriginals: true)
                })
            }
        }
        let focusId = c.pageBlockId ?? c.selectedBlockId
        if let id = focusId, let block = c.activeCanvas?.block(id) {
            if !c.isPageMode {
                out.append(PaletteCommand(id: "canvas.open", title: "Open Selected Card", subtitle: WorkspaceController.title(from: block.promptText), group: .canvas,
                                          icon: "rectangle.expand.vertical", shortcut: "↩") { sessionRef?.enterPage(id) })
            }
            if block.status.isActive {
                out.append(PaletteCommand(id: "canvas.stop", title: "Stop Streaming", group: .canvas, icon: "stop.circle", shortcut: "⌘.") {
                    sessionRef?.stopBlock(id)
                })
            }
            if block.customWidth != nil {
                out.append(PaletteCommand(id: "canvas.resetWidth", title: "Reset Selected Card Width", group: .canvas,
                                          icon: "arrow.left.and.right", keywords: "resize default 360") { sessionRef?.resetBlockWidth(id) })
            }
            for color in CardColor.allCases {
                out.append(PaletteCommand(id: "canvas.color.\(color.rawValue)",
                                          title: color == .default ? "Card Color: Default (no tint)" : "Card Color: \(color.label)",
                                          subtitle: block.cardColor == color ? "Current" : nil,
                                          group: .canvas, icon: "paintpalette", swatch: color, keywords: "tint colour") {
                    sessionRef?.setCardColor(id, color: color)
                })
            }
            if !block.status.isActive {
                for target in AgentProvider.allCases where target != block.agent {
                    out.append(PaletteCommand(id: "canvas.handoff.\(target.rawValue)", title: "Continue with \(target.displayName)",
                                              subtitle: WorkspaceController.title(from: block.promptText),
                                              group: .canvas, agentIcon: target, keywords: "switch handoff review cross-agent") {
                        sessionRef?.prepareAgentHandoff(from: id, to: target)
                    })
                }
            }
            if block.cardColor != .default, (c.activeCanvas?.subtreeIds(of: id).count ?? 1) > 1 {
                out.append(PaletteCommand(id: "canvas.colorBranch", title: "Apply \(block.cardColor.label) to Branch", group: .canvas,
                                          icon: "arrow.triangle.branch", swatch: block.cardColor, keywords: "card color descendants") {
                    sessionRef?.setCardColor(id, color: block.cardColor, includeDescendants: true)
                })
            }
        }
        return out
    }

    private func agentCommands(_ c: WindowSession) -> [PaletteCommand] {
        weak var sessionRef = c
        var out: [PaletteCommand] = []
        for p in AgentProvider.allCases {
            let state = c.agents.state(p)
            out.append(PaletteCommand(id: "agent.use.\(p.rawValue)", title: "Use \(p.displayName) for New Prompts",
                                      subtitle: c.composerAgent == p ? "Current" : nil, group: .agents, agentIcon: p,
                                      keywords: "switch agent provider") { sessionRef?.setCanvasDefaultAgent(p) })
            if let option = c.agents.catalog(p).modelOption {
                let current = c.preferences.defaultModels[p.rawValue] ?? option.currentValue
                for choice in option.options {
                    out.append(PaletteCommand(id: "agent.model.\(p.rawValue).\(choice.value)",
                                              title: "Switch Model: \(choice.name)",
                                              subtitle: p.displayName + (choice.value == current ? " · Current" : ""),
                                              group: .agents, agentIcon: p,
                                              keywords: "\(choice.value) \(choice.description ?? "")") {
                        sessionRef?.controller.rememberComposerChoice(agent: p, model: choice.value, effort: nil)
                        sessionRef?.setCanvasDefaultAgent(p)
                        sessionRef?.controller.showToast("\(p.displayName) · \(choice.name)", icon: "cpu")
                    })
                }
            }
            out.append(PaletteCommand(id: "agent.test.\(p.rawValue)", title: "Test \(p.displayName) Connection", group: .agents,
                                      icon: "bolt.horizontal.circle", keywords: "ping check status") { sessionRef?.controller.testAgentConnection(p) })
            out.append(PaletteCommand(id: "agent.restart.\(p.rawValue)", title: "Restart \(p.displayName)", group: .agents,
                                      icon: "arrow.clockwise.circle", keywords: "reconnect relaunch") { sessionRef?.controller.restartAgent(p) })
            if case .authNeeded = state {
                out.append(PaletteCommand(id: "agent.signin.\(p.rawValue)", title: "Sign in to \(p.displayName)…", group: .agents,
                                          icon: "person.crop.circle.badge.checkmark", keywords: "login auth") { sessionRef?.controller.signIn(p) })
            }
        }
        return out
    }

    private func canvasListCommands(_ c: WindowSession) -> [PaletteCommand] {
        weak var sessionRef = c
        return c.controller.summaries.filter { $0.id != c.activeCanvasId && !$0.isArchived }.map { s in
            PaletteCommand(id: "canvas.jump.\(s.id.uuidString)", title: "Jump to Canvas: \(s.title)",
                           subtitle: s.workspacePath.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "\(s.blockCount) blocks",
                           group: .canvases, icon: "square.on.square") { sessionRef?.selectCanvas(s.id) }
        }
    }

    private func blockCommands(_ c: WindowSession) -> [PaletteCommand] {
        guard let doc = c.activeCanvas else { return [] }
        weak var sessionRef = c
        let ordered = doc.blocks.sorted { $0.createdAt > $1.createdAt }
        return ordered.map { b in
            let title = WorkspaceController.title(from: b.promptText)
            let preview = MarkdownParser.plainPreview(b.responseMarkdown, limit: 90)
            return PaletteCommand(id: "block.\(b.id.uuidString)", title: title,
                                  subtitle: preview.isEmpty ? String(b.promptText.prefix(90)) : preview,
                                  group: .blocks, agentIcon: b.agent,
                                  keywords: b.promptText + " " + String(b.responseMarkdown.prefix(4000))) {
                guard let sessionRef else { return }
                if sessionRef.isPageMode {
                    if sessionRef.pageBlockId != b.id { sessionRef.navigatePage(to: b.id, forward: true) }
                } else {
                    sessionRef.select(b.id)
                    sessionRef.centerOn(b.id, animated: true)
                }
            }
        }
    }
}

// MARK: - View

struct CommandPaletteView: View {
    @EnvironmentObject var session: WindowSession
    @ObservedObject var model: CommandPaletteModel
    @FocusState private var fieldFocused: Bool

    static let width: CGFloat = 540
    static let maxHeight: CGFloat = 420
    private static let rowHeight: CGFloat = 36
    private static let headerHeight: CGFloat = 26
    private static let searchHeight: CGFloat = 50
    private static let footerHeight: CGFloat = 30

    private var showsHeaders: Bool { model.query.trimmingCharacters(in: .whitespaces).isEmpty }

    private var listHeight: CGFloat {
        let rows = CGFloat(model.results.count) * Self.rowHeight
        let headers = showsHeaders ? CGFloat(Set(model.results.map(\.group)).count) * Self.headerHeight : 0
        let content = max(rows + headers + 8, model.results.isEmpty ? 64 : 0)
        return min(content, Self.maxHeight - Self.searchHeight - Self.footerHeight - 2)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: model.scope == .blocks ? "text.magnifyingglass" : "command")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
                TextField(model.scope == .blocks ? "Search blocks on this canvas…" : "Type a command or search…",
                          text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.textPrimary)
                    .focused($fieldFocused)
                if model.scope == .blocks {
                    Text("Blocks")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(Theme.accent.opacity(0.14)))
                }
            }
            .padding(.horizontal, 16)
            .frame(height: Self.searchHeight)

            Rectangle().fill(Theme.hairline).frame(height: 1)

            if model.results.isEmpty {
                Text(model.scope == .blocks && session.activeCanvas?.blocks.isEmpty != false ? "No blocks on this canvas yet"
                                                                                              : "No matches")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(maxWidth: .infinity)
                    .frame(height: listHeight)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(model.results.enumerated()), id: \.element.id) { index, cmd in
                                if showsHeaders && (index == 0 || model.results[index - 1].group != cmd.group) {
                                    PopoverSectionHeader(title: cmd.group.title)
                                        .frame(height: Self.headerHeight, alignment: .bottomLeading)
                                }
                                PaletteRow(command: cmd, isHighlighted: index == model.highlighted,
                                           showsGroup: !showsHeaders) {
                                    model.highlighted = index
                                    model.run(cmd)
                                }
                                .id(cmd.id)
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                    }
                    .frame(height: listHeight)
                    .onChange(of: model.highlighted) { _, i in
                        guard model.results.indices.contains(i) else { return }
                        proxy.scrollTo(model.results[i].id, anchor: nil)
                    }
                    .onChange(of: model.query) { _, _ in
                        if let first = model.results.first { proxy.scrollTo(first.id, anchor: .top) }
                    }
                }
            }

            Rectangle().fill(Theme.hairline).frame(height: 1)
            HStack(spacing: 14) {
                hint("↑↓", "navigate")
                hint("↩", "run")
                hint("esc", "close")
                Spacer()
                Text("\(model.results.count) result\(model.results.count == 1 ? "" : "s")")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 14)
            .frame(height: Self.footerHeight)
        }
        .frame(width: Self.width)
        .background(Theme.popoverBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.popoverBorder))
        .shadow(color: .black.opacity(0.28), radius: 30, y: 14)
        .onAppear { DispatchQueue.main.async { fieldFocused = true } }
        .onChange(of: model.scope) { _, _ in fieldFocused = true }
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.subtleFill))
            Text(label).font(.system(size: 10.5))
        }
        .foregroundStyle(Theme.textTertiary)
    }
}

private struct PaletteRow: View {
    let command: PaletteCommand
    let isHighlighted: Bool
    let showsGroup: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                leading.frame(width: 18, height: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(command.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    if let sub = command.subtitle, !sub.isEmpty {
                        Text(sub)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if showsGroup {
                    Text(command.group.title)
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textTertiary)
                }
                if let shortcut = command.shortcut {
                    Text(shortcut)
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Theme.subtleFill))
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHighlighted ? Theme.popoverSelected : (hovering ? Theme.popoverHover : .clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }

    @ViewBuilder private var leading: some View {
        if let swatch = command.swatch {
            if swatch == .default {
                Circle().strokeBorder(Theme.textTertiary, lineWidth: 1).frame(width: 12, height: 12)
            } else {
                Circle().fill(Theme.cardSwatch(swatch)).frame(width: 12, height: 12)
            }
        } else if let agent = command.agentIcon {
            AgentIconView(provider: agent, size: 14)
        } else {
            Image(systemName: command.icon)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textSecondary)
        }
    }
}

// MARK: - Toast

struct ToastPill: View {
    let toast: WorkspaceController.Toast

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: toast.icon)
                .foregroundStyle(toast.isError ? Theme.danger : Theme.success)
            Text(toast.text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(2)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Capsule().fill(.regularMaterial))
        .overlay(Capsule().strokeBorder(toast.isError ? Theme.danger.opacity(0.4) : Theme.cardBorder))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
    }
}
