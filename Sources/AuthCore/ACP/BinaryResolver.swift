import Foundation

/// Finder/Dock/Spotlight launches inherit a minimal `PATH` (`/usr/bin:/bin:/usr/sbin:/sbin`) and never
/// read `~/.zshrc`. Every spawned agent therefore gets an augmented PATH, and binaries are probed at
/// explicit well-known locations first.
enum BinaryResolver {
    static var home: String { NSHomeDirectory() }

    /// Augmented PATH: well-known tool dirs first, then the inherited PATH (de-duplicated).
    static func augmentedPath(base: String?, home: String = BinaryResolver.home) -> String {
        let preferred = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "\(home)/.nvm/current/bin",
            "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        ]
        let inherited = (base ?? "").split(separator: ":").map(String.init).filter { !$0.isEmpty }
        var seen = Set<String>()
        return (preferred + inherited).filter { seen.insert($0).inserted }.joined(separator: ":")
    }

    /// Environment for agent child processes.
    ///
    /// Markers of an enclosing Claude Code session (present only when Auth itself is started from a
    /// Claude Code terminal) are removed so the spawned agents behave exactly as they do from Finder.
    static func agentEnvironment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        let nestedSession = env["CLAUDECODE"] != nil
        for key in env.keys {
            if key == "CLAUDECODE" || key.hasPrefix("CLAUDE_CODE_") || key.hasPrefix("CLAUDE_AGENT_SDK")
                || key == "CLAUDE_PID" || key == "CLAUDE_EFFORT" || key == "CLAUDE_PREVIEW_CLASSIFIER_FLOOR"
                || key == "AI_AGENT" || key == "__CFBundleIdentifier" {
                env.removeValue(forKey: key)
            }
        }
        if nestedSession { env.removeValue(forKey: "ANTHROPIC_BASE_URL") }
        let home = env["HOME"] ?? NSHomeDirectory()
        env["HOME"] = home
        env["PATH"] = augmentedPath(base: env["PATH"], home: home)
        if env["USER"] == nil { env["USER"] = NSUserName() }
        if env["LOGNAME"] == nil { env["LOGNAME"] = NSUserName() }
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        return env
    }

    static func candidates(for provider: AgentProvider, home: String = BinaryResolver.home) -> [String] {
        switch provider {
        case .antigravity:
            return ["\(home)/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
        case .claude:
            return ["/opt/homebrew/bin/claude-agent-acp", "/usr/local/bin/claude-agent-acp",
                    "\(home)/.local/bin/claude-agent-acp", "\(home)/.nvm/current/bin/claude-agent-acp"]
        case .codex:
            return ["/opt/homebrew/bin/codex", "/usr/local/bin/codex", "\(home)/.local/bin/codex",
                    "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"]
        }
    }

    static func executableName(for provider: AgentProvider) -> String {
        switch provider {
        case .antigravity: return "agy"
        case .claude: return "claude-agent-acp"
        case .codex: return "codex"
        }
    }

    static func launchArguments(for provider: AgentProvider) -> [String] {
        switch provider {
        case .antigravity: return ["acp"]
        case .claude: return []
        case .codex: return ["app-server", "--listen", "stdio://"]
        }
    }

    static func isExecutable(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && !isDir.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }

    /// Resolution order: manual override → explicit well-known paths → augmented PATH lookup.
    static func resolve(_ provider: AgentProvider, override: String? = nil,
                        environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        if let o = override.map({ ($0 as NSString).expandingTildeInPath }), isExecutable(o) { return o }
        let home = environment["HOME"] ?? NSHomeDirectory()
        for c in candidates(for: provider, home: home) where isExecutable(c) { return c }
        return which(executableName(for: provider), path: augmentedPath(base: environment["PATH"], home: home))
    }

    static func which(_ name: String, path: String) -> String? {
        for dir in path.split(separator: ":") {
            let p = "\(dir)/\(name)"
            if isExecutable(p) { return p }
        }
        return nil
    }

    /// For `#!/usr/bin/env node` scripts, confirm `node` is reachable on the augmented PATH.
    static func interpreterProblem(for binary: String, environment: [String: String]) -> String? {
        guard let handle = FileHandle(forReadingAtPath: binary) else { return nil }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 128)) ?? Data()
        guard let line = String(data: head, encoding: .utf8)?.split(separator: "\n").first,
              line.hasPrefix("#!") else { return nil }
        let parts = line.dropFirst(2).split(separator: " ").map(String.init)
        guard parts.first == "/usr/bin/env", parts.count >= 2 else { return nil }
        let interpreter = parts.last!
        if which(interpreter, path: environment["PATH"] ?? "") == nil {
            return "'\(interpreter)' was not found on PATH (needed by \(binary))."
        }
        return nil
    }
}
