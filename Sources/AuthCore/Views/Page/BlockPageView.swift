import AppKit
import SwiftUI

/// Isolated single-block Page: meta, prompt, thinking drawer, markdown answer, tools, permissions, composer.
struct BlockPageView: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    @EnvironmentObject var agents: AgentManager
    let blockId: UUID

    var body: some View {
        if let doc = session.activeCanvas, let block = doc.block(blockId) {
            let children = doc.children(of: block.id)
            VStack(spacing: 0) {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 22) {
                        PageMetaHeader(block: block)
                        PromptBlockView(text: block.promptText)
                        if block.status.isActive, let buf = controller.streamingStore.buffer(for: block.id) {
                            LiveStreamingPageBody(buffer: buf, block: block, workspace: doc.workspacePath) {
                                session.restartAndRetryBlock(block.id)
                            }
                        } else {
                            if !block.thinkingText.isEmpty {
                                ThinkingDrawer(text: block.thinkingText, isLive: false)
                            }
                            response(block)
                        }
                        if !block.toolCalls.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(block.toolCalls) { tool in
                                    ToolCallCardView(tool: tool, workspace: doc.workspacePath)
                                }
                            }
                        }
                        statusNotes(block)
                        if !children.isEmpty { branchChips(children) }
                    }
                    .frame(maxWidth: Theme.readingWidth, alignment: .leading)
                    .padding(.horizontal, 40)
                    .padding(.top, 30)
                    .padding(.bottom, 28)
                    .frame(maxWidth: .infinity)
                }
                bottomBar(block: block, doc: doc, hasChildren: !children.isEmpty)
            }
            .background(Theme.pageBackground)
        } else {
            Theme.pageBackground
        }
    }

    // MARK: Sections

    @ViewBuilder private func response(_ block: BlockNode) -> some View {
        if !block.responseMarkdown.isEmpty {
            MarkdownContentView(markdown: block.responseMarkdown, workspace: session.activeCanvas?.workspacePath)
        } else if block.status.isActive {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(block.status == .awaitingPermission ? "Waiting for your approval…" : "Waiting for \(block.agent.displayName)…")
                    .font(.system(size: 13)).foregroundStyle(Theme.textTertiary)
            }
        }
    }

    @ViewBuilder private func statusNotes(_ block: BlockNode) -> some View {
        if block.status == .error {
            ErrorCard(block: block)
        } else if let note = block.errorMessage {
            Label(note, systemImage: block.status == .cancelled ? "stop.circle" : "info.circle")
                .font(.system(size: 12.5)).foregroundStyle(Theme.textTertiary)
        } else if block.status == .cancelled {
            Label("Stopped.", systemImage: "stop.circle").font(.system(size: 12.5)).foregroundStyle(Theme.textTertiary)
        }
    }

    private func branchChips(_ children: [BlockNode]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(children.count == 1 ? "Continues in" : "\(children.count) branches from here")
                .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.textTertiary)
            ForEach(children) { child in
                Button { session.navigatePage(to: child.id, forward: true) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.turn.down.right").font(.system(size: 11))
                        AgentIconView(provider: child.agent, size: 12)
                        Text(child.promptText).lineLimit(1)
                        Spacer(minLength: 0)
                        StatusIndicator(status: child.status)
                    }
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.subtleFill))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 6)
    }

    private func bottomBar(block: BlockNode, doc: CanvasDocument, hasChildren: Bool) -> some View {
        VStack(spacing: 10) {
            ForEach(controller.permissions(for: block.id)) { req in
                PermissionBannerView(request: req, workspace: doc.workspacePath) { option in
                    controller.resolvePermission(req.id, optionId: option)
                }
            }
            PromptComposerView(placeholder: hasChildren ? "Branch a new follow-up from this block…" : "Ask a follow-up…",
                               isStreaming: block.status.isActive,
                               actionTitle: hasChildren ? "Branch" : "Send",
                               actionIcon: hasChildren ? "arrow.triangle.branch" : "arrow.up",
                               initialAgent: block.agent,
                               autofocus: false,
                               respondsToFocusShortcut: session.isPageMode,
                               onSubmit: { text, agent, model, effort in
                                   session.submitFollowUp(from: block.id, text: text, agent: agent, model: model, effort: effort)
                               },
                               onStop: { session.stopBlock(block.id) })
        }
        .frame(maxWidth: Theme.readingWidth)
        .padding(.horizontal, 40)
        .padding(.top, 10)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(colors: [Theme.pageBackground.opacity(0), Theme.pageBackground], startPoint: .top, endPoint: .init(x: 0.5, y: 0.25))
        )
    }
}

// MARK: - Pieces

struct PageMetaHeader: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    let block: BlockNode
    @State private var showColors = false
    @State private var showPlanPopover = false

    var body: some View {
        let planSteps = block.status.isActive ? [] : PlanExtractor.extractSteps(from: block.responseMarkdown)
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                AgentIconView(provider: block.agent, size: 13)
                Text(block.agent.displayName).font(Theme.font(12, weight: .semibold))
            }
            .foregroundStyle(Theme.agentColor(block.agent))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(Theme.agentColor(block.agent).opacity(0.12)))
            if let m = block.modelName ?? block.modelId { chip(m, "cpu") }
            if let e = block.effortLevel { chip(e.capitalized, "brain") }
            if let used = block.tokenUsed, let size = block.tokenLimit, size > 0 {
                chip("\(Self.compact(used)) / \(Self.compact(size))", "gauge.with.dots.needle.33percent")
                    .help("Context window used")
            }
            Spacer()
            if block.revisionCount > 1 {
                RevisionSwitcherPill(current: block.currentRevisionIndex + 1,
                                     total: block.revisionCount,
                                     disabled: block.status.isActive) { delta in
                    session.stepBlockRevision(block.id, delta: delta)
                }
            }
            StatusIndicator(status: block.status)
            if let gid = block.variantGroupId {
                Button { session.openVariantCompare(gid) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.split.2x1").font(.system(size: 10.5))
                        Text("Compare").font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Theme.accent.opacity(0.12)))
                }
                .buttonStyle(.plain)
            }
            if planSteps.count >= 2 {
                Button { showPlanPopover.toggle() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "checklist").font(.system(size: 10.5))
                        Text("Run Plan (\(planSteps.count))").font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Theme.subtleFill))
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showPlanPopover, arrowEdge: .bottom) {
                    AuthPopoverContainer {
                        PlanExecutionPopover(blockId: block.id, steps: planSteps) { showPlanPopover = false }
                            .environmentObject(controller)
                            .environmentObject(session)
                    }
                }
            }
            Button { session.citeBlock(block.id) } label: {
                Image(systemName: "quote.opening")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Theme.subtleFill))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.textTertiary)
            .help("Cite this card in composer")
            if !block.status.isActive {
                let targetAgent = block.agent.opposite
                Button {
                    if NSEvent.modifierFlags.contains(.option) {
                        session.quickAgentHandoff(from: block.id)
                    } else {
                        session.prepareAgentHandoff(from: block.id)
                    }
                } label: {
                    HStack(spacing: 5) {
                        AgentIconView(provider: targetAgent, size: 11)
                        Text("Continue with \(targetAgent.displayName)")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Theme.subtleFill))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Hand off to \(targetAgent.displayName) with diffs & tool context (⌥-click: run immediately)")
            }
            Button { showColors = true } label: {
                Group {
                    if let tint = Theme.cardTint(block.cardColor) {
                        Circle().fill(tint.accent).frame(width: 10, height: 10)
                    } else {
                        Image(systemName: "paintpalette").font(.system(size: 11, weight: .medium))
                    }
                }
                .frame(width: 22, height: 22)
                .background(Circle().fill(Theme.subtleFill))
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.textTertiary)
            .help("Card Color: \(block.cardColor.label)")
            .popover(isPresented: $showColors, arrowEdge: .bottom) {
                AuthPopoverContainer {
                    CardColorPopover(blockId: block.id, current: block.cardColor) { showColors = false }
                        .environmentObject(controller)
                        .environmentObject(session)
                }
            }
            Text(block.createdAt.formatted(date: .abbreviated, time: .shortened))
                .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
        }
    }

    private func chip(_ text: String, _ icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(Theme.subtleFill))
    }

    static func compact(_ n: Int) -> String {
        switch n {
        case 1_000_000...:
            let v = Double(n) / 1_048_576
            return v.truncatingRemainder(dividingBy: 1) < 0.05 ? "\(Int(v.rounded()))M" : String(format: "%.1fM", v)
        case 1_000...: return String(format: "%.1fk", Double(n) / 1000)
        default: return "\(n)"
        }
    }
}

struct PromptBlockView: View {
    let text: String
    @State private var expanded = false

    var body: some View {
        let lineCount = text.split(separator: "\n", omittingEmptySubsequences: false).count
        let long = lineCount > 8 || text.count > 900
        VStack(alignment: .leading, spacing: 6) {
            Text(text)
                .font(.system(size: Theme.bodySize, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineSpacing(Theme.bodyLineSpacing)
                .lineLimit(expanded || !long ? nil : 8)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if long {
                Button(expanded ? "Show less" : "Show full prompt") { withAnimation { expanded.toggle() } }
                    .buttonStyle(.link).font(.system(size: 12))
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.subtleFill))
    }
}

struct ThinkingDrawer: View {
    let text: String
    let isLive: Bool
    @State private var expanded = false
    @State private var pulse = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.easeOut(duration: 0.18)) { expanded.toggle() } } label: {
                HStack(spacing: 7) {
                    Image(systemName: "brain").font(.system(size: 12))
                    Text(isLive ? "Thinking…" : "Thought process (\(text.count) chars)")
                        .font(.system(size: 12.5, weight: .medium))
                        .opacity(isLive && pulse ? 0.45 : 1)
                        .animation(isLive ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true) : .default, value: pulse)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Spacer()
                }
                .foregroundStyle(Theme.textTertiary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(text.isEmpty)
            if expanded, !text.isEmpty {
                Text(text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.subtleFill))
            }
        }
        .onAppear { pulse = true }
    }
}

struct ErrorCard: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    @EnvironmentObject var agents: AgentManager
    let block: BlockNode

    var body: some View {
        let isAuthFailure = block.failureKind == .authentication
            || { if case .authNeeded = agents.state(block.agent) { return true }; return false }()
        let kind = block.failureKind ?? (isAuthFailure ? .authentication : .unknown)
        let tint = isAuthFailure ? Theme.warning : Theme.danger

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(
                    isAuthFailure ? "\(block.agent.displayName) needs you to sign in" : kind.title,
                    systemImage: isAuthFailure ? "person.crop.circle.badge.exclamationmark" : "exclamationmark.triangle.fill"
                )
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)

                Spacer()

                if let resetAt = block.failureResetAt, resetAt > Date() {
                    Text("Resets in \(QuotaService.formatCountdown(to: resetAt))")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Theme.subtleFill))
                }
            }

            if let msg = block.errorMessage {
                Text(msg)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                if isAuthFailure {
                    Button("Sign in to \(block.agent.displayName)") { controller.signIn(block.agent) }
                        .buttonStyle(.borderedProminent)
                }
                if kind.supportsOppositeAgentHandoff {
                    Button("Continue with \(block.agent.opposite.displayName)") {
                        session.prepareAgentHandoff(from: block.id)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                }
                Button("Retry") { session.retryBlock(block.id) }
                    .buttonStyle(.bordered)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tint.opacity(0.35)))
    }
}

struct LiveStreamingPageBody: View {
    @ObservedObject var buffer: StreamingBlockBuffer
    let block: BlockNode
    let workspace: String?
    let onRestart: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !buffer.thinkingText.isEmpty || (block.status == .streaming && buffer.responseMarkdown.isEmpty) {
                ThinkingDrawer(text: buffer.thinkingText, isLive: block.status == .streaming && buffer.responseMarkdown.isEmpty)
            }
            if !buffer.responseMarkdown.isEmpty {
                MarkdownContentView(markdown: buffer.responseMarkdown, workspace: workspace)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(block.status == .awaitingPermission ? "Waiting for your approval…" : "Waiting for \(block.agent.displayName)…")
                        .font(.system(size: 13)).foregroundStyle(Theme.textTertiary)
                }
            }
            if buffer.isStalled {
                StallWarningBanner(seconds: buffer.stalledSeconds, onRestart: onRestart)
            }
        }
    }
}
