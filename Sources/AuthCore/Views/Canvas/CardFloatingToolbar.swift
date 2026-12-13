import AppKit
import SwiftUI

/// Glass pill floating 10pt above the selected card (screen space, so it stays crisp at any zoom):
/// 8 color swatches (⌥-click tints the whole branch) + branch-tint, reset size, open page and delete.
struct CardFloatingToolbar: View, Equatable {
    let controller: WorkspaceController
    let session: WindowSession
    let block: BlockNode
    let hasChildren: Bool
    @State private var showPlanPopover = false

    static func == (lhs: CardFloatingToolbar, rhs: CardFloatingToolbar) -> Bool {
        lhs.block == rhs.block && lhs.hasChildren == rhs.hasChildren
    }

    var body: some View {
        let planSteps = block.status.isActive
            ? []
            : PlanExtractor.cachedSteps(for: block.id, updatedAt: block.updatedAt, markdown: block.responseMarkdown)
        HStack(spacing: 5) {
            ForEach(CardColor.allCases) { c in
                SwatchDot(color: c, isCurrent: block.cardColor == c) {
                    let branch = NSEvent.modifierFlags.contains(.option)
                    session.setCardColor(block.id, color: c, includeDescendants: branch)
                }
            }
            Rectangle().fill(Theme.divider).frame(width: 1, height: 14).padding(.horizontal, 3)
            if hasChildren {
                ToolbarIcon(icon: "arrow.triangle.branch", help: "Apply \(block.cardColor.label) to Branch") {
                    session.setCardColor(block.id, color: block.cardColor, includeDescendants: true)
                }
            }
            if block.customWidth != nil || block.customHeight != nil {
                ToolbarIcon(icon: "arrow.up.left.and.arrow.down.right", help: "Reset Card Size") {
                    session.resetBlockSize(block.id)
                }
            }
            if let gid = block.variantGroupId {
                ToolbarIcon(icon: "square.split.2x1", help: "Compare Worktree Variants") {
                    session.openVariantCompare(gid)
                }
            }
            if planSteps.count >= 2 {
                ToolbarIcon(icon: "checklist", help: "Execute Plan (\(planSteps.count) steps)") {
                    showPlanPopover.toggle()
                }
                .popover(isPresented: $showPlanPopover, arrowEdge: .bottom) {
                    AuthPopoverContainer {
                        PlanExecutionPopover(blockId: block.id, steps: planSteps) {
                            showPlanPopover = false
                        }
                        .environmentObject(controller)
                        .environmentObject(session)
                    }
                }
            }
            ToolbarIcon(icon: "quote.opening", help: "Cite in Composer") {
                session.citeBlock(block.id)
            }
            if !block.status.isActive {
                Menu {
                    ForEach(AgentProvider.allCases.filter { $0 != block.agent }) { target in
                        Button(target.displayName) { session.prepareAgentHandoff(from: block.id, to: target) }
                    }
                    Divider()
                    Menu("Run Immediately") {
                        ForEach(AgentProvider.allCases.filter { $0 != block.agent }) { target in
                            Button(target.displayName) { session.quickAgentHandoff(from: block.id, to: target) }
                        }
                    }
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(Theme.font(12)).frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Continue with another agent")
            }
            ToolbarIcon(icon: "arrow.up.right", help: "Draw Visual Arrow to Another Card") {
                session.connectingFromBlockId = block.id
            }
            ToolbarIcon(icon: "rectangle.expand.vertical", help: "Open Full Page (↩)") { session.enterPage(block.id) }
            ToolbarIcon(icon: "trash", help: "Delete Block & Descendants", danger: true) { session.deleteBlock(block.id) }
        }
        .padding(.horizontal, 9)
        .frame(height: 32)
        .background(Capsule().fill(Theme.popoverBackground.opacity(0.94)))
        .overlay(Capsule().strokeBorder(Theme.cardBorder))
        .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
        .fixedSize()
    }
}

private struct SwatchDot: View {
    let color: CardColor
    let isCurrent: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                if color == .default {
                    Circle().fill(Theme.cardBackground)
                    Circle().strokeBorder(Theme.textTertiary.opacity(0.6), lineWidth: 1)
                    Path { p in p.move(to: CGPoint(x: 3, y: 11)); p.addLine(to: CGPoint(x: 11, y: 3)) }
                        .stroke(Theme.textTertiary.opacity(0.6), lineWidth: 1)
                } else {
                    Circle().fill(Theme.cardSwatch(color))
                }
                if isCurrent {
                    Circle().strokeBorder(Theme.accent, lineWidth: 2).padding(-3)
                }
            }
            .frame(width: 14, height: 14)
            .scaleEffect(hovering ? 1.18 : 1)
            .animation(.easeOut(duration: 0.1), value: hovering)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(color == .default ? "Default (⌥-click: whole branch)" : "\(color.label) (⌥-click: whole branch)")
    }
}

private struct ToolbarIcon: View {
    let icon: String
    let help: String
    var danger = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hovering ? (danger ? Theme.danger : Theme.textPrimary) : Theme.textSecondary)
                .frame(width: 24, height: 24)
                .background(Circle().fill(hovering ? Theme.popoverHover : .clear))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

struct PlanExecutionPopover: View {
    @EnvironmentObject var session: WindowSession
    let blockId: UUID
    let steps: [PlanStep]
    var onDone: () -> Void

    @State private var mode: PlanExecutionMode = .branchChildren
    @State private var assignment: PlanAgentAssignment = .alternate

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Execute Plan (\(steps.count) steps)")
                .font(Theme.font(13, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)

            Picker("Execution", selection: $mode) {
                ForEach(PlanExecutionMode.allCases) { m in Text(m.label).tag(m) }
            }
            .pickerStyle(.segmented)

            Picker("Agents", selection: $assignment) {
                ForEach(PlanAgentAssignment.allCases) { a in Text(a.label).tag(a) }
            }
            .pickerStyle(.menu)

            VStack(alignment: .leading, spacing: 4) {
                ForEach(steps.prefix(5)) { step in
                    Text("\(step.index). \(step.title)")
                        .font(Theme.font(11.5))
                        .foregroundStyle(step.isCompleted ? Theme.textTertiary : Theme.textSecondary)
                        .lineLimit(1)
                }
                if steps.count > 5 {
                    Text("+ \(steps.count - 5) more steps…")
                        .font(Theme.font(11))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.subtleFill))

            HStack {
                Spacer()
                Button("Cancel") { onDone() }
                    .buttonStyle(.bordered)
                Button("Run Plan") {
                    session.executePlan(from: blockId, steps: steps, mode: mode, assignment: assignment)
                    onDone()
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
            }
        }
        .padding(14)
        .frame(width: 340)
    }
}
