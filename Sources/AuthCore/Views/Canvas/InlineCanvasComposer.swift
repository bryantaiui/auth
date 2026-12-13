import AppKit
import SwiftUI

/// Movable floating chat box summoned on double/triple-click anywhere on empty canvas.
/// Drag its handle bar to reposition freely on the canvas before or while typing.
struct InlineCanvasComposer: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    @EnvironmentObject var agents: AgentManager

    let draft: InlineCanvasDraft

    @State private var dragOrigin: CanvasPoint?
    @State private var hoveringHandle = false

    private var draftTextBinding: Binding<String> {
        Binding(
            get: { session.inlineDraft?.draftText ?? "" },
            set: { session.inlineDraft?.draftText = $0 }
        )
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
                AuthLogoMark(size: 13, style: .subtleMonochrome)
                Text(dragOrigin == nil ? "New chat · Drag to move" : "Moving…")
                    .font(Theme.font(11.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                Button { session.cancelInlineDraft() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Theme.subtleFill))
                }
                .buttonStyle(.plain)
                .help("Cancel (Esc)")
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside != hoveringHandle {
                    hoveringHandle = inside
                    if inside { NSCursor.openHand.push() } else { NSCursor.pop() }
                }
            }
            .gesture(moveDragGesture)

            PromptComposerView(
                placeholder: "Ask anything here…",
                isStreaming: false,
                actionTitle: "Create",
                actionIcon: "arrow.up",
                initialAgent: session.composerAgent,
                compact: true,
                autofocus: true,
                showPermissionPicker: true,
                respondsToFocusShortcut: false,
                externalText: draftTextBinding,
                onSubmitBoth: { text in
                    session.submitInlineDraftBoth(text: text)
                },
                onSubmit: { text, choice, raw in
                    session.submitInlineDraft(text: text, agent: choice?.provider ?? session.composerAgent,
                                              model: choice?.model, effort: choice?.effort, useAuto: choice == nil, routingText: raw)
                },
                onStop: {}
            )
        }
        .padding(10)
        .frame(width: max(430, CGFloat(draft.width)))
        .background(shape.fill(Theme.cardBackground))
        .overlay(shape.strokeBorder(Theme.accent.opacity(dragOrigin == nil ? 0.55 : 0.90), lineWidth: 1.5))
        .background(CardShadowView(cornerRadius: Theme.cardRadius, isSelected: true))
        .gesture(moveDragGesture)
        .onDisappear {
            if hoveringHandle {
                hoveringHandle = false
                NSCursor.pop()
            }
        }
    }

    private var moveDragGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named("canvas-world"))
            .onChanged { value in
                if dragOrigin == nil {
                    dragOrigin = draft.worldPosition
                    NSCursor.closedHand.push()
                }
                guard let origin = dragOrigin else { return }
                let moved = CanvasPoint(
                    x: origin.x + Double(value.translation.width),
                    y: origin.y + Double(value.translation.height)
                )
                session.moveInlineDraft(to: moved)
            }
            .onEnded { _ in
                if dragOrigin != nil {
                    dragOrigin = nil
                    NSCursor.pop()
                }
            }
    }
}
