import AppKit
import SwiftUI

/// Glassmorphic floating action pill shown above multiple selected cards (`selectedBlockIds.count >= 2`):
/// Merge Cards (AI Merge or Quick Combine), Ask AI About Selection, Batch Color Swatches,
/// Align/Distribute, Copy Markdown, Fork to New Canvas, and Delete.
struct MultiSelectFloatingToolbar: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    @EnvironmentObject var agents: AgentManager

    let selectedIds: Set<UUID>

    @State private var showMergePopover = false
    @State private var showAlignPopover = false
    @State private var mergeInstruction = ""
    @State private var keepOriginals = true
    @State private var mergeAgent: AgentProvider = .antigravity
    @State private var mergeModel: String?
    @State private var mergeEffort: String?

    var body: some View {
        HStack(spacing: 6) {
            Text("\(selectedIds.count) selected")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(Theme.accent.opacity(0.14)))

            divider

            // Merge Cards
            Button {
                mergeAgent = session.composerAgent
                mergeModel = controller.defaultModel(for: mergeAgent)
                mergeEffort = controller.defaultEffort(for: mergeAgent)
                showMergePopover.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.triangle.merge").font(.system(size: 11.5, weight: .semibold))
                    Text("Merge").font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(showMergePopover ? Theme.popoverSelected : Theme.subtleFill))
            }
            .buttonStyle(.plain)
            .help("Merge selected cards with AI or Quick Combine")
            .popover(isPresented: $showMergePopover, arrowEdge: .bottom) {
                AuthPopoverContainer {
                    mergePopoverBody
                        .environmentObject(controller)
                        .environmentObject(session)
                        .environmentObject(agents)
                }
            }

            MultiToolbarIcon(icon: "rectangle.split.2x1", help: "Focus Selected Cards") {
                session.focusSelected()
            }

            // Ask AI About Selection
            MultiToolbarIcon(icon: "sparkles", help: "Ask AI About Selected Cards") {
                session.focusedSelectionContextIds = selectedIds
                session.focusComposer()
            }

            divider

            // Batch 8 Color Swatches
            HStack(spacing: 4) {
                ForEach(CardColor.allCases) { c in
                    MultiSwatchDot(color: c) {
                        session.setSelectedBlocksColor(c)
                    }
                }
            }

            divider

            // Align & Distribute
            Button { showAlignPopover.toggle() } label: {
                Image(systemName: "align.horizontal.left")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(showAlignPopover ? Theme.accent : Theme.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(showAlignPopover ? Theme.popoverHover : .clear))
            }
            .buttonStyle(.plain)
            .help("Align & Arrange Selected Cards")
            .popover(isPresented: $showAlignPopover, arrowEdge: .bottom) {
                AuthPopoverContainer {
                    alignPopoverBody
                }
            }

            MultiToolbarIcon(icon: "doc.on.doc", help: "Copy Selected as Markdown") {
                session.copySelectedBlocksMarkdown()
            }
            MultiToolbarIcon(icon: "arrow.triangle.branch", help: "Fork Selected to New Canvas") {
                session.forkSelectedBlocksToNewCanvas()
            }
            MultiToolbarIcon(icon: "trash", help: "Delete Selected Cards (Delete)", danger: true) {
                session.deleteSelectedBlocks()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(Capsule().fill(Theme.popoverBackground.opacity(0.94)))
        .overlay(Capsule().strokeBorder(Theme.cardBorder))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        .fixedSize()
    }

    private var divider: some View {
        Rectangle().fill(Theme.divider).frame(width: 1, height: 14).padding(.horizontal, 2)
    }

    private var mergePopoverBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Merge \(selectedIds.count) Selected Cards")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)

            TextField("Optional instruction (e.g. Synthesize into one guide…)", text: $mergeInstruction)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12))

            Toggle("Keep original cards", isOn: $keepOriginals)
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)

            HStack(spacing: 8) {
                UnifiedAgentModelPicker(
                    agent: mergeAgent, model: mergeModel, effort: mergeEffort,
                    onSelectAgent: {
                        mergeAgent = $0
                        mergeModel = controller.defaultModel(for: $0)
                        mergeEffort = controller.defaultEffort(for: $0)
                        if agents.catalog($0).configOptions.isEmpty { agents.ensureCatalog($0) }
                    },
                    onSelectModel: { mergeModel = $0 },
                    onSelectEffort: { mergeEffort = $0 },
                    onSelectChoice: { chosenAgent, chosenModel, chosenEffort in
                        mergeAgent = chosenAgent
                        mergeModel = chosenModel ?? controller.defaultModel(for: chosenAgent)
                        mergeEffort = chosenEffort ?? controller.defaultEffort(for: chosenAgent)
                        if agents.catalog(chosenAgent).configOptions.isEmpty { agents.ensureCatalog(chosenAgent) }
                    }
                )
                Spacer()
            }

            HStack(spacing: 8) {
                Button {
                    showMergePopover = false
                    session.quickCombineSelectedBlocks(keepOriginals: keepOriginals)
                } label: {
                    Label("Quick Combine", systemImage: "rectangle.stack")
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Theme.subtleFill))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textPrimary)
                .help("Concatenate immediately without calling an AI agent")

                Spacer()

                Button {
                    let instr = mergeInstruction
                    mergeInstruction = ""
                    showMergePopover = false
                    session.mergeSelectedBlocks(instruction: instr, keepOriginals: keepOriginals,
                                                agent: mergeAgent, model: mergeModel, effort: mergeEffort)
                } label: {
                    Label("AI Merge", systemImage: "sparkles")
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Theme.accent))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .frame(width: 340)
    }

    private var alignPopoverBody: some View {
        VStack(alignment: .leading, spacing: 2) {
            alignItem("Align Left", icon: "align.horizontal.left") { session.alignSelectedBlocks(.alignLeft) }
            alignItem("Align Top", icon: "align.vertical.top") { session.alignSelectedBlocks(.alignTop) }
            alignItem("Arrange Row", icon: "square.grid.3x1.below.line.grid.1x2") { session.alignSelectedBlocks(.horizontalRow) }
            alignItem("Stack Column", icon: "rectangle.grid.1x2") { session.alignSelectedBlocks(.verticalColumn) }
            Divider().padding(.vertical, 2)
            alignItem("Match Width", icon: "arrow.left.and.right") { session.alignSelectedBlocks(.matchWidth) }
        }
        .padding(6)
        .frame(width: 170)
    }

    private func alignItem(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            showAlignPopover = false
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 12)).frame(width: 16)
                    .foregroundStyle(Theme.textSecondary)
                Text(title).font(.system(size: 12.5)).foregroundStyle(Theme.textPrimary)
                Spacer()
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct MultiSwatchDot: View {
    let color: CardColor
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
            }
            .frame(width: 13, height: 13)
            .scaleEffect(hovering ? 1.18 : 1)
            .animation(.easeOut(duration: 0.1), value: hovering)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Tint selected cards \(color.label)")
    }
}

private struct MultiToolbarIcon: View {
    let icon: String
    let help: String
    var danger = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .medium))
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
