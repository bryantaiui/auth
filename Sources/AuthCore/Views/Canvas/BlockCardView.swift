import AppKit
import SwiftUI

/// Variable-height card for one prompt + full AI response on the 2D canvas.
struct BlockCardView: View {
    @EnvironmentObject var controller: WorkspaceController
    @ObservedObject var camera: CanvasCamera
    let block: BlockNode
    let isSelected: Bool
    let isOnActivePath: Bool
    let childCount: Int
    let scale: Double

    @State private var hovering = false
    @State private var dragOrigin: CanvasPoint?
    @State private var showBranchComposer = false
    @State private var showColorPopover = false
    /// Edge under the pointer (`true` = left) and the in-flight resize origin.
    @State private var hoveredEdge: Bool?
    @State private var resizeOrigin: (x: Double, width: CGFloat, left: Bool)?

    private var cardWidth: CGFloat { TreeLayoutEngine.width(for: block) }
    private var tint: Theme.CardTint? { Theme.cardTint(block.cardColor) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Text(block.promptText)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.subtleFill))

            if !block.thinkingText.isEmpty && block.responseMarkdown.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "brain").font(.system(size: 11))
                    Text("Thinking (\(block.thinkingText.count) chars)…")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(Theme.textTertiary)
            }

            if !block.responseMarkdown.isEmpty {
                MarkdownContentView(markdown: block.responseMarkdown, bodySize: 13, selectable: false,
                                    workspace: controller.activeCanvas?.workspacePath)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(placeholderText)
                    .font(.system(size: 12.5))
                    .foregroundStyle(block.status == .error ? Theme.danger : Theme.textTertiary)
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }

            Spacer(minLength: 0)
            footer
        }
        .padding(14)
        .frame(width: cardWidth, alignment: .topLeading)
        .frame(minHeight: TreeLayoutEngine.cardHeight, alignment: .topLeading)
        .background(
            GeometryReader { g in
                Color.clear
                    .onAppear { camera.updateCardHeight(block.id, g.size.height) }
                    .onChange(of: g.size.height) { _, h in camera.updateCardHeight(block.id, h) }
            }
        )
        .background(cardSurface)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(borderColor, lineWidth: isSelected ? 1.8 : 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: Theme.cardRadius))
        .overlay(alignment: .leading) { resizeEdge(left: true) }
        .overlay(alignment: .trailing) { resizeEdge(left: false) }
        .overlay(alignment: .trailing) { branchButton }
        .onHover {
            hovering = $0
            if $0 { camera.hoveredBlockId = block.id } else if camera.hoveredBlockId == block.id { camera.hoveredBlockId = nil }
        }
        .gesture(dragGesture)
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            // A double-click on a resize edge resets the width instead of opening the page.
            if hoveredEdge == nil && resizeOrigin == nil { controller.enterPage(block.id) }
        })
        .simultaneousGesture(TapGesture(count: 1).onEnded { controller.select(block.id) })
        .contextMenu { contextMenu }
    }

    // MARK: Pieces

    private var header: some View {
        HStack(spacing: 6) {
            AgentIconView(provider: block.agent, size: 14)
            Text(block.agent.displayName)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Theme.agentColor(block.agent))
            if let model = block.modelName ?? block.modelId {
                Text(model)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .padding(.horizontal, 6).padding(.vertical, 1.5)
                    .background(Capsule().fill(Theme.subtleFill))
            }
            Spacer(minLength: 4)
            StatusIndicator(status: block.status)
            if hovering || isSelected || block.cardColor != .default || showColorPopover {
                Button { showColorPopover = true } label: {
                    Group {
                        if let tint {
                            Circle().fill(tint.accent).frame(width: 10, height: 10)
                        } else {
                            Image(systemName: "paintpalette").font(.system(size: 10.5, weight: .medium))
                        }
                    }
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Theme.subtleFill))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textTertiary)
                .help("Card Color")
                .popover(isPresented: $showColorPopover, arrowEdge: .bottom) {
                    AuthPopoverContainer {
                        CardColorPopover(blockId: block.id, current: block.cardColor) { showColorPopover = false }
                            .environmentObject(controller)
                    }
                }
            }
            Button { controller.enterPage(block.id) } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Theme.subtleFill))
            }
            .buttonStyle(.plain)
            .foregroundStyle(hovering || isSelected ? Theme.textPrimary : Theme.textTertiary)
            .help("Open Full Page (double-click)")
        }
    }

    @ViewBuilder private var footer: some View {
        let hasThinking = !block.thinkingText.isEmpty && !block.responseMarkdown.isEmpty
        let files = block.touchedFiles.count
        if hasThinking || !block.toolCalls.isEmpty || files > 0 || childCount > 0 {
            HStack(spacing: 6) {
                if hasThinking { pill("Thought", "brain") }
                if !block.toolCalls.isEmpty { pill("\(block.toolCalls.count) tool\(block.toolCalls.count == 1 ? "" : "s")", "wrench.and.screwdriver") }
                if files > 0 { pill("\(files) file\(files == 1 ? "" : "s")", "doc.text") }
                if childCount > 0 { pill("\(childCount) branch\(childCount == 1 ? "" : "es")", "arrow.triangle.branch") }
                Spacer(minLength: 0)
            }
            .padding(.top, 2)
        }
    }

    private func pill(_ text: String, _ icon: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 9, weight: .semibold))
            Text(text).font(.system(size: 10.5, weight: .medium))
        }
        .foregroundStyle(Theme.textTertiary)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Capsule().fill(Theme.subtleFill))
    }

    @ViewBuilder private var branchButton: some View {
        if (hovering || showBranchComposer) && hoveredEdge != false && resizeOrigin == nil {
            Button { showBranchComposer = true } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Theme.accent))
                    .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
            }
            .buttonStyle(.plain)
            .disabled(block.status.isActive)
            .help(block.status.isActive ? "Wait for this answer to finish to branch" : "Branch a follow-up")
            .offset(x: 12)
            .popover(isPresented: $showBranchComposer, arrowEdge: .trailing) {
                QuickBranchComposer(parent: block) { showBranchComposer = false }
                    .environmentObject(controller)
            }
        }
    }

    @ViewBuilder private var contextMenu: some View {
        Button("Open Page") { controller.enterPage(block.id) }
        Button("Branch Follow-Up…") { showBranchComposer = true }.disabled(block.status.isActive)
        Divider()
        Menu("Card Color") {
            ForEach(CardColor.allCases.filter { $0 != .default }) { c in
                Button { controller.setCardColor(block.id, color: c) } label: {
                    if c == block.cardColor { Label(c.label, systemImage: "checkmark") } else { Text(c.label) }
                }
            }
            Divider()
            Button("Apply to Branch") { controller.setCardColor(block.id, color: block.cardColor, includeDescendants: true) }
                .disabled(block.cardColor == .default)
            Button("Reset Color") { controller.setCardColor(block.id, color: .default) }
                .disabled(block.cardColor == .default)
        }
        Button("Reset Card Width") { controller.resetBlockWidth(block.id) }.disabled(block.customWidth == nil)
        Divider()
        Button("Copy Prompt") { copy(block.promptText) }
        Button("Copy Response") { copy(block.responseMarkdown) }.disabled(block.responseMarkdown.isEmpty)
        if block.status.isActive {
            Divider()
            Button("Stop") { controller.stopBlock(block.id) }
        }
        Divider()
        Button("Delete Block & Descendants", role: .destructive) { controller.deleteBlock(block.id) }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { value in
                if dragOrigin == nil {
                    dragOrigin = block.position
                    controller.select(block.id)
                }
                guard let o = dragOrigin else { return }
                let s = max(scale, 0.01)
                controller.moveBlock(block.id, to: CanvasPoint(x: o.x + value.translation.width / s,
                                                               y: o.y + value.translation.height / s))
            }
            .onEnded { _ in dragOrigin = nil }
    }

    // MARK: Surface & resize

    private var cardSurface: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
        return ZStack(alignment: .top) {
            shape.fill(Theme.cardBackground)
            if let tint {
                shape.fill(tint.fill)
                Rectangle().fill(tint.accent).frame(height: 2.5)
            }
        }
        .clipShape(shape)
        .shadow(color: .black.opacity(isSelected ? 0.24 : 0.10), radius: isSelected ? 14 : 6, y: isSelected ? 6 : 2)
    }

    /// Thin hit strip centered on a vertical border: hover shows a resize cursor + handle pill,
    /// drag resizes (high priority over the card-move drag), double-click resets the width.
    private func resizeEdge(left: Bool) -> some View {
        let s = max(scale, 0.2)
        let active = hoveredEdge == left || resizeOrigin?.left == left
        let strip = Color.clear
            .frame(width: 10 / s)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .overlay {
                Capsule()
                    .fill(tint?.accent ?? Theme.accent)
                    .frame(width: 2.5 / s, height: 36)
                    .opacity(active ? 0.9 : 0)
                    .animation(.easeOut(duration: 0.12), value: active)
                    .allowsHitTesting(false)
            }
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    if hoveredEdge != left { hoveredEdge = left }
                    NSCursor.resizeLeftRight.set()
                case .ended:
                    if hoveredEdge == left { hoveredEdge = nil }
                    if resizeOrigin == nil { NSCursor.arrow.set() }
                }
            }
            .highPriorityGesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        if resizeOrigin == nil {
                            resizeOrigin = (block.position.x, cardWidth, left)
                            controller.select(block.id)
                        }
                        guard let o = resizeOrigin else { return }
                        NSCursor.resizeLeftRight.set()
                        let r = TreeLayoutEngine.resized(originX: o.x, originWidth: o.width, deltaX: value.translation.width,
                                                         scale: scale, leftEdge: o.left)
                        controller.resizeBlock(block.id, width: Double(r.width), positionX: o.left ? r.x : nil)
                    }
                    .onEnded { _ in
                        resizeOrigin = nil
                        if hoveredEdge == nil { NSCursor.arrow.set() }
                    }
            )
            .onTapGesture(count: 2) { controller.resetBlockWidth(block.id, anchorRight: left) }
            .help("Drag to resize · double-click to reset width")
        // Keep the rounded corners free (they belong to the card's move/tap gestures).
        return VStack(spacing: 0) {
            Color.clear.frame(height: Theme.cardRadius)
            strip
            Color.clear.frame(height: Theme.cardRadius)
        }
        .frame(width: 10 / s)
        .offset(x: left ? -5 / s : 5 / s)
    }

    // MARK: Derived

    private var borderColor: Color {
        if isSelected { return tint?.borderSelected ?? Theme.cardBorderSelected }
        if block.status == .awaitingPermission { return Theme.warning.opacity(0.7) }
        if block.status == .error { return Theme.danger.opacity(0.55) }
        if isOnActivePath { return tint?.borderSelected.opacity(0.6) ?? Theme.accent.opacity(0.35) }
        return tint?.border ?? Theme.cardBorder
    }

    private var placeholderText: String {
        switch block.status {
        case .streaming: return block.thinkingText.isEmpty ? "Waiting for \(block.agent.displayName)…" : ""
        case .awaitingPermission: return "Waiting for your permission…"
        case .error: return block.errorMessage ?? "Something went wrong."
        case .cancelled: return "Stopped."
        default: return "No response yet."
        }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

struct StatusIndicator: View {
    let status: BlockStatus
    @State private var pulse = false

    var body: some View {
        switch status {
        case .streaming:
            Circle().fill(Theme.accent).frame(width: 8, height: 8)
                .opacity(pulse ? 0.35 : 1)
                .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: pulse)
                .onAppear { pulse = true }
                .help("Streaming")
        case .awaitingPermission:
            Image(systemName: "exclamationmark.shield.fill").font(.system(size: 12)).foregroundStyle(Theme.warning)
                .help("Waiting for tool permission")
        case .error:
            Image(systemName: "exclamationmark.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.danger)
                .help("Error")
        case .cancelled:
            Image(systemName: "stop.circle").font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                .help("Stopped")
        case .completed, .idle:
            EmptyView()
        }
    }
}

/// Popover composer for the card's “+ Branch” action.
struct QuickBranchComposer: View {
    @EnvironmentObject var controller: WorkspaceController
    let parent: BlockNode
    var onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Branch from “\(MarkdownParser.plainPreview(parent.promptText, limit: 40))”")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
            PromptComposerView(placeholder: "Ask a follow-up on this branch…", isStreaming: false,
                               actionTitle: "Branch", actionIcon: "arrow.triangle.branch",
                               initialAgent: parent.agent, compact: true,
                               onSubmit: { text, agent, model, effort in
                                   if let id = controller.submitPrompt(text, parentId: parent.id, agent: agent, model: model, effort: effort) {
                                       controller.centerOn(id, animated: true)
                                   }
                                   onDone()
                               }, onStop: {})
        }
        .padding(12)
        .frame(width: 460)
    }
}
