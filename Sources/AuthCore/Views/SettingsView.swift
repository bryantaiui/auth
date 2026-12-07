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
            }

            Section("Composer") {
                Picker("Default agent", selection: Binding(get: { controller.preferences.defaultAgent },
                                                           set: { v in controller.updatePreferences { $0.defaultAgent = v } })) {
                    ForEach(AgentProvider.allCases) { Text($0.displayName).tag($0) }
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
