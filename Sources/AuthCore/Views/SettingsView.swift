import AppKit
import SwiftUI

/// Theme, default agent, composer shortcut, agent binary paths, sign-in helpers.
struct SettingsView: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var agents: AgentManager

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: Binding(get: { controller.preferences.appearance },
                                                   set: { v in controller.updatePreferences { $0.appearance = v } })) {
                    ForEach(AppearanceMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Typography", selection: Binding(get: { controller.preferences.useSystemFont },
                                                        set: { v in controller.updatePreferences { $0.useSystemFont = v } })) {
                    Text("Antigravity (Geometric)").tag(false)
                    Text("System (SF Pro)").tag(true)
                }
                .pickerStyle(.segmented)
            }

            Section("Composer") {
                Picker("Default agent", selection: Binding(get: { controller.preferences.defaultAgent },
                                                           set: { v in controller.updatePreferences { $0.defaultAgent = v } })) {
                    ForEach(AgentProvider.allCases) { Text($0.displayName).tag($0) }
                }
                Picker("Default tool permissions", selection: Binding(get: { controller.preferences.defaultPermissionPolicy },
                                                                      set: { v in controller.updatePreferences { $0.defaultPermissionPolicy = v } })) {
                    ForEach(PermissionPolicy.allCases) { p in
                        Text(p.shortLabel).tag(p)
                    }
                }
                Picker("Send with", selection: Binding(get: { controller.preferences.sendWithCommandReturn },
                                                       set: { v in controller.updatePreferences { $0.sendWithCommandReturn = v } })) {
                    Text("Return  (⇧Return for newline)").tag(false)
                    Text("⌘Return  (Return for newline)").tag(true)
                }
            }

            Section("Agents") {
                ForEach(AgentProvider.allCases) { p in AgentSettingsRow(provider: p) }
            }

            Section("Notifications, Power & Worktrees") {
                Toggle("Notify when background turn finishes or needs approval", isOn: Binding(
                    get: { controller.preferences.notificationsEnabled },
                    set: { v in controller.updatePreferences { $0.notificationsEnabled = v } }
                ))
                Toggle("Play alert sound on completion or approval", isOn: Binding(
                    get: { controller.preferences.notificationSoundEnabled },
                    set: { v in controller.updatePreferences { $0.notificationSoundEnabled = v } }
                ))
                Toggle("Keep Mac awake while an agent is streaming", isOn: Binding(
                    get: { controller.preferences.keepAwakeWhileStreaming },
                    set: { v in
                        controller.updatePreferences { $0.keepAwakeWhileStreaming = v }
                        controller.updateAttentionTracking()
                    }
                ))
                Toggle("Isolate parallel “Ask Both” coding runs in git worktrees", isOn: Binding(
                    get: { controller.preferences.isolateAskBothWorktrees },
                    set: { v in controller.updatePreferences { $0.isolateAskBothWorktrees = v } }
                ))
            }

            PerformanceSettingsSection(monitor: controller.resourceMonitor)

            QuickCommandsSettingsSection()

            Section("Data") {
                LabeledContent("Storage") {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([controller.store.root]) }
                }
                Text(controller.store.root.path)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .frame(minHeight: 540)
        .preferredColorScheme(controller.preferences.appearance.colorScheme)
    }
}

struct AgentSettingsRow: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var agents: AgentManager
    let provider: AgentProvider
    @State private var draft = ""
    @State private var testing = false
    @State private var testStatus: (ok: Bool, text: String)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                AgentIconView(provider: provider, size: 16)
                Text(provider.displayName).font(.headline)
                Circle().fill(AgentStatusFooter.color(agents.state(provider))).frame(width: 7, height: 7)
                Text(agents.state(provider).label).foregroundStyle(.secondary).font(.callout)
                if let label = agents.accountLabels[provider] {
                    Text("· \(label)").foregroundStyle(.secondary).font(.callout)
                }
                Spacer()
                Button(testing ? "Testing…" : "Test Connection") { runTest() }
                    .disabled(testing || agents.state(provider) == .missing)
                Button("Sign in…") { controller.signIn(provider) }
                    .disabled(agents.state(provider) == .missing)
                Button("Restart") { controller.restartAgent(provider) }
                    .disabled(agents.state(provider) == .missing)
            }
            if let serverInfo = agents.serverInfoLabels[provider] {
                Text(serverInfo)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            if let testStatus {
                Label(testStatus.text, systemImage: testStatus.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(testStatus.ok ? Theme.success : Theme.danger)
            }
            HStack {
                TextField("Binary path override (optional)", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .onSubmit(apply)
                Button("Browse…") { browse() }
                Button("Apply", action: apply)
            }
            Text("Resolved: \(agents.resolvedPaths[provider] ?? "not found — expected \(BinaryResolver.candidates(for: provider).first ?? "")")")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(agents.resolvedPaths[provider] == nil ? Theme.danger : .secondary)
                .textSelection(.enabled)
        }
        .padding(.vertical, 4)
        .onAppear { draft = controller.preferences.binaryOverrides[provider.rawValue] ?? "" }
    }

    private func runTest() {
        testing = true
        testStatus = nil
        Task {
            let res = await agents.testConnection(provider)
            await MainActor.run {
                testing = false
                switch res {
                case .success(let msg): testStatus = (true, msg)
                case .failure(let err): testStatus = (false, AgentManager.short(err))
                }
            }
        }
    }

    private func apply() {
        let value = draft.trimmingCharacters(in: .whitespaces)
        controller.updatePreferences { prefs in
            if value.isEmpty { prefs.binaryOverrides[provider.rawValue] = nil } else { prefs.binaryOverrides[provider.rawValue] = value }
        }
        if !controller.isStreaming(on: provider) { agents.terminate(provider) }
        agents.refreshBinaryStatus()
    }

    private func browse() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: provider == .antigravity ? NSHomeDirectory() + "/.local/bin" : "/opt/homebrew/bin")
        panel.message = "Choose the \(BinaryResolver.executableName(for: provider)) executable"
        if panel.runModal() == .OK, let url = panel.url {
            draft = url.path
            apply()
        }
    }
}

struct PerformanceSettingsSection: View {
    @EnvironmentObject var controller: WorkspaceController
    @ObservedObject var monitor: ResourceMonitor

    var body: some View {
        Section("Performance & Resources") {
            HStack(spacing: 16) {
                stat("FPS", monitor.fps > 0 ? "\(Int(monitor.fps.rounded()))" : "—")
                stat("Auth RAM", String(format: "%.0f MB", monitor.authMemoryMB))
                stat("Agent Workers", String(format: "%.0f MB", monitor.agentMemoryMB))
                stat("CPU", String(format: "%.1f%%", monitor.cpuPercent))
                Spacer()
                Button("Sleep Idle Agents") { controller.sleepIdleAgentsNow() }
            }
            .padding(.vertical, 2)

            ForEach(AgentProvider.allCases) { provider in
                if let metrics = monitor.workers[provider] {
                    LabeledContent("\(provider.displayName) worker") {
                        let cpu = metrics.cpuPercent.map { String(format: "%.1f%% CPU", $0) } ?? "Sampling CPU…"
                        Text(String(format: "%.1f MB", metrics.memoryMB) + " · " + cpu + " · PID \(metrics.pid)")
                            .font(.caption.monospacedDigit())
                    }
                }
            }

            Toggle("Show live Performance HUD (⌘⇧I)", isOn: Binding(
                get: { controller.preferences.showPerformanceHUD },
                set: { v in controller.updatePreferences { $0.showPerformanceHUD = v } }
            ))

            Picker("Sleep idle agent workers after", selection: Binding(
                get: { controller.preferences.idleAgentSleepMinutes },
                set: { v in controller.updatePreferences { $0.idleAgentSleepMinutes = v } }
            )) {
                Text("Never").tag(0)
                Text("5 minutes").tag(5)
                Text("15 minutes").tag(15)
                Text("30 minutes").tag(30)
            }
        }
        .onAppear { monitor.beginObserving(hostWindow: NSApp.keyWindow) }
        .onDisappear { monitor.endObserving() }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 10.5)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 13, weight: .semibold).monospacedDigit())
        }
    }
}

struct QuickCommandsSettingsSection: View {
    @EnvironmentObject var controller: WorkspaceController
    @State private var newTrigger = ""
    @State private var newTitle = ""
    @State private var newTemplate = ""

    var body: some View {
        Section("Quick Commands (/trigger)") {
            ForEach(controller.preferences.quickCommands) { cmd in
                HStack(spacing: 8) {
                    Text("/\(cmd.trigger)")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(cmd.title).font(.system(size: 12, weight: .medium))
                        Text(cmd.template.replacingOccurrences(of: "\n", with: " "))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if !cmd.isBuiltIn {
                        Button("Delete", role: .destructive) {
                            controller.updatePreferences { prefs in
                                prefs.quickCommands.removeAll { $0.id == cmd.id }
                            }
                        }
                        .controlSize(.small)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    TextField("trigger (e.g. perf)", text: $newTrigger)
                        .textFieldStyle(.roundedBorder)
                    TextField("Title", text: $newTitle)
                        .textFieldStyle(.roundedBorder)
                }
                HStack {
                    TextField("Template (supports {{input}} and {{selection}})", text: $newTemplate)
                        .textFieldStyle(.roundedBorder)
                    Button("Add") {
                        let trig = newTrigger.trimmingCharacters(in: .whitespacesAndNewlines)
                            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        let tmpl = newTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trig.isEmpty, !tmpl.isEmpty else { return }
                        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cmd = QuickCommand(trigger: trig, title: title.isEmpty ? "/\(trig)" : title, template: tmpl, isBuiltIn: false)
                        controller.updatePreferences { $0.quickCommands.append(cmd) }
                        newTrigger = ""; newTitle = ""; newTemplate = ""
                    }
                    .disabled(newTrigger.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || newTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(.top, 4)
        }
    }
}
