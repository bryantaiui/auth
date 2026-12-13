import AppKit
import SwiftUI

/// Card for one prompt + full AI response on the 2D canvas. Auto-height cards grow to their full
/// content (never clamped by the viewport); custom-height cards scroll their body inside the card.
struct BlockCardView: View, Equatable {
    let controller: WorkspaceController
    let session: WindowSession
    let block: BlockNode
    let isSelected: Bool
    let isOnActivePath: Bool
    let childCount: Int
    var workspace: String? = nil
    var isOccluded: Bool = false
    var isConnectTarget: Bool = false
    var isLowDetail: Bool = false
    var isHiddenByPage: Bool = false
    let interactionScale: () -> Double
    let currentHeights: () -> [UUID: CGFloat]
    let onHeightMeasured: (UUID, CGFloat) -> Void
    let onInteractChange: (UUID?) -> Void
    let onHoverChange: (UUID, Bool) -> Void

    static func == (lhs: BlockCardView, rhs: BlockCardView) -> Bool {
        lhs.block == rhs.block
            && lhs.isSelected == rhs.isSelected
            && lhs.isOnActivePath == rhs.isOnActivePath
            && lhs.childCount == rhs.childCount
            && lhs.workspace == rhs.workspace
            && lhs.isOccluded == rhs.isOccluded
            && lhs.isConnectTarget == rhs.isConnectTarget
            && lhs.isLowDetail == rhs.isLowDetail
            && lhs.isHiddenByPage == rhs.isHiddenByPage
    }

    @State private var hovering = false
    @State private var dragOrigin: CanvasPoint?
    @State private var groupDragOrigins: [UUID: CanvasPoint] = [:]
    @State private var dragUndoSnapshot: CanvasSnapshot?
    @State private var showBranchComposer = false
    @State private var showColorPopover = false
    @State private var hoveredEdge: ResizeEdge?
    @State private var activeEdge: ResizeEdge?
    @State private var resizeOrigin: (position: CanvasPoint, size: CGSize)?
    @State private var resizeUndoSnapshot: CanvasSnapshot?
    @State private var scrollContentHeight: CGFloat = 0
    @State private var lastReportedHeight: CGFloat = 0

    private var cardWidth: CGFloat { TreeLayoutEngine.width(for: block) }
    private var customHeight: CGFloat? { TreeLayoutEngine.customHeight(for: block) }
    private var tint: Theme.CardTint? { Theme.cardTint(block.cardColor) }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous) }

    var body: some View {
        cardContent
            .onHover {
                hovering = $0
                onHoverChange(block.id, $0)
            }
            .gesture(dragGesture)
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                let mods = NSEvent.modifierFlags
                if !mods.contains(.command) && !mods.contains(.shift)
                    && hoveredEdge == nil && activeEdge == nil
                    && session.connectingFromBlockId == nil {
                    session.enterPage(block.id)
                }
            })
            .simultaneousGesture(TapGesture(count: 1).onEnded {
                if let from = session.connectingFromBlockId {
                    if from != block.id {
                        _ = session.addConnector(from: from, to: block.id)
                    } else {
                        session.cancelConnectModes()
                    }
                    return
                }
                let window = session.window ?? NSApp.keyWindow
                if let editor = window?.firstResponder as? ComposerTextView.SendingTextView,
                   !editor.hasMarkedText() {
                    window?.makeFirstResponder(nil)
                }
                let mods = NSEvent.modifierFlags
                if mods.contains(.command) || mods.contains(.shift) {
                    session.toggleSelect(block.id)
                } else {
                    session.select(block.id)
                }
            })
            .contextMenu { contextMenu }
            .popover(isPresented: $showColorPopover, arrowEdge: .top) {
                AuthPopoverContainer {
                    CardColorPopover(blockId: block.id, current: block.cardColor) { showColorPopover = false }
                        .environmentObject(controller)
                        .environmentObject(session)
                }
            }
    }

    @ViewBuilder private var cardContent: some View {
        if isLowDetail {
            lowDetailSurface
        } else {
            sized
                .background(cardSurface)
                .overlay(shape.strokeBorder(borderColor, lineWidth: (isSelected || isConnectTarget) ? 2.0 : 1))
                .contentShape(shape)
                .overlay {
                    if isSelected || hovering || activeEdge != nil {
                        resizeHandles
                    }
                }
                .overlay { connectorPorts }
                .overlay(alignment: .trailing) { branchButton }
        }
    }

    private var lowDetailSurface: some View {
        let estH = customHeight ?? max(TreeLayoutEngine.cardHeight, currentHeights()[block.id] ?? TreeLayoutEngine.cardHeight)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                AgentIconView(provider: block.agent, size: 14)
                Text(block.autoIntent == nil ? block.agent.displayName : "Auto · \(block.agent.displayName)")
                    .font(Theme.font(11.5, weight: .semibold))
                    .foregroundStyle(Theme.agentColor(block.agent))
                Spacer(minLength: 4)
                StatusIndicator(status: block.status, isOccluded: isOccluded || isHiddenByPage)
                if isSelected || hovering { openPageButton }
            }
            Text(block.promptText)
                .font(Theme.font(14, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(3)
            if !block.responseMarkdown.isEmpty {
                Text(String(block.responseMarkdown.prefix(160)))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(4)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(width: cardWidth, height: estH, alignment: .topLeading)
        .background(
            ZStack(alignment: .top) {
                shape.fill(Theme.cardBackground)
                if let tint {
                    shape.fill(tint.fill)
                    Rectangle().fill(tint.accent).frame(height: 2.5)
                }
            }
            .clipShape(shape)
        )
        .overlay(shape.strokeBorder(borderColor, lineWidth: (isSelected || isConnectTarget) ? 2.0 : 1))
        .contentShape(shape)
    }

    // MARK: Height modes

    @ViewBuilder private var sized: some View {
        if let h = customHeight {
            VStack(alignment: .leading, spacing: 10) {
                header
                promptView
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 10) {
                        responseBody
                        footer
                    }
                    .padding(.bottom, 8)
                    .background(GeometryReader { g in
                        Color.clear
                            .onAppear { scrollContentHeight = g.size.height }
                            .onChange(of: g.size.height) { _, v in scrollContentHeight = v }
                    })
                }
                .overlay(alignment: .bottom) { bottomFade(visibleHeight: h) }
            }
            .padding(14)
            .frame(width: cardWidth, height: h, alignment: .topLeading)
            .clipShape(shape)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                header
                promptView
                responseBody
                Spacer(minLength: 0)
                footer
            }
            .padding(14)
            .frame(width: cardWidth, alignment: .topLeading)
            .frame(minHeight: TreeLayoutEngine.cardHeight, alignment: .topLeading)
            // Never let the viewport propose a height cap (bug 2c / 2h): measure the true height.
            .fixedSize(horizontal: false, vertical: true)
            .background(
                GeometryReader { g in
                    Color.clear
                        .onAppear {
                            lastReportedHeight = g.size.height
                            if !isHiddenByPage { onHeightMeasured(block.id, g.size.height) }
                        }
                        .onChange(of: g.size.height) { _, h in
                            guard !isHiddenByPage else { return }
                            let minDelta: CGFloat = block.status.isActive ? 20 : 0.5
                            if abs(h - lastReportedHeight) >= minDelta {
                                lastReportedHeight = h
                                onHeightMeasured(block.id, h)
                            }
                        }
                        .onChange(of: isHiddenByPage) { _, hidden in
                            if !hidden, lastReportedHeight > 0 {
                                onHeightMeasured(block.id, lastReportedHeight)
                            }
                        }
                }
            )
        }
    }

    @ViewBuilder private func bottomFade(visibleHeight: CGFloat) -> some View {
        // Rough overflow check: content taller than the scroll area left under header + prompt.
        if scrollContentHeight > visibleHeight * 0.55 {
            LinearGradient(colors: [Theme.cardBackground.opacity(0), tint.map { _ in Theme.cardBackground } ?? Theme.cardBackground],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 28)
                .allowsHitTesting(false)
        }
    }

    // MARK: Pieces

    private var promptView: some View {
        Text(block.promptText)
            .font(Theme.font(14, weight: .semibold))
            .foregroundStyle(Theme.textPrimary)
            .lineLimit(customHeight == nil ? nil : 4)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.subtleFill))
    }

    @ViewBuilder private var responseBody: some View {
        if block.status.isActive, let buf = controller.streamingStore.buffer(for: block.id) {
            LiveStreamingCardBody(buffer: buf, block: block, workspace: workspace, isPaused: isOccluded || isHiddenByPage) {
                session.restartAndRetryBlock(block.id)
            }
        } else {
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
                                    allowHorizontalScroll: false, workspace: workspace)
                    .equatable()
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(placeholderText)
                    .font(.system(size: 12.5))
                    .foregroundStyle(block.status == .error ? Theme.danger : Theme.textTertiary)
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            AgentIconView(provider: block.agent, size: 14)
            Text(block.autoIntent == nil ? block.agent.displayName : "Auto · \(block.agent.displayName)")
                .font(Theme.font(11.5, weight: .semibold))
                .foregroundStyle(Theme.agentColor(block.agent))
            if let model = block.modelName ?? block.modelId {
                Text(model)
                    .font(Theme.font(10.5, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .padding(.horizontal, 6).padding(.vertical, 1.5)
                    .background(Capsule().fill(Theme.subtleFill))
            }
            Spacer(minLength: 4)
            if block.revisionCount > 1 {
                RevisionSwitcherPill(current: block.currentRevisionIndex + 1,
                                     total: block.revisionCount,
                                     disabled: block.status.isActive) { delta in
                    session.stepBlockRevision(block.id, delta: delta)
                }
            }
            StatusIndicator(status: block.status, isOccluded: isOccluded)
            if let tint {
                Circle().fill(tint.accent).frame(width: 8, height: 8).help(block.cardColor.label)
            }
            openPageButton
        }
    }

    private var openPageButton: some View {
        Button { session.enterPage(block.id) } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Theme.subtleFill))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(hovering || isSelected ? Theme.textPrimary : Theme.textTertiary)
        .accessibilityLabel("Open Full Page")
        .help("Open Full Page (double-click or Return)")
    }

    @ViewBuilder private var footer: some View {
        let hasThinking = !block.thinkingText.isEmpty && !block.responseMarkdown.isEmpty
        let files = block.touchedFiles.count
        let failLabel = block.status == .error ? block.failureKind?.badgeLabel : nil
        let gid = block.variantGroupId
        if hasThinking || !block.toolCalls.isEmpty || files > 0 || childCount > 0 || failLabel != nil || gid != nil {
            HStack(spacing: 6) {
                if let failLabel {
                    Text(failLabel)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.danger)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Theme.danger.opacity(0.14)))
                }
                if let gid {
                    Button { session.openVariantCompare(gid) } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "square.split.2x1").font(.system(size: 9, weight: .semibold))
                            Text("Compare").font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Theme.accent.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                    .help("Compare Antigravity vs Claude variant changes")
                }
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
        if (hovering || showBranchComposer) && hoveredEdge == nil && activeEdge == nil {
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
                    .environmentObject(session)
                    .environmentObject(controller.agents)
            }
        }
    }

    @ViewBuilder private var contextMenu: some View {
        Button { session.enterPage(block.id) } label: { Label("Open Full Page", systemImage: "arrow.up.left.and.arrow.down.right") }
        Button { session.toggleBookmark(block.id) } label: { Label("Toggle Bookmark", systemImage: "bookmark") }
        if block.agent == .codex, block.ownsSessionTip, !block.status.isActive, block.acpSessionId != nil {
            Button { session.resumeCodexInTerminal(block) } label: { Label("Resume Codex in Terminal", systemImage: "terminal") }
        }
        Button { showBranchComposer = true } label: { Label("Branch Follow-Up…", systemImage: "arrow.triangle.branch") }
            .disabled(block.status.isActive)
        Button { session.select(block.id); showColorPopover = true } label: { Label("Appearance & Color…", systemImage: "paintpalette") }
        if block.customWidth != nil || block.customHeight != nil {
            Button { session.resetBlockSize(block.id) } label: { Label("Reset Card Size", systemImage: "arrow.down.right.and.arrow.up.left") }
        }
        Divider()
        Button("Copy Prompt") { copy(block.promptText) }
        Button("Copy Response") { copy(block.responseMarkdown) }.disabled(block.responseMarkdown.isEmpty)
        Button("Fork Branch to New Canvas") { session.forkSubtreeToNewCanvas(block.id) }
        if block.status.isActive {
            Divider()
            Button("Stop") { session.stopBlock(block.id) }
        }
        Divider()
        Button("Delete Block & Descendants", role: .destructive) { session.deleteBlock(block.id) }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { value in
                if dragOrigin == nil {
                    dragOrigin = block.position
                    let isGroup = session.selectedBlockIds.contains(block.id) && session.selectedBlockIds.count >= 2
                    let label = isGroup ? "Move \(session.selectedBlockIds.count) Cards" : "Move Card"
                    dragUndoSnapshot = controller.captureSnapshot(in: session.activeCanvasId, label: label)
                    if isGroup, let doc = session.activeCanvas {
                        groupDragOrigins = Dictionary(uniqueKeysWithValues: doc.blocks.compactMap {
                            session.selectedBlockIds.contains($0.id) ? ($0.id, $0.position) : nil
                        })
                    } else {
                        groupDragOrigins = [block.id: block.position]
                        session.select(block.id)
                    }
                    onInteractChange(block.id)
                }
                guard let cid = session.activeCanvasId else { return }
                let s = max(interactionScale(), 0.01)
                let delta = CGSize(width: value.translation.width / s, height: value.translation.height / s)
                if groupDragOrigins.count > 1 {
                    controller.moveBlocks(in: cid, origins: groupDragOrigins, deltaWorld: delta)
                } else if let o = dragOrigin {
                    session.moveBlock(block.id, to: CanvasPoint(x: o.x + Double(delta.width), y: o.y + Double(delta.height)))
                }
            }
            .onEnded { value in
                if let snap = dragUndoSnapshot,
                   abs(value.translation.width) > 1 || abs(value.translation.height) > 1 {
                    controller.pushUndoSnapshot(snap, in: session.activeCanvasId)
                }
                dragUndoSnapshot = nil
                dragOrigin = nil
                groupDragOrigins = [:]
                onInteractChange(nil)
                if let cid = session.activeCanvasId { controller.scheduleSave(cid) }
            }
    }

    // MARK: Surface & resize

    private var cardSurface: some View {
        ZStack(alignment: .top) {
            shape.fill(Theme.cardBackground)
            if let tint {
                shape.fill(tint.fill)
                Rectangle().fill(tint.accent).frame(height: 2.5)
            }
        }
        .clipShape(shape)
        .background(CardShadowView(cornerRadius: Theme.cardRadius, isSelected: isSelected))
    }

    /// 4 edge strips (10pt) + 4 corner squares (16pt, on top so corners win).
    private var resizeHandles: some View {
        let half: CGFloat = 5
        let cHalf: CGFloat = 8
        let accent = tint?.accent ?? Theme.accent
        return ZStack {
            handle(.left).frame(maxHeight: .infinity).padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading).offset(x: -half)
            handle(.right).frame(maxHeight: .infinity).padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .trailing).offset(x: half)
            handle(.top).frame(maxWidth: .infinity).padding(.horizontal, 16)
                .frame(maxHeight: .infinity, alignment: .top).offset(y: -half)
            handle(.bottom).frame(maxWidth: .infinity).padding(.horizontal, 16)
                .frame(maxHeight: .infinity, alignment: .bottom).offset(y: half)
            handle(.topLeft).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).offset(x: -cHalf, y: -cHalf)
            handle(.topRight).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).offset(x: cHalf, y: -cHalf)
            handle(.bottomLeft).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).offset(x: -cHalf, y: cHalf)
            handle(.bottomRight).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).offset(x: cHalf, y: cHalf)
            if hovering || isSelected || activeEdge != nil {
                CornerGrip(color: accent)
                    .frame(width: 10, height: 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(5)
                    .allowsHitTesting(false)
            }
        }
    }

    private func handle(_ edges: ResizeEdge) -> some View {
        CardResizeHandle(edges: edges, accent: tint?.accent ?? Theme.accent,
                         hovered: $hoveredEdge, active: $activeEdge,
                         onBegin: {
                             let h = TreeLayoutEngine.height(for: block, heights: currentHeights())
                             resizeOrigin = (block.position, CGSize(width: cardWidth, height: h))
                             resizeUndoSnapshot = controller.captureSnapshot(in: session.activeCanvasId, label: "Resize Card")
                             onInteractChange(block.id)
                             session.select(block.id)
                         },
                         onChange: { t in
                             guard let o = resizeOrigin else { return }
                             let r = TreeLayoutEngine.resized2D(origin: o.position, originSize: o.size, delta: t,
                                                                scale: interactionScale(), edges: edges)
                             let movesOrigin = edges.contains(.left) || edges.contains(.top)
                             session.resizeBlock(block.id, width: Double(r.size.width), height: Double(r.size.height),
                                                 position: movesOrigin ? r.origin : nil,
                                                 updateWidth: edges.isHorizontal, updateHeight: edges.isVertical)
                         },
                         onEnd: {
                             if let snap = resizeUndoSnapshot, let cid = session.activeCanvasId,
                                controller.documents[cid]?.blocks != snap.blocks {
                                 controller.pushUndoSnapshot(snap, in: cid)
                             }
                             resizeUndoSnapshot = nil
                             resizeOrigin = nil
                             onInteractChange(nil)
                             if let cid = session.activeCanvasId { controller.scheduleSave(cid) }
                         },
                         onReset: {
                             session.resetBlockSize(block.id, resetWidth: edges.isHorizontal, resetHeight: edges.isVertical,
                                                    anchorRight: edges.contains(.left), anchorBottom: edges.contains(.top))
                         })
    }

    // MARK: Aesthetic arrow ports

    @ViewBuilder private var connectorPorts: some View {
        if (hovering || isSelected) && hoveredEdge == nil && activeEdge == nil {
            let accent = tint?.accent ?? Theme.accent
            ZStack {
                portDot(.top, accent: accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .offset(y: -4)
                portDot(.bottom, accent: accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .offset(y: 4)
                portDot(.left, accent: accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .offset(x: -4)
                // Offset trailing port above the center "+" branch button so they never collide.
                portDot(.right, accent: accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .offset(x: 4, y: -32)
            }
        }
    }

    private func portDot(_ anchor: ConnectorAnchor, accent: Color) -> some View {
        Circle()
            .fill(Theme.cardBackground)
            .overlay(Circle().strokeBorder(accent.opacity(0.85), lineWidth: 1.5))
            .frame(width: 9, height: 9)
            .contentShape(Circle().inset(by: -5))
            .help("Drag to draw a visual arrow to another card")
            .highPriorityGesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .named("canvas-world"))
                    .onChanged { value in
                        let pt = value.location
                        let target = findTargetCard(at: pt)
                        session.draftConnector = DraftConnector(
                            fromBlockId: block.id,
                            fromAnchor: anchor,
                            currentWorldPoint: pt,
                            hoveredTargetBlockId: target
                        )
                    }
                    .onEnded { value in
                        let pt = value.location
                        let target = findTargetCard(at: pt)
                        if let target, target != block.id {
                            _ = session.addConnector(from: block.id, to: target, fromAnchor: anchor, toAnchor: .auto)
                        } else {
                            session.draftConnector = nil
                        }
                    }
            )
    }

    private func findTargetCard(at worldPoint: CGPoint) -> UUID? {
        guard let blocks = session.activeCanvas?.blocks else { return nil }
        let heights = currentHeights()
        return blocks.last {
            $0.id != block.id && TreeLayoutEngine.rect($0, heights: heights).insetBy(dx: -12, dy: -12).contains(worldPoint)
        }?.id
    }

    // MARK: Derived

    private var borderColor: Color {
        if isConnectTarget { return Theme.accent }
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

/// Three-dot diagonal grip in the bottom-right corner (2D resize affordance).
struct CornerGrip: View {
    let color: Color
    var body: some View {
        Canvas { ctx, size in
            let r: CGFloat = 1.3
            for (x, y) in [(size.width - 2, size.height - 2), (size.width - 6, size.height - 2), (size.width - 2, size.height - 6)] {
                ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)), with: .color(color.opacity(0.75)))
            }
        }
    }
}

struct StatusIndicator: View {
    let status: BlockStatus
    var isOccluded: Bool = false
    @State private var pulse = false

    var body: some View {
        switch status {
        case .streaming:
            Circle().fill(Theme.accent).frame(width: 8, height: 8)
                .opacity(isOccluded ? 1 : (pulse ? 0.35 : 1))
                .animation(isOccluded ? nil : .easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: pulse)
                .onAppear { if !isOccluded { pulse = true } }
                .onChange(of: isOccluded) { _, occluded in
                    pulse = !occluded
                }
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
    @EnvironmentObject var session: WindowSession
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
                               initialAgent: parent.agent, compact: true, routingParentId: parent.id,
                               onSubmit: { text, choice, raw in
                                   if let id = session.submitPrompt(text, parentId: parent.id, agent: choice?.provider ?? session.composerAgent, model: choice?.model, effort: choice?.effort,
                                               useAuto: choice == nil, routingText: raw) {
                                       session.centerOn(id, animated: true)
                                   }
                                   onDone()
                               }, onStop: {})
        }
        .padding(12)
        .frame(width: 460)
    }
}

// MARK: - Live per-block stream subscriber & compact revision / stall controls

struct LiveStreamingCardBody: View {
    @ObservedObject var buffer: StreamingBlockBuffer
    let block: BlockNode
    let workspace: String?
    var isPaused: Bool = false
    let onRestart: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !buffer.thinkingText.isEmpty && buffer.responseMarkdown.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "brain").font(.system(size: 11))
                    Text("Thinking (\(buffer.thinkingText.count) chars)…")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(Theme.textTertiary)
            }
            if isPaused {
                Text(buffer.responseMarkdown.isEmpty ? "Streaming…" : "Streaming (\(buffer.responseMarkdown.count) chars)…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            } else if !buffer.responseMarkdown.isEmpty {
                MarkdownContentView(markdown: buffer.responseMarkdown, bodySize: 13, selectable: false,
                                    allowHorizontalScroll: false, workspace: workspace, isStreaming: true)
                    .equatable()
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(block.status == .awaitingPermission
                     ? "Waiting for your permission…"
                     : (buffer.thinkingText.isEmpty ? "Waiting for \(block.agent.displayName)…" : ""))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textTertiary)
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            if buffer.isStalled {
                StallWarningBanner(seconds: buffer.stalledSeconds, onRestart: onRestart)
            }
        }
    }
}

struct RevisionSwitcherPill: View {
    let current: Int
    let total: Int
    var disabled: Bool = false
    let onStep: (Int) -> Void

    var body: some View {
        HStack(spacing: 3) {
            Button { onStep(-1) } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 8.5, weight: .bold))
                    .frame(width: 14, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(disabled || current <= 1)

            Text("\(current)/\(total)")
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.textSecondary)

            Button { onStep(1) } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .bold))
                    .frame(width: 14, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(disabled || current >= total)
        }
        .foregroundStyle(Theme.textTertiary)
        .padding(.horizontal, 5).padding(.vertical, 1.5)
        .background(Capsule().fill(Theme.subtleFill))
        .help("Switch response revision (< \(current) / \(total) >)")
    }
}

struct StallWarningBanner: View {
    let seconds: Int
    let onRestart: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.warning)
            Text("No activity for \(seconds)s")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
            Spacer(minLength: 4)
            Button(action: onRestart) {
                Label("Restart & Retry", systemImage: "arrow.clockwise")
                    .font(.system(size: 10.5, weight: .semibold))
                    .padding(.horizontal, 7).padding(.vertical, 2.5)
                    .background(Capsule().fill(Theme.warning.opacity(0.18)))
                    .foregroundStyle(Theme.warning)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.warningFill))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.warning.opacity(0.45)))
    }
}
