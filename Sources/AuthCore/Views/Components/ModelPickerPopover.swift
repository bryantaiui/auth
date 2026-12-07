import AppKit
import SwiftUI

/// One trigger for Agent + Model + Thinking/Effort (replaces the three native `Menu` pills in the composer).
struct UnifiedAgentModelPicker: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var agents: AgentManager
    let agent: AgentProvider
    let model: String?
    let effort: String?
    var onSelectAgent: (AgentProvider) -> Void
    var onSelectModel: (String) -> Void
    var onSelectEffort: (String) -> Void

    @State private var open = false

    var body: some View {
        let cat = agents.catalog(agent)
        let modelName = cat.modelOption?.displayName(for: model ?? cat.modelOption?.currentValue)
        let effortName = cat.effortOption?.displayName(for: effort ?? cat.effortOption?.currentValue)
        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                AgentIconView(provider: agent, size: 13)
                Text(modelName ?? agent.displayName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                if let effortName {
                    Circle().fill(Theme.textTertiary).frame(width: 2.5, height: 2.5)
                    Text(EffortLabel.short(effortName))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .fixedSize()
            .popoverTrigger(isOpen: open)
        }
        .buttonStyle(.plain)
        .help("\(agent.displayName) · \(modelName ?? "model") · \(effortName ?? "default effort")")
        .popover(isPresented: $open, arrowEdge: .top) {
            AuthPopoverContainer(width: 316, padding: 8) {
                ModelPickerPopover(agent: agent, model: model, effort: effort,
                                   onSelectAgent: onSelectAgent,
                                   onSelectModel: { onSelectModel($0); open = false },
                                   onSelectEffort: onSelectEffort,
                                   onClose: { open = false })
                    .environmentObject(controller)
                    .environmentObject(agents)
            }
        }
    }
}

enum EffortLabel {
    /// Compact segment label: `Medium` → `Med`, `Extra High` → `Extra`, `Maximum` → `Max`.
    static func short(_ name: String) -> String {
        switch name.lowercased().trimmingCharacters(in: .whitespaces) {
        case "medium", "med": return "Med"
        case "extra high", "extra-high", "xhigh", "x-high", "very high", "extra": return "Extra"
        case "maximum", "max": return "Max"
        case "minimal", "minimum", "min": return "Min"
        case "none", "off": return "Off"
        default: return name.count > 8 ? String(name.prefix(7)) + "…" : name.capitalized
        }
    }
}

/// Popover body: provider tabs, scrollable model list, inline Thinking/Effort segments, sign-in/reconnect footer.
/// Keyboard: ↑/↓ move, Return selects, ←/→ change effort, Tab switches provider, Esc closes.
struct ModelPickerPopover: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var agents: AgentManager
    let agent: AgentProvider
    let model: String?
    let effort: String?
    var onSelectAgent: (AgentProvider) -> Void
    var onSelectModel: (String) -> Void
    var onSelectEffort: (String) -> Void
    var onClose: () -> Void

    @State private var highlighted: Int?
    @FocusState private var focused: Bool

    var body: some View {
        let cat = agents.catalog(agent)
        let models = cat.modelOption?.options ?? []
        let currentModel = model ?? cat.modelOption?.currentValue
        VStack(alignment: .leading, spacing: 6) {
            providerTabs
            providerSubtitle

            PopoverDivider()
            PopoverSectionHeader(title: "Model")
            if models.isEmpty {
                HStack(spacing: 8) {
                    if agents.state(agent) == .starting { ProgressView().controlSize(.small) }
                    Text(emptyText)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textTertiary)
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        VStack(spacing: 1) {
                            ForEach(Array(models.enumerated()), id: \.element.id) { idx, choice in
                                PopoverRow(title: choice.name,
                                           subtitle: choice.description ?? ModelTagline.tagline(for: choice),
                                           isSelected: choice.value == currentModel,
                                           isHighlighted: highlighted == idx,
                                           action: { onSelectModel(choice.value) })
                                    .id(idx)
                            }
                        }
                    }
                    .frame(maxHeight: min(260, CGFloat(models.count) * 50))
                    .onChange(of: highlighted) { _, h in if let h { withAnimation(.easeOut(duration: 0.1)) { proxy.scrollTo(h) } } }
                }
            }

            if let effortOption = cat.effortOption, !effortOption.options.isEmpty {
                PopoverDivider()
                effortBar(effortOption)
            }

            footer
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear {
            focused = true
            agents.ensureCatalog(agent)
        }
        .onKeyPress(.downArrow) { move(+1, count: models.count); return .handled }
        .onKeyPress(.upArrow) { move(-1, count: models.count); return .handled }
        .onKeyPress(.return) {
            if let h = highlighted, models.indices.contains(h) { onSelectModel(models[h].value) } else { onClose() }
            return .handled
        }
        .onKeyPress(.leftArrow) { stepEffort(-1); return .handled }
        .onKeyPress(.rightArrow) { stepEffort(+1); return .handled }
        .onKeyPress(.tab) { switchProvider(); return .handled }
        .onKeyPress(.escape) { onClose(); return .handled }
    }

    // MARK: Sections

    private var providerTabs: some View {
        HStack(spacing: 4) {
            ForEach(AgentProvider.allCases) { p in
                let selected = p == agent
                Button { if !selected { highlighted = nil; onSelectAgent(p) } } label: {
                    HStack(spacing: 6) {
                        AgentIconView(provider: p, size: 13)
                        Text(p.displayName).font(.system(size: 12, weight: selected ? .semibold : .medium))
                        AgentStatusDot(state: agents.state(p), size: 6)
                    }
                    .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? Theme.popoverSelected : Theme.subtleFill))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(selected ? Theme.agentColor(p).opacity(0.45) : .clear, lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(p.displayName): \(agents.state(p).label)")
            }
        }
    }

    private var providerSubtitle: some View {
        let parts = [agents.accountLabels[agent], agents.serverInfoLabels[agent]].compactMap { $0 }
        let text = parts.isEmpty ? agents.state(agent).label : parts.joined(separator: " · ")
        return Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Theme.textTertiary)
            .lineLimit(1)
            .padding(.horizontal, 4)
    }

    private func effortBar(_ option: AgentConfigOption) -> some View {
        let current = effort ?? option.currentValue
        let label = option.category == "thought_level" || agent == .antigravity ? "Thinking" : "Effort"
        return HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
                .fixedSize()
            HStack(spacing: 2) {
                ForEach(option.options) { choice in
                    let selected = choice.value == current
                    Button { onSelectEffort(choice.value) } label: {
                        Text(EffortLabel.short(choice.name))
                            .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundStyle(selected ? Color.white : Theme.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(selected ? Theme.accent : .clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(choice.description ?? choice.name)
                }
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.subtleFill))
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder private var footer: some View {
        let state = agents.state(agent)
        switch state {
        case .authNeeded:
            PopoverDivider()
            PopoverRow(title: "Sign in to \(agent.displayName)…", subtitle: "Opens the sign-in flow, then reconnects",
                       action: { onClose(); controller.signIn(agent) }) {
                Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(Theme.warning)
            }
        case .error, .notStarted:
            PopoverDivider()
            PopoverRow(title: state == .notStarted ? "Connect" : "Reconnect", subtitle: state == .notStarted ? nil : state.label,
                       action: { if state == .notStarted { agents.ensureCatalog(agent) } else { controller.restartAgent(agent) } }) {
                Image(systemName: "arrow.clockwise").foregroundStyle(Theme.textSecondary)
            }
        case .missing:
            PopoverDivider()
            PopoverRow(title: "\(agent.displayName) isn't installed", subtitle: "Set its binary path in Settings…",
                       action: { onClose(); AppDelegate.shared?.showSettings(nil) }) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.danger)
            }
        case .ready, .starting:
            EmptyView()
        }
    }

    // MARK: Keyboard

    private var emptyText: String {
        switch agents.state(agent) {
        case .missing: return "Agent not installed"
        case .authNeeded: return "Sign in to load models"
        case .error: return "Couldn't load models"
        default: return "Loading models…"
        }
    }

    private func move(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        let cur = highlighted ?? (delta > 0 ? -1 : count)
        highlighted = (cur + delta + count) % count
    }

    private func stepEffort(_ delta: Int) {
        guard let option = agents.catalog(agent).effortOption, !option.options.isEmpty else { return }
        let current = effort ?? option.currentValue
        let idx = option.options.firstIndex { $0.value == current } ?? 0
        let next = clamp(idx + delta, 0, option.options.count - 1)
        if next != idx { onSelectEffort(option.options[next].value) }
    }

    private func switchProvider() {
        let all = AgentProvider.allCases
        let i = all.firstIndex(of: agent) ?? 0
        highlighted = nil
        onSelectAgent(all[(i + 1) % all.count])
    }
}

/// Short curated taglines when ACP gives no description.
enum ModelTagline {
    static func tagline(for choice: AgentConfigChoice) -> String? {
        let v = (choice.value + " " + choice.name).lowercased()
        if v.contains("opus") { return "Most capable for complex work" }
        if v.contains("fable") { return "Frontier reasoning" }
        if v.contains("sonnet") { return "Smart, efficient everyday model" }
        if v.contains("haiku") { return "Fastest for quick answers" }
        if v.contains("default") || v.contains("recommended") { return "Agent's recommended model" }
        if v.contains("flash") || v.contains("lite") { return "Fast and lightweight" }
        if v.contains("pro") { return "Deep reasoning" }
        return nil
    }
}

// MARK: - Toolbar / sidebar popovers

/// Agent status card: state, account, binary path + Connect / Restart / Sign in / Settings.
struct AgentStatusPopover: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var agents: AgentManager
    let provider: AgentProvider
    var onClose: () -> Void

    var body: some View {
        let state = agents.state(provider)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                AgentIconView(provider: provider, size: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(provider.displayName).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    HStack(spacing: 5) {
                        AgentStatusDot(state: state, size: 6)
                        Text(state.label).font(.system(size: 11)).foregroundStyle(Theme.textSecondary).lineLimit(2)
                    }
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            ForEach([agents.accountLabels[provider], agents.serverInfoLabels[provider], agents.resolvedPaths[provider]].compactMap { $0 }, id: \.self) { line in
                Text(line)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
            }
            PopoverDivider()
            PopoverRow(title: "Connect", action: { agents.ensureCatalog(provider) }) {
                Image(systemName: "bolt.horizontal").frame(width: 16).foregroundStyle(Theme.textSecondary)
            }
            .disabled(state == .missing || state == .ready)
            PopoverRow(title: "Test Connection", action: { onClose(); controller.testAgentConnection(provider) }) {
                Image(systemName: "stethoscope").frame(width: 16).foregroundStyle(Theme.textSecondary)
            }
            .disabled(state == .missing)
            PopoverRow(title: "Restart Agent", action: { onClose(); controller.restartAgent(provider) }) {
                Image(systemName: "arrow.clockwise").frame(width: 16).foregroundStyle(Theme.textSecondary)
            }
            .disabled(state == .missing)
            PopoverRow(title: "Sign in to \(provider.displayName)…", action: { onClose(); controller.signIn(provider) }) {
                Image(systemName: "person.crop.circle").frame(width: 16).foregroundStyle(Theme.textSecondary)
            }
            .disabled(state == .missing)
            PopoverDivider()
            PopoverRow(title: "Settings…", trailingText: "⌘,", action: { onClose(); AppDelegate.shared?.showSettings(nil) }) {
                Image(systemName: "gearshape").frame(width: 16).foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(width: 260)
    }
}

/// Default agent for new root blocks (toolbar pill).
struct AgentChooserPopover: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var agents: AgentManager
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            PopoverSectionHeader(title: "Default agent for new threads")
            ForEach(AgentProvider.allCases) { p in
                PopoverRow(title: p.displayName,
                           subtitle: agents.accountLabels[p] ?? agents.serverInfoLabels[p] ?? agents.state(p).label,
                           isSelected: p == controller.composerAgent,
                           action: { controller.setCanvasDefaultAgent(p); onClose() }) {
                    ZStack(alignment: .bottomTrailing) {
                        AgentIconView(provider: p, size: 16)
                        AgentStatusDot(state: agents.state(p), size: 6)
                            .overlay(Circle().stroke(Theme.popoverBackground, lineWidth: 1))
                            .offset(x: 2, y: 2)
                    }
                }
            }
        }
        .frame(width: 250)
    }
}

/// System / Dark / Light.
struct ThemePickerPopover: View {
    @EnvironmentObject var controller: WorkspaceController
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            PopoverSectionHeader(title: "Theme")
            ForEach(AppearanceMode.allCases, id: \.self) { mode in
                PopoverRow(title: mode.label,
                           subtitle: mode == .system ? "Follow macOS appearance" : nil,
                           isSelected: mode == controller.preferences.appearance,
                           action: { controller.updatePreferences { $0.appearance = mode }; onClose() }) {
                    Image(systemName: mode.iconName).frame(width: 16).foregroundStyle(Theme.textSecondary)
                }
            }
        }
        .frame(width: 210)
    }
}
