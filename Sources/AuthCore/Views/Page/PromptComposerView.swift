import AppKit
import SwiftUI

/// Reusable composer: growing text box + Agent / Model / Effort pickers + Send/Branch/Stop.
struct PromptComposerView: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var agents: AgentManager

    var placeholder: String
    var isStreaming: Bool
    var actionTitle: String
    var actionIcon: String
    var initialAgent: AgentProvider
    var compact: Bool = false
    var autofocus: Bool = true
    var syncWithCanvasAgent: Bool = false
    /// The primary composer for the current mode takes focus on ⌘K.
    var respondsToFocusShortcut: Bool = false
    var onSubmit: (String, AgentProvider, String?, String?) -> Void
    var onStop: () -> Void

    @State private var text = ""
    @State private var height: CGFloat = 22
    @State private var agent: AgentProvider = .antigravity
    @State private var model: String?
    @State private var effort: String?
    @State private var configured = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text(placeholder)
                        .font(.system(size: Theme.bodySize))
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
                ComposerTextView(text: $text, height: $height, autofocus: autofocus,
                                 sendWithCommandReturn: controller.preferences.sendWithCommandReturn,
                                 focusToken: respondsToFocusShortcut ? controller.focusComposerToken : nil,
                                 onSend: send)
                    .frame(height: min(max(height, 22), compact ? 120 : 200))
            }
            HStack(spacing: 6) {
                UnifiedAgentModelPicker(agent: agent, model: model, effort: effort,
                                        onSelectAgent: { select(agent: $0) },
                                        onSelectModel: { model = $0; controller.rememberComposerChoice(agent: agent, model: $0, effort: nil) },
                                        onSelectEffort: { effort = $0; controller.rememberComposerChoice(agent: agent, model: nil, effort: $0) })
                Spacer(minLength: 8)
                Text(controller.preferences.sendWithCommandReturn ? "⌘↩ to send" : "↩ to send · ⇧↩ newline")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                actionButton
            }
        }
        .padding(compact ? 10 : 12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.cardBackground)
                .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
        )
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.cardBorder))
        .onAppear {
            guard !configured else { return }
            configured = true
            select(agent: initialAgent, propagate: false)
        }
        .onChange(of: controller.composerAgent) { _, newAgent in
            guard syncWithCanvasAgent, newAgent != agent else { return }
            select(agent: newAgent, propagate: false)
        }
        .onChange(of: agents.catalogs[agent]) { _, _ in fillMissingDefaults() }
        // Model/effort choices are sticky per provider, so every composer on that provider follows along.
        .onChange(of: controller.preferences.defaultModels[agent.rawValue]) { _, v in if let v, v != model { model = v } }
        .onChange(of: controller.preferences.defaultEfforts[agent.rawValue]) { _, v in if let v, v != effort { effort = v } }
    }

    // MARK: Actions

    private var canSend: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func send() {
        guard canSend, !isStreaming else { return }
        let t = text
        text = ""
        onSubmit(t, agent, model, effort)
    }

    private func select(agent newAgent: AgentProvider, propagate: Bool = true) {
        agent = newAgent
        model = controller.defaultModel(for: newAgent)
        effort = controller.defaultEffort(for: newAgent)
        agents.ensureCatalog(newAgent)
        if propagate && syncWithCanvasAgent && controller.composerAgent != newAgent {
            controller.setCanvasDefaultAgent(newAgent)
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
            Button(action: onStop) {
                Label("Stop", systemImage: "stop.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(Theme.danger.opacity(0.15)))
                    .foregroundStyle(Theme.danger)
            }
            .buttonStyle(.plain)
            .help("Stop (⌘.)")
        } else {
            Button(action: send) {
                Label(actionTitle, systemImage: actionIcon)
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 11).padding(.vertical, 5)
                    .background(Capsule().fill(canSend ? Theme.accent : Theme.subtleFill))
                    .foregroundStyle(canSend ? Color.white : Theme.textTertiary)
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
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
        override func keyDown(with event: NSEvent) {
            if event.keyCode == 36 || event.keyCode == 76, event.modifierFlags.contains(.command), !hasMarkedText() {
                commandReturn?()
                return
            }
            super.keyDown(with: event)
        }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if (event.keyCode == 36 || event.keyCode == 76), event.modifierFlags.contains(.command), window?.firstResponder === self {
                commandReturn?()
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
        tv.font = .systemFont(ofSize: Theme.bodySize)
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
        if tv.string != text, !tv.hasMarkedText() {
            tv.string = text
            context.coordinator.recalcHeight(tv)
        }
        tv.commandReturn = { [weak coordinator = context.coordinator] in coordinator?.parent.onSend() }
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
