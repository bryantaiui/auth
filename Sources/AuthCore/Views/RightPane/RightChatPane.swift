import AppKit
import SwiftUI

/// Docked linear chat for the active canvas. Selecting a card on the canvas scrolls here, and
/// "Locate on Canvas" pans the canvas to a message (two-way sync through `WindowSession`).
struct RightChatPane: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession

    enum Filter: String, CaseIterable { case all = "All Canvas", branch = "Selected Branch", selected = "Selected" }
    @State private var filter: Filter = .all

    var body: some View {
        VStack(spacing: 0) {
            scopeHeader
            Rectangle().fill(Theme.divider).frame(height: 1)
            feed
            if let doc = session.activeCanvas {
                let canvasPermissions = controller.permissions(forCanvas: doc.id)
                if !canvasPermissions.isEmpty {
                    VStack(spacing: 8) {
                        ForEach(canvasPermissions) { req in
                            PermissionBannerView(request: req, workspace: doc.workspacePath) { option in
                                controller.resolvePermission(req.id, optionId: option)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                }
            }
            composer
        }
    }

    private var selected: BlockNode? { session.selectedBlockId.flatMap { session.activeCanvas?.block($0) } }

    // MARK: Header

    private var scopeHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if !session.focusedSelectionContextIds.isEmpty {
                    Image(systemName: "sparkles").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.accent)
                    Text("Asking about \(session.focusedSelectionContextIds.count) selected cards")
                        .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Button { session.focusedSelectionContextIds.removeAll() } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear focused cards")
                } else if let selected {
                    Image(systemName: "arrow.turn.down.right").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.accent)
                    Text("Replying to:").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.textTertiary)
                    Text("“\(MarkdownParser.plainPreview(selected.promptText, limit: 40))”")
                        .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Button { session.select(nil) } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Start a new thread on the canvas instead")
                } else {
                    Image(systemName: "square.grid.3x3").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.accent)
                    Text(session.activeCanvas?.contextScope == .branchOnly ? "Canvas Chat (Branch Only)" : "Canvas Chat (Full Context)")
                        .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                }
                Spacer(minLength: 0)
            }
            Picker("", selection: $filter) {
                ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }

    // MARK: Feed

    private var messages: [BlockNode] {
        guard let doc = session.activeCanvas else { return [] }
        switch filter {
        case .all:
            return doc.blocks.sorted { $0.createdAt < $1.createdAt }
        case .branch:
            guard let id = session.selectedBlockId else { return [] }
            return doc.lineage(of: id)
        case .selected:
            let target = session.focusedSelectionContextIds.isEmpty ? session.selectedBlockIds : session.focusedSelectionContextIds
            return doc.blocks.filter { target.contains($0.id) }.sorted { $0.createdAt < $1.createdAt }
        }
    }

    private var emptyFeedMessage: String {
        switch filter {
        case .branch where session.selectedBlockId == nil:
            return "Select a card to see its branch."
        case .selected:
            return "Select one or more cards on the canvas to filter here."
        default:
            return "No messages yet — ask anything below. Every prompt here sees the whole canvas."
        }
    }

    private var feed: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if messages.isEmpty {
                        Text(emptyFeedMessage)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textTertiary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 40)
                    }
                    ForEach(messages) { b in
                        ChatMessageView(block: b, isSelected: b.id == session.selectedBlockId,
                                        isFlashing: session.flashBlockId == b.id)
                            .id(b.id)
                    }
                    Color.clear.frame(height: 1).id("chat-bottom")
                }
                .padding(12)
            }
            .onAppear { scrollToCurrent(proxy, animated: false) }
            .onChange(of: session.chatScrollRequest) { _, req in
                guard let id = req.blockId else { return }
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .top) }
            }
            .onChange(of: session.activeCanvas?.blocks.count) { old, new in
                if (new ?? 0) > (old ?? 0) { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("chat-bottom", anchor: .bottom) } }
            }
        }
    }

    private func scrollToCurrent(_ proxy: ScrollViewProxy, animated: Bool) {
        DispatchQueue.main.async {
            if let id = session.selectedBlockId { proxy.scrollTo(id, anchor: .top) } else { proxy.scrollTo("chat-bottom", anchor: .bottom) }
        }
    }

    // MARK: Composer

    private var composer: some View {
        let focusedCount = session.focusedSelectionContextIds.count
        let selected = focusedCount > 0 ? nil : self.selected
        let isStreaming = selected?.status.isActive ?? false
        let placeholder: String = {
            if focusedCount > 0 { return "Ask about \(focusedCount) selected cards…" }
            return selected == nil ? "Message this canvas…" : "Reply to the selected card…"
        }()
        let actionTitle = focusedCount > 0 ? "Ask" : (selected == nil ? "Send" : "Reply")
        return ObservedComposerDraft(draft: session.composerDraft) { textBinding in
            PromptComposerView(
                placeholder: placeholder,
                isStreaming: isStreaming,
                actionTitle: actionTitle,
                actionIcon: "arrow.up",
                initialAgent: selected?.agent ?? session.composerAgent,
                compact: true,
                autofocus: true,
                routingParentId: selected?.id,
                respondsToFocusShortcut: session.isChatDockedVisible && !session.isPageMode,
                externalText: textBinding,
                dockToggleTitle: "Bottom",
                dockToggleIcon: "dock.arrow.down.rectangle",
                dockToggleHelp: "Return chat to bottom bar (⌘L)",
                onToggleDock: { session.setChatDockMode(.bottomPill) },
                onSubmitBoth: { text in
                    _ = session.submitDualPrompt(text, parentId: selected?.id)
                },
                onSubmit: { text, choice, raw in
                    if let id = session.submitPrompt(text, parentId: selected?.id, agent: choice?.provider ?? session.composerAgent, model: choice?.model, effort: choice?.effort,
                                               useAuto: choice == nil, routingText: raw),
                       !session.isPageMode {
                        session.centerOn(id, animated: true)
                    }
                },
                onStop: { if let selected { session.stopBlock(selected.id) } }
            )
        }
        .padding(10)
    }
}

/// One prompt/answer pair in the docked chat.
struct ChatMessageView: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    let block: BlockNode
    let isSelected: Bool
    let isFlashing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Spacer(minLength: 40)
                Text(block.promptText)
                    .font(Theme.font(13))
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                    .padding(.horizontal, 11).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.subtleFill))
            }
            HStack(spacing: 6) {
                AgentIconView(provider: block.agent, size: 13)
                Text(block.autoIntent == nil ? block.agent.displayName : "Auto · \(block.agent.displayName)").font(Theme.font(11, weight: .semibold)).foregroundStyle(Theme.agentColor(block.agent))
                if let m = block.modelName ?? block.modelId {
                    Text(m).font(Theme.font(10.5)).foregroundStyle(Theme.textTertiary).lineLimit(1)
                }
                StatusIndicator(status: block.status, isOccluded: controller.isAppOccluded)
                Spacer(minLength: 4)
                Button { session.locate(block.id) } label: {
                    Label("Locate", systemImage: "scope").font(.system(size: 10.5, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textTertiary)
                .help("Locate on Canvas")
            }
            if block.status.isActive, let buf = controller.streamingStore.buffer(for: block.id) {
                LiveStreamingChatBody(buffer: buf, block: block, workspace: session.activeCanvas?.workspacePath) {
                    session.restartAndRetryBlock(block.id)
                }
            } else if block.responseMarkdown.isEmpty {
                Text(block.errorMessage ?? "No response.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(block.status == .error ? Theme.danger : Theme.textTertiary)
            } else {
                MarkdownContentView(markdown: block.responseMarkdown, bodySize: 13, selectable: true,
                                    workspace: session.activeCanvas?.workspacePath)
                    .equatable()
            }
            if !block.toolCalls.isEmpty || !block.touchedFiles.isEmpty {
                HStack(spacing: 6) {
                    if !block.toolCalls.isEmpty { chip("\(block.toolCalls.count) tool\(block.toolCalls.count == 1 ? "" : "s")", "wrench.and.screwdriver") }
                    if !block.touchedFiles.isEmpty { chip("\(block.touchedFiles.count) file\(block.touchedFiles.count == 1 ? "" : "s")", "doc.text") }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(isFlashing ? Theme.accent.opacity(0.10) : (isSelected ? Theme.subtleFill : .clear)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(isSelected ? Theme.accent.opacity(0.35) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { session.select(block.id) }
        .animation(.easeOut(duration: 0.2), value: isFlashing)
    }

    private func chip(_ text: String, _ icon: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 9, weight: .semibold))
            Text(text).font(.system(size: 10.5, weight: .medium))
        }
        .foregroundStyle(Theme.textTertiary)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Capsule().fill(Theme.subtleFill))
    }
}

private struct LiveStreamingChatBody: View {
    @ObservedObject var buffer: StreamingBlockBuffer
    let block: BlockNode
    let workspace: String?
    let onRestart: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if buffer.responseMarkdown.isEmpty {
                Text(buffer.thinkingText.isEmpty ? "…" : "Thinking (\(buffer.thinkingText.count) chars)…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textTertiary)
            } else {
                MarkdownContentView(markdown: buffer.responseMarkdown, bodySize: 13, selectable: true,
                                    workspace: workspace, isStreaming: true)
                    .equatable()
            }
            if buffer.isStalled {
                StallWarningBanner(seconds: buffer.stalledSeconds, onRestart: onRestart)
            }
        }
    }
}
