import AppKit
import SwiftUI

/// Reusable composer: growing text box + Model / Permission pickers + Circular Send / Stop.
struct PromptComposerView: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    @EnvironmentObject var agents: AgentManager

    var placeholder: String
    var isStreaming: Bool
    var actionTitle: String
    var actionIcon: String
    var initialAgent: AgentProvider
    var compact: Bool = false
    var autofocus: Bool = true
    var syncWithCanvasAgent: Bool = false
    var showPermissionPicker: Bool = true
    var showAttachButton: Bool = true
    /// The primary composer for the current mode takes focus on ⌘K.
    var respondsToFocusShortcut: Bool = false
    var externalText: Binding<String>? = nil
    var dockToggleTitle: String? = nil
    var dockToggleIcon: String? = nil
    var dockToggleHelp: String? = nil
    var onToggleDock: (() -> Void)? = nil
    var onSubmitBoth: ((String) -> Void)? = nil
    var onSubmit: (String, AgentProvider, String?, String?) -> Void
    var onStop: () -> Void

    @State private var internalText = ""
    @State private var height: CGFloat = 22
    @State private var agent: AgentProvider = .antigravity
    @State private var model: String?
    @State private var effort: String?
    @State private var configured = false
    @State private var activeToken: ComposerActiveToken? = nil
    @State private var suggestions: [ComposerSuggestion] = []
    @State private var historyCursor: Int? = nil
    @State private var preRecallDraft: String = ""

    private var activeText: String { externalText?.wrappedValue ?? internalText }
    private var textBinding: Binding<String> { externalText ?? $internalText }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            if !suggestions.isEmpty {
                autocompleteBar
            }

            attachmentsAndQueueStrip

            ZStack(alignment: .topLeading) {
                if activeText.isEmpty {
                    Text(placeholder)
                        .font(Theme.font(14))
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.leading, 4)
                        .padding(.top, 1)
                        .allowsHitTesting(false)
                }
                ComposerTextView(text: textBinding, height: $height, autofocus: autofocus,
                                 sendWithCommandReturn: controller.preferences.sendWithCommandReturn,
                                 focusToken: respondsToFocusShortcut ? session.focusComposerToken : nil,
                                 isRecallingHistory: historyCursor != nil,
                                 onHistoryUp: recallHistoryUp,
                                 onHistoryDown: recallHistoryDown,
                                 onStashShortcut: handleStashShortcut,
                                 onSend: send)
                    .frame(height: min(max(height, 22), compact ? 120 : 200))
            }
            .onChange(of: activeText) { _, newValue in
                updateAutocomplete(for: newValue)
            }

            HStack(spacing: 6) {
                if showAttachButton {
                    Button { session.addDataInputs() } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Attach files or folders to Data")
                }

                UnifiedAgentModelPicker(
                    agent: agent,
                    model: model,
                    effort: effort,
                    onSelectAgent: { select(agent: $0) },
                    onSelectModel: { model = $0; controller.rememberComposerChoice(agent: agent, model: $0, effort: nil) },
                    onSelectEffort: { effort = $0; controller.rememberComposerChoice(agent: agent, model: nil, effort: $0) },
                    onSelectChoice: { chosenAgent, chosenModel, chosenEffort in
                        selectChoice(agent: chosenAgent, model: chosenModel, effort: chosenEffort)
                    }
                )

                dataPill

                Spacer(minLength: 4)

                if showPermissionPicker {
                    PermissionPolicyPicker()
                }

                if let onToggleDock, dockToggleTitle != nil || dockToggleIcon != nil {
                    Button(action: onToggleDock) {
                        Image(systemName: dockToggleIcon ?? "sidebar.right")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(dockToggleHelp ?? dockToggleTitle ?? "Toggle Chat Sidebar (⌘L)")
                }

                if !isStreaming, let onSubmitBoth {
                    Button(action: { sendBoth(onSubmitBoth) }) {
                        HStack(spacing: 4) {
                            HStack(spacing: -3) {
                                AgentIconView(provider: .antigravity, size: 10)
                                AgentIconView(provider: .claude, size: 10)
                            }
                            Text("Both").font(Theme.font(11.5, weight: .medium))
                        }
                        .foregroundStyle(canSend ? Theme.textPrimary : Theme.textTertiary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Theme.subtleFill))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .help("Ask Both Antigravity and Claude in parallel side-by-side cards")
                }

                actionButton
            }
        }
        .padding(.horizontal, compact ? 12 : 14)
        .padding(.vertical, compact ? 10 : 12)
        .background(
            RoundedRectangle(cornerRadius: compact ? 15 : 16, style: .continuous)
                .fill(Theme.composerSurface)
                .shadow(color: .black.opacity(0.18), radius: 14, y: 4)
        )
        .overlay(
            RoundedRectangle(cornerRadius: compact ? 15 : 16, style: .continuous)
                .strokeBorder(Theme.composerBorder, lineWidth: 1)
        )
        // Finder files dropped on the composer are linked into this canvas's Data panel.
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            session.attachDroppedFiles(files)
            return true
        }
        .onAppear {
            guard !configured else { return }
            configured = true
            select(agent: initialAgent, propagate: false)
        }
        .onChange(of: session.composerAgent) { _, newAgent in
            guard syncWithCanvasAgent, newAgent != agent else { return }
            select(agent: newAgent, propagate: false)
        }
        .onChange(of: session.agentHandoffRequest) { _, req in
            guard let req, respondsToFocusShortcut, req.agent != agent else { return }
            select(agent: req.agent, propagate: false)
        }
        .onChange(of: agents.catalogs[agent]) { _, _ in fillMissingDefaults() }
        // Model/effort choices are sticky per provider, so every composer on that provider follows along.
        .onChange(of: controller.preferences.defaultModels[agent.rawValue]) { _, v in if let v, v != model { model = v } }
        .onChange(of: controller.preferences.defaultEfforts[agent.rawValue]) { _, v in if let v, v != effort { effort = v } }
    }

    /// "N data" indicator: how many attached Data items the agent will see (opens the Data panel).
    @ViewBuilder private var dataPill: some View {
        let count = session.activeCanvas?.dataItems.filter(\.includeInContext).count ?? 0
        if count > 0 {
            Button { session.openRightPane(.data) } label: {
                HStack(spacing: 3) {
                    Image(systemName: "cylinder.split.1x2").font(.system(size: 9.5, weight: .semibold))
                    Text("\(count)").font(Theme.font(10.5, weight: .semibold).monospacedDigit())
                }
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Capsule().fill(Theme.subtleFill))
            }
            .buttonStyle(.plain)
            .help("\(count) Data item\(count == 1 ? "" : "s") included in this canvas's context")
        }
    }

    // MARK: Actions

    private var hasQueuedAttachments: Bool {
        !session.pendingReviewComments.isEmpty || !session.pendingCitations.isEmpty
    }

    private var canSend: Bool {
        !activeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hasQueuedAttachments
    }

    private func buildFormattedPrompt(from raw: String) -> String {
        let reviews = session.pendingReviewComments
        let cites = session.pendingCitations
        let refs = ComposerMentionParser.extractReferencedFiles(from: raw)
        session.pendingReviewComments.removeAll()
        session.pendingCitations.removeAll()
        return ComposerPromptFormatter.format(
            prompt: raw,
            reviewComments: reviews,
            citations: cites,
            referencedFiles: refs
        )
    }

    private func send() {
        guard canSend else { return }
        if isStreaming {
            queueCurrentPrompt()
            return
        }
        let raw = activeText
        if let cid = session.activeCanvasId {
            controller.promptStash.recordHistory(raw, for: cid)
        }
        historyCursor = nil
        preRecallDraft = ""
        textBinding.wrappedValue = ""
        suggestions = []
        activeToken = nil
        onSubmit(buildFormattedPrompt(from: raw), agent, model, effort)
    }

    private func queueCurrentPrompt() {
        guard canSend, let cid = session.activeCanvasId else { return }
        let raw = activeText
        controller.promptStash.recordHistory(raw, for: cid)
        historyCursor = nil
        preRecallDraft = ""
        textBinding.wrappedValue = ""
        suggestions = []
        activeToken = nil
        let parentId = session.pageBlockId ?? session.selectedBlockId
        controller.enqueuePrompt(
            buildFormattedPrompt(from: raw),
            in: cid,
            parentBlockId: parentId,
            agent: agent,
            model: model,
            effort: effort
        )
    }

    private func steerCurrentPrompt() {
        guard canSend, let cid = session.activeCanvasId,
              let targetId = session.activeCanvas?.blocks.last(where: { $0.status.isActive })?.id else { return }
        let raw = activeText
        controller.promptStash.recordHistory(raw, for: cid)
        historyCursor = nil
        preRecallDraft = ""
        textBinding.wrappedValue = ""
        suggestions = []
        activeToken = nil
        controller.steerActiveBlock(
            in: cid,
            blockId: targetId,
            text: buildFormattedPrompt(from: raw),
            agent: agent,
            model: model,
            effort: effort
        )
    }

    private func sendBoth(_ handler: (String) -> Void) {
        guard canSend, !isStreaming else { return }
        let raw = activeText
        if let cid = session.activeCanvasId {
            controller.promptStash.recordHistory(raw, for: cid)
        }
        historyCursor = nil
        preRecallDraft = ""
        textBinding.wrappedValue = ""
        suggestions = []
        activeToken = nil
        handler(buildFormattedPrompt(from: raw))
    }

    // MARK: Wave 3 Composer UI Strips & Autocomplete

    @ViewBuilder private var attachmentsAndQueueStrip: some View {
        let cid = session.activeCanvasId
        let queued = cid.flatMap { controller.queuedPrompts[$0] } ?? []
        let stashed = (activeText.isEmpty ? cid.flatMap { controller.promptStash.stashes[$0] } : nil)

        if !queued.isEmpty || stashed != nil || !session.pendingReviewComments.isEmpty || !session.pendingCitations.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if let cid, stashed != nil {
                        HStack(spacing: 4) {
                            Button {
                                if let popped = controller.promptStash.popStash(for: cid) {
                                    textBinding.wrappedValue = popped
                                }
                            } label: {
                                Label("Restore Stash (⌘S)", systemImage: "tray.and.arrow.up")
                                    .font(Theme.font(10.5, weight: .medium))
                            }
                            .buttonStyle(.plain)
                            Button { controller.promptStash.clearStash(for: cid) } label: {
                                Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold))
                            }
                            .buttonStyle(.plain)
                        }
                        .foregroundStyle(Theme.textPrimary)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Capsule().fill(Theme.subtleFill))
                    }

                    ForEach(session.pendingReviewComments) { rc in
                        let name = URL(fileURLWithPath: rc.filePath).lastPathComponent + (rc.lineNumber.map { ":\($0)" } ?? "")
                        chipPill(label: name, icon: "text.bubble", accent: true) {
                            session.pendingReviewComments.removeAll { $0.id == rc.id }
                        }
                    }

                    ForEach(session.pendingCitations) { c in
                        chipPill(label: c.sourceTitle, icon: "quote.opening", accent: false) {
                            session.pendingCitations.removeAll { $0.id == c.id }
                        }
                    }

                    if let cid {
                        ForEach(Array(queued.enumerated()), id: \.element.id) { idx, q in
                            chipPill(label: "Queue #\(idx + 1): \(WorkspaceController.title(from: q.text))", icon: "clock", accent: false) {
                                controller.removeQueuedPrompt(q.id, in: cid)
                            }
                        }
                    }
                }
            }
        }
    }

    private func chipPill(label: String, icon: String, accent: Bool, onRemove: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 9.5, weight: .semibold))
            Text(label).font(Theme.font(10.5, weight: .medium)).lineLimit(1)
            Button(action: onRemove) {
                Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold))
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(accent ? Theme.accent : Theme.textSecondary)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Capsule().fill(accent ? Theme.accent.opacity(0.12) : Theme.subtleFill))
    }

    private var autocompleteBar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(suggestions.prefix(6)) { s in
                Button { applySuggestion(s) } label: {
                    HStack(spacing: 7) {
                        Image(systemName: s.icon)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.accent)
                            .frame(width: 14)
                        Text(s.title)
                            .font(Theme.font(11.5, weight: .medium))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        Text(s.subtitle)
                            .font(Theme.font(10.5))
                            .foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.popoverHover.opacity(0.6)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.popoverBackground))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.popoverBorder))
    }

    private func updateAutocomplete(for draft: String) {
        guard let token = ComposerMentionParser.activeToken(in: draft) else {
            activeToken = nil
            suggestions = []
            return
        }
        activeToken = token
        let q = token.query.lowercased()
        var out: [ComposerSuggestion] = []

        switch token.kind {
        case .mention:
            if let ws = session.activeCanvas?.workspacePath {
                let allPaths = Array(Set(WorkspaceFileIndex.shared.indexSync(for: ws).values.flatMap { $0 })).sorted()
                let matching = q.isEmpty ? Array(allPaths.prefix(6)) : allPaths.filter { $0.lowercased().contains(q) }.prefix(6).map { $0 }
                for f in matching {
                    out.append(ComposerSuggestion(
                        id: "file:\(f)",
                        title: "@\(f)",
                        subtitle: "Workspace file",
                        icon: "doc.text",
                        payload: .filePath(f)
                    ))
                }
            }
            if let blocks = session.activeCanvas?.blocks {
                for b in blocks where !b.promptText.isEmpty {
                    let t = WorkspaceController.title(from: b.promptText)
                    if q.isEmpty || t.lowercased().contains(q) {
                        out.append(ComposerSuggestion(
                            id: "card:\(b.id.uuidString)",
                            title: t,
                            subtitle: b.agent.displayName + " card",
                            icon: "rectangle.on.rectangle",
                            payload: .cardTitle(id: b.id, title: t)
                        ))
                    }
                    if out.count >= 8 { break }
                }
            }
        case .slash:
            for cmd in controller.preferences.quickCommands {
                if q.isEmpty || cmd.trigger.lowercased().contains(q) || cmd.title.lowercased().contains(q) {
                    out.append(ComposerSuggestion(
                        id: "cmd:\(cmd.id.uuidString)",
                        title: "/\(cmd.trigger)",
                        subtitle: cmd.title,
                        icon: "command",
                        payload: .quickCommand(cmd)
                    ))
                }
            }
        case .skill:
            let items = ProjectKnowledgeEngine.scanUserGlobalSkills()
            for item in items where item.kind == .skill {
                if q.isEmpty || item.title.lowercased().contains(q) {
                    out.append(ComposerSuggestion(
                        id: "skill:\(item.id)",
                        title: "$\(item.title)",
                        subtitle: "Skill",
                        icon: "sparkles",
                        payload: .skill(name: item.title, content: item.content)
                    ))
                }
            }
        }
        suggestions = Array(out.prefix(8))
    }

    private func applySuggestion(_ suggestion: ComposerSuggestion) {
        guard let token = activeToken else { return }
        switch suggestion.payload {
        case .filePath(let path):
            textBinding.wrappedValue = ComposerMentionParser.replacingActiveToken(in: activeText, token: token, with: "@\(path) ")
        case .cardTitle(let id, let title):
            session.focusedSelectionContextIds.insert(id)
            textBinding.wrappedValue = ComposerMentionParser.replacingActiveToken(in: activeText, token: token, with: "@\"\(title)\" ")
        case .quickCommand(let cmd):
            let stripped = ComposerMentionParser.replacingActiveToken(in: activeText, token: token, with: "")
            textBinding.wrappedValue = cmd.expand(input: stripped, selection: nil)
        case .skill(let name, _):
            textBinding.wrappedValue = ComposerMentionParser.replacingActiveToken(in: activeText, token: token, with: "$\(name) ")
        }
        activeToken = nil
        suggestions = []
    }

    private func recallHistoryUp() {
        guard let cid = session.activeCanvasId else { return }
        let hist = controller.promptStash.history(for: cid)
        guard !hist.isEmpty else { return }
        if let cursor = historyCursor {
            let next = max(0, cursor - 1)
            historyCursor = next
            textBinding.wrappedValue = hist[next]
        } else {
            preRecallDraft = activeText
            let next = hist.count - 1
            historyCursor = next
            textBinding.wrappedValue = hist[next]
        }
    }

    private func recallHistoryDown() {
        guard let cid = session.activeCanvasId, let cursor = historyCursor else { return }
        let hist = controller.promptStash.history(for: cid)
        if cursor + 1 < hist.count {
            let next = cursor + 1
            historyCursor = next
            textBinding.wrappedValue = hist[next]
        } else {
            historyCursor = nil
            textBinding.wrappedValue = preRecallDraft
        }
    }

    private func handleStashShortcut() {
        guard let cid = session.activeCanvasId else { return }
        let trimmed = activeText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            if let restored = controller.promptStash.popStash(for: cid) {
                textBinding.wrappedValue = restored
                controller.showToast("Restored stashed draft", icon: "tray.and.arrow.up")
            }
        } else {
            controller.promptStash.stash(activeText, for: cid)
            textBinding.wrappedValue = ""
            controller.showToast("Stashed draft (⌘S to restore)", icon: "tray.and.arrow.down")
        }
    }

    private func select(agent newAgent: AgentProvider, propagate: Bool = true) {
        agent = newAgent
        model = controller.defaultModel(for: newAgent)
        effort = controller.defaultEffort(for: newAgent)
        if agents.catalog(newAgent).configOptions.isEmpty {
            agents.ensureCatalog(newAgent)
        }
        if propagate && syncWithCanvasAgent && session.composerAgent != newAgent {
            session.setCanvasDefaultAgent(newAgent)
        }
    }

    private func selectChoice(agent newAgent: AgentProvider, model newModel: String?, effort newEffort: String?) {
        agent = newAgent
        model = newModel ?? controller.defaultModel(for: newAgent)
        effort = newEffort ?? controller.defaultEffort(for: newAgent)
        controller.rememberComposerChoice(agent: newAgent, model: model, effort: effort)
        if agents.catalog(newAgent).configOptions.isEmpty {
            agents.ensureCatalog(newAgent)
        }
        if syncWithCanvasAgent && session.composerAgent != newAgent {
            session.setCanvasDefaultAgent(newAgent)
        }
    }

    private func fillMissingDefaults() {
        if model == nil { model = controller.defaultModel(for: agent) }
        if effort == nil { effort = controller.defaultEffort(for: agent) }
        // Drop selections the agent no longer offers.
        let cat = agents.catalog(agent)
        if let m = model, let opt = cat.modelOption, !opt.options.contains(where: { $0.value == m }) { model = opt.currentValue }
        if let e = effort, let opt = cat.effortOption, !opt.options.contains(where: { $0.value == e }) { effort = opt.currentValue }
    }

    @ViewBuilder private var actionButton: some View {
        if isStreaming {
            HStack(spacing: 6) {
                if canSend {
                    Button(action: steerCurrentPrompt) {
                        Text("Steer")
                            .font(Theme.font(11, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(Capsule().fill(Theme.subtleFill))
                    }
                    .buttonStyle(.plain)
                    .help("Stop current turn and redirect immediately")

                    Button(action: queueCurrentPrompt) {
                        Text("Queue")
                            .font(Theme.font(11, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(Capsule().fill(Theme.accent.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                    .help("Run automatically right after this turn finishes")
                }
                Button(action: onStop) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Theme.accent))
                }
                .buttonStyle(.plain)
                .help("Stop (⌘.)")
            }
        } else {
            Button(action: send) {
                Image(systemName: actionIcon)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(canSend ? Theme.sendButtonForeground : Theme.textTertiary)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(canSend ? Theme.sendButtonBackground : Theme.subtleFill))
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .help(actionTitle)
        }
    }
}

// MARK: - Growing NSTextView with Return-to-send

struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var autofocus: Bool
    var sendWithCommandReturn: Bool
    /// When non-nil and changed since the last update, the text view becomes first responder (⌘K).
    var focusToken: Int? = nil
    var isRecallingHistory: Bool = false
    var onHistoryUp: (() -> Void)? = nil
    var onHistoryDown: (() -> Void)? = nil
    var onStashShortcut: (() -> Void)? = nil
    var onSend: () -> Void

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        var lastFocusToken: Int?
        init(_ parent: ComposerTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
            recalcHeight(tv)
        }

        func recalcHeight(_ tv: NSTextView) {
            guard let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            lm.ensureLayout(for: tc)
            let h = lm.usedRect(for: tc).height + tv.textContainerInset.height * 2
            if abs(h - parent.height) > 0.5 {
                DispatchQueue.main.async { self.parent.height = h }
            }
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.moveUp(_:)),
               !textView.hasMarkedText(),
               (textView.string.isEmpty || parent.isRecallingHistory) {
                parent.onHistoryUp?()
                return true
            }
            if selector == #selector(NSResponder.moveDown(_:)),
               !textView.hasMarkedText(),
               parent.isRecallingHistory {
                parent.onHistoryDown?()
                return true
            }
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            if flags.contains(.shift) || flags.contains(.option) { return false } // newline
            if parent.sendWithCommandReturn { return false } // plain Return = newline in this mode
            parent.onSend()
            return true
        }
    }

    final class SendingTextView: NSTextView {
        var commandReturn: (() -> Void)?
        var commandStash: (() -> Void)?
        override func keyDown(with event: NSEvent) {
            if event.keyCode == 36 || event.keyCode == 76, event.modifierFlags.contains(.command), !hasMarkedText() {
                commandReturn?()
                return
            }
            if event.keyCode == 1, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.command], !hasMarkedText() {
                commandStash?()
                return
            }
            super.keyDown(with: event)
        }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if (event.keyCode == 36 || event.keyCode == 76), event.modifierFlags.contains(.command), window?.firstResponder === self {
                commandReturn?()
                return true
            }
            if event.keyCode == 1, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.command], window?.firstResponder === self {
                commandStash?()
                return true
            }
            return super.performKeyEquivalent(with: event)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let tv = SendingTextView()
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.font = Theme.nsFont(14)
        tv.textColor = .labelColor
        tv.textContainerInset = NSSize(width: 0, height: 2)
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        tv.string = text
        tv.commandReturn = { [weak coordinator = context.coordinator] in coordinator?.parent.onSend() }
        tv.commandStash = { [weak coordinator = context.coordinator] in coordinator?.parent.onStashShortcut?() }
        scroll.documentView = tv
        context.coordinator.lastFocusToken = focusToken

        if autofocus {
            DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? SendingTextView else { return }
        let targetFont = Theme.nsFont(14)
        if tv.font != targetFont { tv.font = targetFont }
        if tv.string != text, !tv.hasMarkedText() {
            tv.string = text
            context.coordinator.recalcHeight(tv)
        }
        tv.commandReturn = { [weak coordinator = context.coordinator] in coordinator?.parent.onSend() }
        tv.commandStash = { [weak coordinator = context.coordinator] in coordinator?.parent.onStashShortcut?() }
        if let token = focusToken, token != context.coordinator.lastFocusToken {
            context.coordinator.lastFocusToken = token
            DispatchQueue.main.async {
                guard let window = tv.window else { return }
                window.makeFirstResponder(tv)
                tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
            }
        } else if focusToken == nil {
            context.coordinator.lastFocusToken = nil
        }
    }
}
