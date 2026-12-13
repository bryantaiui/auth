import AppKit
import SwiftUI

/// Borderless Antigravity-style model & effort trigger in the composer.
struct UnifiedAgentModelPicker: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    @EnvironmentObject var agents: AgentManager
    let agent: AgentProvider
    let model: String?
    let effort: String?
    var automaticTitle: String? = nil
    var routingParentId: UUID? = nil
    var onSelectAuto: (() -> Void)? = nil
    var onSelectAgent: (AgentProvider) -> Void
    var onSelectModel: (String) -> Void
    var onSelectEffort: (String) -> Void
    var onSelectChoice: ((AgentProvider, String?, String?) -> Void)? = nil

    @State private var open = false
    @State private var hovering = false

    var body: some View {
        let cat = agents.catalog(agent)
        let effectiveModel = model ?? cat.modelOption?.currentValue
        let modelName = cat.modelOption?.displayName(for: effectiveModel)
        let effortOption = cat.effortOption(for: effectiveModel)
        let effortName = effortOption?.displayName(for: effort ?? effortOption?.currentValue)

        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                if let automaticTitle {
                    Image(systemName: automaticTitle == "Auto" ? "sparkles" : "lock")
                        .font(.system(size: 12, weight: .medium))
                } else {
                    ModelIconView(provider: agent, modelValue: effectiveModel, modelName: modelName, size: 13)
                }
                Text(automaticTitle ?? modelName ?? agent.displayName)
                    .font(Theme.font(12.5, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                if automaticTitle == nil, let effortName {
                    Text(EffortLabel.short(effortName))
                        .font(Theme.font(12, weight: .regular))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovering || open ? Theme.popoverHover : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(automaticTitle == nil ? "\(agent.displayName) · \(modelName ?? "model") · \(effortName ?? "default effort")"
              : "Auth chooses the model and reasoning effort when you send.")
        .popover(isPresented: $open, arrowEdge: .top) {
            AuthPopoverContainer(width: 338, padding: 8) {
                ModelPickerPopover(
                    agent: agent,
                    model: model,
                    effort: effort,
                    automaticTitle: automaticTitle,
                    routingParentId: routingParentId,
                    onSelectAuto: onSelectAuto,
                    onSelectAgent: onSelectAgent,
                    onSelectModel: onSelectModel,
                    onSelectEffort: onSelectEffort,
                    onSelectChoice: onSelectChoice,
                    onClose: { open = false }
                )
                .environmentObject(controller)
                .environmentObject(session)
                .environmentObject(agents)
            }
        }
        .id("composer-agent-picker")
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

/// Unified Antigravity-style model selector across Antigravity and Claude, with inline effort drill-down and View Usage.
struct ModelPickerPopover: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    @EnvironmentObject var agents: AgentManager
    let agent: AgentProvider
    let model: String?
    let effort: String?
    var automaticTitle: String? = nil
    var routingParentId: UUID? = nil
    var onSelectAuto: (() -> Void)? = nil
    var onSelectAgent: (AgentProvider) -> Void
    var onSelectModel: (String) -> Void
    var onSelectEffort: (String) -> Void
    var onSelectChoice: ((AgentProvider, String?, String?) -> Void)? = nil
    var onClose: () -> Void

    struct FlatItem: Identifiable {
        let provider: AgentProvider
        let choice: AgentConfigChoice
        var id: String { "\(provider.rawValue)::\(choice.value)" }
    }

    @State private var highlighted: Int?
    @State private var effortDrill: FlatItem?
    @State private var showAllClaude = false
    @FocusState private var focused: Bool

    private static let primaryClaudeValues: Set<String> = ["default", "opus", "fable", "sonnet", "haiku"]

    var body: some View {
        let items = visibleItems
        VStack(alignment: .leading, spacing: 2) {
            if let drill = effortDrill {
                effortSubpage(for: drill)
            } else {
                mainModelList(items: items)
            }
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear {
            focused = true
            for p in AgentProvider.allCases where agents.catalog(p).configOptions.isEmpty {
                agents.ensureCatalog(p)
            }
        }
        .onKeyPress(.downArrow) {
            guard effortDrill == nil else { return .ignored }
            move(+1, count: items.count)
            return .handled
        }
        .onKeyPress(.upArrow) {
            guard effortDrill == nil else { return .ignored }
            move(-1, count: items.count)
            return .handled
        }
        .onKeyPress(.return) {
            if effortDrill != nil {
                effortDrill = nil
                onClose()
                return .handled
            }
            if let h = highlighted, items.indices.contains(h) {
                pickModel(items[h])
            } else {
                onClose()
            }
            return .handled
        }
        .onKeyPress(.leftArrow) {
            if effortDrill != nil {
                effortDrill = nil
                return .handled
            }
            stepEffort(-1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            if effortDrill == nil, let h = highlighted, items.indices.contains(h) {
                if let eOpt = agents.catalog(items[h].provider).effortOption(for: items[h].choice.value), !eOpt.options.isEmpty {
                    effortDrill = items[h]
                    return .handled
                }
            }
            stepEffort(+1)
            return .handled
        }
        .onKeyPress(.escape) {
            if effortDrill != nil {
                effortDrill = nil
            } else {
                onClose()
            }
            return .handled
        }
    }

    // MARK: Main List

    @ViewBuilder
    private func mainModelList(items: [FlatItem]) -> some View {
        let agyModels = antigravityItems
        let claudeModels = claudeItems
        let codexModels = codexItems
        let allClaudeCount = agents.catalog(.claude).modelOption?.options.count ?? 0

        if let onSelectAuto {
            PopoverRow(title: "Auto", subtitle: "Choose a model and effort for each turn",
                       action: { onSelectAuto(); onClose() }) {
                Image(systemName: automaticTitle == "Auto" ? "checkmark" : "sparkles")
            }
            if let doc = session.activeCanvas, let parent = doc.block(routingParentId), !parent.status.isActive {
                let lock = AutoRouting.branchLock(from: parent, in: doc)
                if lock != nil {
                    PopoverRow(title: "Unlock This Branch", action: {
                        session.setBranchRouting(.automatic, from: parent.id)
                        onSelectAuto()
                        onClose()
                    }) { Image(systemName: "lock.open") }
                }
                let target = automaticTitle == nil
                    ? AgentRunChoice(provider: agent, model: model, effort: effort)
                    : AgentRunChoice(provider: parent.agent, model: parent.modelId, effort: parent.effortLevel)
                if target != lock {
                    PopoverRow(title: "Lock Branch to \(target.provider.displayName)", action: {
                        session.setBranchRouting(.locked(target), from: parent.id)
                        onSelectAuto()
                        onClose()
                    }) { Image(systemName: "lock") }
                }
            }
            PopoverDivider()
        }

        Text(onSelectAuto == nil ? "Model" : "Model for Next Turn")
            .font(Theme.font(12, weight: .medium))
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 10)
            .padding(.top, 4)
            .padding(.bottom, 4)

        if agyModels.isEmpty && claudeModels.isEmpty && codexModels.isEmpty {
            HStack(spacing: 8) {
                if agents.state(agent) == .starting { ProgressView().controlSize(.small) }
                Text(emptyText(for: agent))
                    .font(Theme.font(12.5))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(agyModels.enumerated()), id: \.element.id) { idx, item in
                            modelRow(item: item, globalIndex: idx)
                                .id(idx)
                        }

                        if !agyModels.isEmpty && !claudeModels.isEmpty {
                            PopoverDivider()
                        }

                        if !claudeModels.isEmpty {
                            HStack(spacing: 6) {
                                Text("Claude")
                                    .font(Theme.font(11.5, weight: .medium))
                                    .foregroundStyle(Theme.textTertiary)
                                if let label = agents.accountLabels[.claude] {
                                    Text("· \(label)")
                                        .font(Theme.font(11))
                                        .foregroundStyle(Theme.textTertiary)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)

                            let offset = agyModels.count
                            ForEach(Array(claudeModels.enumerated()), id: \.element.id) { idx, item in
                                modelRow(item: item, globalIndex: offset + idx)
                                    .id(offset + idx)
                            }

                            if allClaudeCount > claudeModels.count && !showAllClaude {
                                Button {
                                    withAnimation(.easeOut(duration: 0.14)) { showAllClaude = true }
                                } label: {
                                    HStack(spacing: 6) {
                                        Text("More Claude models (\(allClaudeCount - claudeModels.count))")
                                            .font(Theme.font(12))
                                            .foregroundStyle(Theme.textTertiary)
                                        Spacer()
                                        Image(systemName: "chevron.down")
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(Theme.textTertiary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        if !codexModels.isEmpty {
                            PopoverDivider()
                            Text("Codex")
                                .font(Theme.font(11.5, weight: .medium))
                                .foregroundStyle(Theme.textTertiary)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                            let offset = agyModels.count + claudeModels.count
                            ForEach(Array(codexModels.enumerated()), id: \.element.id) { index, item in
                                modelRow(item: item, globalIndex: offset + index).id(offset + index)
                            }
                        }
                    }
                }
                .frame(maxHeight: 330)
                .onChange(of: highlighted) { _, h in
                    if let h { withAnimation(.easeOut(duration: 0.1)) { proxy.scrollTo(h) } }
                }
            }
        }

        statusFooter

        PopoverDivider()
        Button {
            onClose()
            DispatchQueue.main.async { session.showUsageModal = true }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "gauge.with.needle")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 16)
                Text("View Usage")
                    .font(Theme.font(13, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverRowButtonStyle())
    }

    private func modelRow(item: FlatItem, globalIndex: Int) -> some View {
        let cat = agents.catalog(item.provider)
        let activeModel = (item.provider == agent ? model : controller.defaultModel(for: item.provider))
            ?? cat.modelOption?.currentValue
        let isSelected = automaticTitle == nil && item.provider == agent && item.choice.value == activeModel
        let activeEffortVal = (item.provider == agent ? effort : controller.defaultEffort(for: item.provider))
            ?? cat.effortOption?.currentValue
        let itemEffort = cat.effortOption(for: item.choice.value)
        let effortName = itemEffort?.displayName(for: activeEffortVal)
        let hasEffort = (itemEffort?.options.isEmpty == false)

        return HStack(spacing: 9) {
            Button {
                pickModel(item)
            } label: {
                HStack(spacing: 9) {
                    ModelIconView(provider: item.provider, modelValue: item.choice.value, modelName: item.choice.name, size: 15)
                    Text(item.choice.name)
                        .font(Theme.font(13, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    if let effortName {
                        Text(effortName)
                            .font(Theme.font(12.5, weight: .regular))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isSelected {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.textPrimary)
            }

            if hasEffort {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) { effortDrill = item }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                        .frame(width: 20, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Choose thinking / effort level")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Theme.popoverSelected : (highlighted == globalIndex ? Theme.popoverHover : .clear))
        )
        .onHover { inside in
            if inside { highlighted = globalIndex } else if highlighted == globalIndex { highlighted = nil }
        }
        .help(item.choice.description ?? item.choice.name)
    }

    // MARK: Effort Drill-Down

    @ViewBuilder
    private func effortSubpage(for item: FlatItem) -> some View {
        let cat = agents.catalog(item.provider)
        let effortOpt = cat.effortOption(for: item.choice.value)
        let choices = effortOpt?.options ?? []
        let current = (item.provider == agent ? effort : controller.defaultEffort(for: item.provider))
            ?? effortOpt?.currentValue

        Button {
            withAnimation(.easeOut(duration: 0.14)) { effortDrill = nil }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 10, weight: .bold))
                ModelIconView(provider: item.provider, modelValue: item.choice.value, modelName: item.choice.name, size: 13)
                Text(item.choice.name)
                    .font(Theme.font(12.5, weight: .semibold))
                    .lineLimit(1)
                Spacer()
            }
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        PopoverDivider()

        ForEach(choices) { choice in
            let isSelected = choice.value == current
            PopoverRow(
                title: choice.name,
                subtitle: choice.description,
                isSelected: isSelected,
                action: {
                    pickModelAndEffort(item, effortValue: choice.value)
                }
            )
        }
    }

    // MARK: Status Footer

    @ViewBuilder
    private var statusFooter: some View {
        let state = agents.state(agent)
        switch state {
        case .authNeeded:
            PopoverDivider()
            PopoverRow(title: "Sign in to \(agent.displayName)…", subtitle: "Opens sign-in flow, then reconnects",
                       action: { onClose(); controller.signIn(agent) }) {
                Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(Theme.warning)
            }
        case .error:
            PopoverDivider()
            PopoverRow(title: "Reconnect \(agent.displayName)", subtitle: state.label,
                       action: { controller.restartAgent(agent) }) {
                Image(systemName: "arrow.clockwise").foregroundStyle(Theme.textSecondary)
            }
        case .missing:
            PopoverDivider()
            PopoverRow(title: "\(agent.displayName) isn't installed", subtitle: "Set its binary path in Settings…",
                       action: { onClose(); AppDelegate.shared?.showSettings(nil) }) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.danger)
            }
        case .ready, .starting, .notStarted:
            EmptyView()
        }
    }

    // MARK: Data & Actions

    private var antigravityItems: [FlatItem] {
        (agents.catalog(.antigravity).modelOption?.options ?? []).map {
            FlatItem(provider: .antigravity, choice: $0)
        }
    }

    private var claudeItems: [FlatItem] {
        let all = agents.catalog(.claude).modelOption?.options ?? []
        let filtered: [AgentConfigChoice]
        if showAllClaude || all.count <= 6 {
            filtered = all
        } else {
            let primary = all.filter { Self.primaryClaudeValues.contains($0.value) }
            filtered = primary.isEmpty ? Array(all.prefix(5)) : primary
        }
        return filtered.map { FlatItem(provider: .claude, choice: $0) }
    }

    private var codexItems: [FlatItem] {
        (agents.catalog(.codex).modelOption?.options ?? []).map { FlatItem(provider: .codex, choice: $0) }
    }

    private var visibleItems: [FlatItem] {
        antigravityItems + claudeItems + codexItems
    }

    private func pickModel(_ item: FlatItem) {
        let eff = (item.provider == agent ? effort : controller.defaultEffort(for: item.provider))
            ?? agents.catalog(item.provider).effortOption?.currentValue
        if let onSelectChoice {
            onSelectChoice(item.provider, item.choice.value, eff)
        } else {
            if item.provider != agent { onSelectAgent(item.provider) }
            controller.rememberComposerChoice(agent: item.provider, model: item.choice.value, effort: eff)
            DispatchQueue.main.async { onSelectModel(item.choice.value) }
        }
        onClose()
    }

    private func pickModelAndEffort(_ item: FlatItem, effortValue: String) {
        if let onSelectChoice {
            onSelectChoice(item.provider, item.choice.value, effortValue)
        } else {
            if item.provider != agent { onSelectAgent(item.provider) }
            controller.rememberComposerChoice(agent: item.provider, model: item.choice.value, effort: effortValue)
            DispatchQueue.main.async {
                onSelectModel(item.choice.value)
                onSelectEffort(effortValue)
            }
        }
        onClose()
    }

    private func emptyText(for p: AgentProvider) -> String {
        switch agents.state(p) {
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
        guard let option = agents.catalog(agent).effortOption(for: model), !option.options.isEmpty else { return }
        let current = effort ?? option.currentValue
        let idx = option.options.firstIndex { $0.value == current } ?? 0
        let next = clamp(idx + delta, 0, option.options.count - 1)
        if next != idx { onSelectEffort(option.options[next].value) }
    }
}

private struct HoverRowButtonStyle: ButtonStyle {
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(configuration.isPressed || hovering ? Theme.popoverHover : .clear))
            .onHover { hovering = $0 }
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
    @EnvironmentObject var session: WindowSession
    @EnvironmentObject var agents: AgentManager
    let provider: AgentProvider
    var onClose: () -> Void

    var body: some View {
        let state = agents.state(provider)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                AgentIconView(provider: provider, size: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(provider.displayName).font(Theme.font(12.5, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    HStack(spacing: 5) {
                        AgentStatusDot(state: state, size: 6)
                        Text(state.label).font(Theme.font(11)).foregroundStyle(Theme.textSecondary).lineLimit(2)
                    }
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            ForEach([agents.accountLabels[provider], agents.serverInfoLabels[provider], agents.resolvedPaths[provider]].compactMap { $0 }, id: \.self) { line in
                Text(line)
                    .font(Theme.font(11))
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
    @EnvironmentObject var session: WindowSession
    @EnvironmentObject var agents: AgentManager
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            PopoverSectionHeader(title: "Default agent for new threads")
            ForEach(AgentProvider.allCases) { p in
                PopoverRow(title: p.displayName,
                           subtitle: agents.accountLabels[p] ?? agents.serverInfoLabels[p] ?? agents.state(p).label,
                           isSelected: p == session.composerAgent,
                           action: { session.setCanvasDefaultAgent(p); onClose() }) {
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
    @EnvironmentObject var session: WindowSession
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
