import AppKit
import Foundation

extension WorkspaceController {
    /// Sign-in helper: ACP `authenticate` for Antigravity OAuth when offered, else a Terminal login.
    func signIn(_ p: AgentProvider) {
        signInProvider = nil
        Task {
            if p == .antigravity, agents.authMethods(p).contains("oauth-personal") {
                do {
                    try await agents.authenticate(p, methodId: "oauth-personal")
                    return
                } catch {
                    // Fall through to the Terminal flow.
                }
            }
            openTerminalLogin(p)
        }
    }

    func openTerminalLogin(_ p: AgentProvider) {
        let home = NSHomeDirectory()
        let command: String
        switch p {
        case .antigravity:
            let agy = BinaryResolver.resolve(.antigravity, override: preferences.binaryOverride(for: .antigravity)) ?? "\(home)/.local/bin/agy"
            command = "\(Self.shellQuote(agy))"
        case .claude:
            let candidates = ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            let claude = candidates.first(where: BinaryResolver.isExecutable) ?? "claude"
            command = "\(Self.shellQuote(claude)) auth login"
        case .codex:
            let codex = BinaryResolver.resolve(.codex, override: preferences.binaryOverride(for: .codex)) ?? "codex"
            do {
                try FileManager.default.createDirectory(at: agents.codexHome, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            } catch {
                showToast("Could not create Auth’s Codex storage.", isError: true)
                return
            }
            let root = Self.shellQuote(agents.codexHome.path)
            command = "CODEX_HOME=\(root) CODEX_SQLITE_HOME=\(root) \(Self.shellQuote(codex)) login"
        }
        let script = """
        #!/bin/zsh -l
        export PATH="\(BinaryResolver.augmentedPath(base: ProcessInfo.processInfo.environment["PATH"]))"
        clear
        echo "Signing in to \(p.displayName) for Auth…"
        echo
        \(command)
        echo
        echo "When sign-in is complete, return to Auth and press Retry."
        """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("auth-signin-\(p.rawValue).command")
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        } catch {
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        if let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
            NSWorkspace.shared.open([url], withApplicationAt: terminal, configuration: config)
        } else {
            NSWorkspace.shared.open(url)
        }
        // Next prompt starts a fresh agent process that picks up the new credentials.
        awaitingSignInReturn.insert(p)
        if !isStreaming(on: p) { agents.terminate(p) }
    }

    func isStreaming(on p: AgentProvider) -> Bool {
        sessionOwners.values.contains { owner in documents[owner.canvas]?.block(owner.block)?.agent == p }
    }

    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    func restartAgent(_ p: AgentProvider) {
        for owner in sessionOwners.values where documents[owner.canvas]?.block(owner.block)?.agent == p {
            stopBlock(owner.block, canvasId: owner.canvas)
        }
        agents.terminate(p)
        agents.ensureCatalog(p)
    }
}
