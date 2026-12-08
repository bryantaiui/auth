import Foundation

enum AgentConnectionState: Equatable {
    case notStarted
    case starting
    case ready
    case authNeeded(String?)
    case missing
    case error(String)

    var label: String {
        switch self {
        case .notStarted: return "Not started"
        case .starting: return "Connecting…"
        case .ready: return "Ready"
        case .authNeeded: return "Sign-in needed"
        case .missing: return "Binary missing"
        case .error(let m): return m
        }
    }
}

/// Owns one long-lived `ACPClient` per provider (lazily spawned), sessions, per-session config
/// state, auth status, and the event fan-out to `WorkspaceController`.
@MainActor
final class AgentManager: ObservableObject {
    @Published private(set) var states: [AgentProvider: AgentConnectionState] = [:]
    @Published private(set) var catalogs: [AgentProvider: AgentCatalog] = [:]
    @Published private(set) var accountLabels: [AgentProvider: String] = [:]
    @Published private(set) var serverInfoLabels: [AgentProvider: String] = [:]
    @Published private(set) var resolvedPaths: [AgentProvider: String] = [:]

    var binaryOverrides: [AgentProvider: String] = [:]
    let probeDirectory: URL

    /// Stream events: (provider, sessionId, update).
    var onSessionUpdate: ((AgentProvider, String, JSONValue) -> Void)?
    var onPromptUsage: ((AgentProvider, String, JSONValue) -> Void)?
    var onRateLimitEvent: ((AgentProvider, String, JSONValue) -> Void)?
    var onPermissionRequest: ((PendingPermissionRequest) -> Void)?
    var onAgentExited: ((AgentProvider) -> Void)?

    /// Spawns on-demand + tracks last activity timestamp per provider for idle sleep.
    var onCatalogUpdated: (([AgentProvider: AgentCatalog]) -> Void)?
    private(set) var lastActivityAt: [AgentProvider: Date] = [:]

    private var clients: [AgentProvider: ACPClient] = [:]
    private var startTasks: [AgentProvider: Task<ACPClient, Error>] = [:]
    private var catalogTasks: [AgentProvider: Task<Void, Never>] = [:]
    private var initResults: [AgentProvider: JSONValue] = [:]
    private var liveSessions: [AgentProvider: Set<String>] = [:]
    private var sessionCatalogs: [String: AgentCatalog] = [:]
    private var suppressedSessions: Set<String> = []
    private var intentionalStops: Set<AgentProvider> = []

    init(probeDirectory: URL) {
        self.probeDirectory = probeDirectory
        refreshBinaryStatus()
    }

    // MARK: Binary status

    func refreshBinaryStatus() {
        for p in AgentProvider.allCases {
            let path = BinaryResolver.resolve(p, override: binaryOverrides[p])
            resolvedPaths[p] = path
            if clients[p] == nil, startTasks[p] == nil {
                states[p] = path == nil ? .missing : .notStarted
            }
        }
    }

    func state(_ p: AgentProvider) -> AgentConnectionState { states[p] ?? .notStarted }
    func catalog(_ p: AgentProvider) -> AgentCatalog { catalogs[p] ?? AgentCatalog() }
    func sessionCatalog(_ sessionId: String) -> AgentCatalog? { sessionCatalogs[sessionId] }

    func capability(_ p: AgentProvider, _ name: String) -> Bool {
        guard let caps = initResults[p]?["agentCapabilities"] else { return false }
        if name == "loadSession" { return caps["loadSession"]?.bool == true }
        if let sc = caps["sessionCapabilities"]?[name] { return sc != .null }
        return false
    }

    // MARK: Client lifecycle

    func preloadCachedCatalogs(_ cached: [AgentProvider: AgentCatalog]) {
        for (p, cat) in cached where (catalogs[p]?.configOptions.isEmpty ?? true) {
            catalogs[p] = cat
        }
    }

    func touchActivity(_ p: AgentProvider) {
        lastActivityAt[p] = Date()
    }

    /// Puts ACP workers that have been idle longer than `idleSeconds` to sleep, freeing child RAM.
    func sleepIdleAgents(olderThan idleSeconds: TimeInterval, streamingProviders: Set<AgentProvider>) -> [AgentProvider] {
        guard idleSeconds > 0 else { return [] }
        let cutoff = Date().addingTimeInterval(-idleSeconds)
        var slept: [AgentProvider] = []
        for p in AgentProvider.allCases {
            guard clients[p]?.isRunning == true, !streamingProviders.contains(p) else { continue }
            let last = lastActivityAt[p] ?? Date.distantPast
            if last < cutoff {
                terminate(p, wait: false)
                slept.append(p)
            }
        }
        return slept
    }

    func client(for p: AgentProvider) async throws -> ACPClient {
        touchActivity(p)
        if let c = clients[p], c.isRunning { return c }
        if let t = startTasks[p] { return try await t.value }
        let task = Task<ACPClient, Error> { @MainActor in try await self.launch(p) }
        startTasks[p] = task
        defer { startTasks[p] = nil }
        do {
            let c = try await task.value
            return c
        } catch {
            if case ACPError.binaryMissing = error { states[p] = .missing } else if let e = error as? ACPError, e.isAuthError {
                states[p] = .authNeeded(e.errorDescription)
            } else {
                states[p] = .error(Self.short(error))
            }
            throw error
        }
    }

    private func launch(_ p: AgentProvider) async throws -> ACPClient {
        let env = BinaryResolver.agentEnvironment()
        guard let path = BinaryResolver.resolve(p, override: binaryOverrides[p], environment: env) else {
            resolvedPaths[p] = nil
            throw ACPError.binaryMissing(p)
        }
        resolvedPaths[p] = path
        if let problem = BinaryResolver.interpreterProblem(for: path, environment: env) {
            throw ACPError.launchFailed(problem)
        }
        states[p] = .starting
        try? FileManager.default.createDirectory(at: probeDirectory, withIntermediateDirectories: true)
        let transport = ACPTransport(executable: path, arguments: BinaryResolver.launchArguments(for: p),
                                     environment: env, currentDirectory: probeDirectory)
        let client = ACPClient(provider: p, transport: transport, callbackQueue: .main)
        client.onNotification = { [weak self] method, params in
            MainActor.assumeIsolated { self?.handleNotification(p, method, params) }
        }
        client.onIncomingRequest = { [weak self, weak client] id, method, params in
            MainActor.assumeIsolated {
                guard let self, let client else { return }
                self.handleIncomingRequest(p, client, id, method, params)
            }
        }
        client.onExit = { [weak self, weak client] _ in
            MainActor.assumeIsolated {
                guard let self, let client else { return }
                self.handleExit(p, client)
            }
        }
        try client.start()
        intentionalStops.remove(p)

        let initParams: JSONValue = [
            "protocolVersion": 1,
            "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false],
            "clientInfo": ["name": "Auth", "version": "0.1.0"],
        ]
        do {
            let result = try await client.request("initialize", initParams, timeout: 45)
            initResults[p] = result
            if let info = result["agentInfo"] {
                let title = info["title"]?.string ?? info["name"]?.string ?? p.displayName
                if let ver = info["version"]?.string, !ver.isEmpty {
                    serverInfoLabels[p] = "\(title) v\(ver)"
                } else {
                    serverInfoLabels[p] = title
                }
            }
        } catch {
            client.terminate()
            throw error
        }
        clients[p] = client
        liveSessions[p] = []
        if case .authNeeded = state(p) {} else { states[p] = .ready }
        return client
    }

    func terminate(_ p: AgentProvider, wait: Bool = false) {
        intentionalStops.insert(p)
        clients[p]?.terminate(waitUntilExit: wait)
        clients[p] = nil
        liveSessions[p] = []
        states[p] = resolvedPaths[p] == nil ? .missing : .notStarted
    }

    func terminateAll(wait: Bool = true) {
        for p in AgentProvider.allCases where clients[p] != nil { terminate(p, wait: wait) }
    }

    func childPids() -> [Int32] {
        clients.values.map { $0.transport.pid }.filter { $0 > 0 }
    }

    private func handleExit(_ p: AgentProvider, _ client: ACPClient) {
        guard clients[p] === client || clients[p] == nil else { return }
        clients[p] = nil
        for sid in liveSessions[p] ?? [] { sessionCatalogs[sid] = nil }
        liveSessions[p] = []
        if intentionalStops.contains(p) {
            states[p] = .notStarted
        } else {
            let tail = client.transport.stderrTail.last ?? ""
            states[p] = .error(tail.isEmpty ? "Agent exited" : "Exited: \(String(tail.prefix(80)))")
        }
        onAgentExited?(p)
    }

    // MARK: Sessions

    struct SessionInfo {
        var sessionId: String
        var catalog: AgentCatalog
    }

    func newSession(_ p: AgentProvider, cwd: String) async throws -> SessionInfo {
        let c = try await client(for: p)
        let result: JSONValue
        do {
            result = try await c.request("session/new", ["cwd": .string(cwd), "mcpServers": []], timeout: 90)
        } catch let e as ACPError where e.isAuthError {
            states[p] = .authNeeded(e.errorDescription)
            throw e
        }
        guard let sid = result["sessionId"]?.string else { throw ACPError.invalidResponse("session/new without sessionId") }
        let catalog = AgentCatalog(sessionResult: result)
        sessionCatalogs[sid] = catalog
        liveSessions[p, default: []].insert(sid)
        mergeGlobalCatalog(p, catalog)
        if case .authNeeded = state(p) { states[p] = .ready }
        return SessionInfo(sessionId: sid, catalog: catalog)
    }

    /// True if `sessionId` is usable: live in this process, or successfully resumed/loaded.
    func ensureSession(_ p: AgentProvider, sessionId: String, cwd: String) async -> Bool {
        if liveSessions[p]?.contains(sessionId) == true, clients[p]?.isRunning == true { return true }
        guard let c = try? await client(for: p) else { return false }
        let params: JSONValue = ["sessionId": .string(sessionId), "cwd": .string(cwd), "mcpServers": []]
        if capability(p, "resume"), let r = try? await c.request("session/resume", params, timeout: 60) {
            adoptResumed(p, sessionId, r)
            return true
        }
        if capability(p, "loadSession") {
            suppressedSessions.insert(sessionId) // drop the history replay
            defer { suppressedSessions.remove(sessionId) }
            if let r = try? await c.request("session/load", params, timeout: 120) {
                adoptResumed(p, sessionId, r)
                return true
            }
        }
        return false
    }

    private func adoptResumed(_ p: AgentProvider, _ sid: String, _ result: JSONValue) {
        var cat = AgentCatalog(sessionResult: result)
        if cat.configOptions.isEmpty { cat.configOptions = catalog(p).configOptions }
        if cat.modes.isEmpty { cat.modes = catalog(p).modes }
        sessionCatalogs[sid] = cat
        liveSessions[p, default: []].insert(sid)
    }

    /// Applies model, effort, and permission mode when they differ from the session's current values.
    func configure(_ p: AgentProvider, sessionId: String, model: String?, effort: String?, policy: PermissionPolicy) async {
        guard let c = clients[p] else { return }
        var cat = sessionCatalogs[sessionId] ?? catalog(p)

        func setOption(_ option: AgentConfigOption?, _ value: String?) async {
            guard let option, let value, !value.isEmpty else { return }
            // Never forward an unadvertised `"default"` sentinel to `session/set_config_option`.
            guard option.options.contains(where: { $0.value == value }),
                  option.currentValue != value else { return }
            let params: JSONValue = ["sessionId": .string(sessionId), "configId": .string(option.id), "value": .string(value)]
            if let r = try? await c.request("session/set_config_option", params, timeout: 30) {
                if r["configOptions"]?.array != nil { cat.applyConfigOptions(r["configOptions"]) } else {
                    if let i = cat.configOptions.firstIndex(where: { $0.id == option.id }) { cat.configOptions[i].currentValue = value }
                }
            }
        }
        await setOption(cat.modelOption, model)
        await setOption(cat.effortOption, effort)

        if let modeId = cat.modeId(for: policy), cat.currentModeId != modeId {
            let params: JSONValue = ["sessionId": .string(sessionId), "modeId": .string(modeId)]
            if (try? await c.request("session/set_mode", params, timeout: 30)) != nil { cat.currentModeId = modeId }
        }
        sessionCatalogs[sessionId] = cat
    }

    /// Sends a prompt; returns the stop reason when the turn ends.
    func prompt(_ p: AgentProvider, sessionId: String, text: String) async throws -> String {
        touchActivity(p)
        let c = try await client(for: p)
        let params: JSONValue = ["sessionId": .string(sessionId), "prompt": [["type": "text", "text": .string(text)]]]
        do {
            let r = try await c.request("session/prompt", params)
            touchActivity(p)
            if r["usage"] != nil || r["cost"] != nil {
                onPromptUsage?(p, sessionId, r)
            }
            return r["stopReason"]?.string ?? "end_turn"
        } catch let e as ACPError where e.isAuthError {
            states[p] = .authNeeded(e.errorDescription)
            throw e
        }
    }

    func cancel(_ p: AgentProvider, sessionId: String) {
        clients[p]?.notify("session/cancel", ["sessionId": .string(sessionId)])
    }

    func respondPermission(_ req: PendingPermissionRequest, optionId: String?) {
        guard let c = clients[req.provider] else { return }
        let outcome: JSONValue = optionId.map { ["outcome": "selected", "optionId": .string($0)] } ?? ["outcome": "cancelled"]
        c.respond(id: req.rpcId, result: ["outcome": outcome])
    }

    /// Spawns the agent and inspects one throwaway session so pickers can show models/effort.
    func ensureCatalog(_ p: AgentProvider) {
        let needsCatalog = catalogs[p]?.configOptions.isEmpty ?? true
        let s = state(p)
        let needsConnect: Bool = {
            switch s {
            case .notStarted, .error: return true
            default: return false
            }
        }()
        guard (needsCatalog || needsConnect), catalogTasks[p] == nil, s != .missing else { return }
        catalogTasks[p] = Task { @MainActor in
            defer { catalogTasks[p] = nil }
            if let info = try? await newSession(p, cwd: probeDirectory.path), capability(p, "close") {
                _ = try? await clients[p]?.request("session/close", ["sessionId": .string(info.sessionId)], timeout: 10)
                liveSessions[p]?.remove(info.sessionId)
                sessionCatalogs[info.sessionId] = nil
            }
        }
    }

    /// Runs a live initialize + session/new handshake and reports server/account/model status.
    func testConnection(_ p: AgentProvider) async -> Result<String, Error> {
        do {
            let info = try await newSession(p, cwd: probeDirectory.path)
            if capability(p, "close") {
                _ = try? await clients[p]?.request("session/close", ["sessionId": .string(info.sessionId)], timeout: 10)
                liveSessions[p]?.remove(info.sessionId)
                sessionCatalogs[info.sessionId] = nil
            }
            let server = serverInfoLabels[p] ?? p.displayName
            let account = accountLabels[p].map { " (\($0))" } ?? ""
            let modelCount = info.catalog.modelOption?.options.count ?? 0
            return .success("Connected · \(server)\(account) · \(modelCount) models")
        } catch {
            return .failure(error)
        }
    }

    /// ACP `authenticate` (Antigravity OAuth). Throws if unsupported or failed.
    func authenticate(_ p: AgentProvider, methodId: String) async throws {
        let c = try await client(for: p)
        _ = try await c.request("authenticate", ["methodId": .string(methodId)], timeout: 300)
        states[p] = .ready
    }

    func authMethods(_ p: AgentProvider) -> [String] {
        (initResults[p]?["authMethods"]?.array ?? []).compactMap { $0["id"]?.string }
    }

    private func mergeGlobalCatalog(_ p: AgentProvider, _ cat: AgentCatalog) {
        var g = catalogs[p] ?? AgentCatalog()
        if !cat.configOptions.isEmpty { g.configOptions = cat.configOptions }
        if !cat.modes.isEmpty { g.modes = cat.modes; g.currentModeId = cat.currentModeId }
        catalogs[p] = g
        onCatalogUpdated?(catalogs)
    }

    // MARK: Incoming traffic

    private func handleNotification(_ p: AgentProvider, _ method: String, _ params: JSONValue) {
        switch method {
        case "session/update":
            guard let sid = params["sessionId"]?.string, !suppressedSessions.contains(sid) else { return }
            let update = params["update"] ?? .null
            switch update["sessionUpdate"]?.string {
            case "config_option_update":
                var cat = sessionCatalogs[sid] ?? catalog(p)
                cat.applyConfigOptions(update["configOptions"])
                sessionCatalogs[sid] = cat
                mergeGlobalCatalog(p, cat)
            case "current_mode_update":
                if let m = update["currentModeId"]?.string ?? update["modeId"]?.string {
                    sessionCatalogs[sid, default: catalog(p)].currentModeId = m
                }
            case "rate_limit_event":
                onRateLimitEvent?(p, sid, update)
            default: break
            }
            onSessionUpdate?(p, sid, update)
        case "rate_limit_event", "session/rate_limit_event":
            let sid = params["sessionId"]?.string ?? ""
            onRateLimitEvent?(p, sid, params)
        case "auth/status_update":
            switch params["state"]?.string {
            case "unauthenticated": states[p] = .authNeeded(nil)
            case "authenticated": if case .authNeeded = state(p) { states[p] = clients[p] == nil ? .notStarted : .ready }
            default: break
            }
        case "_auth/status_update":
            let status = params["authStatus"] ?? .null
            if status["kind"]?.string == "none" {
                states[p] = .authNeeded(status["label"]?.string)
                accountLabels[p] = nil
            } else if let label = status["label"]?.string {
                accountLabels[p] = label // label only (e.g. "Claude Max"); identity details are never shown
            }
        default:
            break // unknown notifications are ignored without failing the stream
        }
    }

    private func handleIncomingRequest(_ p: AgentProvider, _ client: ACPClient, _ id: JSONValue, _ method: String, _ params: JSONValue) {
        switch method {
        case "session/request_permission":
            let req = PendingPermissionRequest(rpcId: id, provider: p, params: params)
            if let handler = onPermissionRequest { handler(req) } else {
                client.respond(id: id, result: ["outcome": ["outcome": "cancelled"]])
            }
        default:
            // fs/* and terminal/* are not advertised; anything else is unsupported.
            client.respondError(id: id, code: -32601, message: "Method not supported by Auth: \(method)")
        }
    }

    static func short(_ error: Error) -> String {
        let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        let first = text.split(separator: "\n").first.map(String.init) ?? text
        return String(first.prefix(120))
    }
}
