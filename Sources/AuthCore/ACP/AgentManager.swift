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
    let codexHome: URL

    /// Stream events: (provider, sessionId, update).
    var onSessionUpdate: ((AgentProvider, String, JSONValue) -> Void)?
    var onPromptUsage: ((AgentProvider, String, JSONValue) -> Void)?
    var onRateLimitEvent: ((AgentProvider, String, JSONValue) -> Void)?
    var onPermissionRequest: ((PendingPermissionRequest) -> Void)?
    var onAgentExited: ((AgentProvider) -> Void)?
    var onAgentLaunched: (() -> Void)?
    var onCodexTurnStarted: ((String, String) -> Void)?
    var onCodexRequestResolved: ((String, JSONValue) -> Void)?

    private var codexTurns: [String: CodexTurn] = [:]
    private var codexLastTurnIds: [String: String] = [:]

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

    init(probeDirectory: URL, codexHome: URL? = nil) {
        self.probeDirectory = probeDirectory
        self.codexHome = codexHome ?? probeDirectory.appendingPathComponent("Codex", isDirectory: true)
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
        var env = BinaryResolver.agentEnvironment()
        if p == .codex {
            try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            env["CODEX_HOME"] = codexHome.path
            env["CODEX_SQLITE_HOME"] = codexHome.path
        }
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
            let result = try await client.request("initialize", p == .codex ? CodexProtocol.initialize : initParams, timeout: 45)
            if p == .codex {
                client.notify("initialized", .null)
                try await refreshCodexCatalog(client)
                let account = try? await client.request("account/read", ["refreshToken": false], timeout: 10)
                if account?["requiresOpenaiAuth"]?.bool == true, account?["account"] == .null {
                    states[p] = .authNeeded(nil)
                }
            }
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
        onAgentLaunched?()
        return client
    }

    func terminate(_ p: AgentProvider, wait: Bool = false) {
        intentionalStops.insert(p)
        if p == .codex { failCodexTurns(CancellationError()) }
        clients[p]?.terminate(waitUntilExit: wait)
        clients[p] = nil
        for sid in liveSessions[p] ?? [] { sessionCatalogs[sid] = nil }
        liveSessions[p] = []
        states[p] = resolvedPaths[p] == nil ? .missing : .notStarted
    }

    func terminateAll(wait: Bool = true) {
        for p in AgentProvider.allCases where clients[p] != nil { terminate(p, wait: wait) }
    }

    func childPids() -> [Int32] { Array(workerPids().values) }

    func workerPids() -> [AgentProvider: Int32] {
        clients.compactMapValues { $0.isRunning && $0.transport.pid > 0 ? $0.transport.pid : nil }
    }

    func detachCodexThreadForTerminal(_ id: String) async throws {
        guard liveSessions[.codex]?.contains(id) == true, let client = clients[.codex] else { return }
        _ = try await client.request("thread/unsubscribe", ["threadId": .string(id)], timeout: 15)
        liveSessions[.codex]?.remove(id)
        sessionCatalogs[id] = nil
    }

    private func handleExit(_ p: AgentProvider, _ client: ACPClient) {
        guard clients[p] === client || clients[p] == nil else { return }
        if p == .codex { failCodexTurns(ACPError.processExited(status: nil, stderr: client.transport.stderrTail)) }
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
        if p == .codex {
            let result = try await c.request("thread/start", .object(CodexProtocol.threadParameters(cwd: cwd)), timeout: 45)
            return try adoptCodexThread(result, cwd: cwd)
        }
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
    func ensureSession(_ p: AgentProvider, sessionId: String, cwd: String, expectedTurnId: String? = nil) async -> Bool {
        if p != .codex, liveSessions[p]?.contains(sessionId) == true, clients[p]?.isRunning == true { return true }
        guard let c = try? await client(for: p) else { return false }
        if p == .codex {
            var params = CodexProtocol.threadParameters(cwd: cwd)
            params["threadId"] = .string(sessionId)
            params["excludeTurns"] = true
            guard let expectedTurnId else { return false }
            if liveSessions[p]?.contains(sessionId) != true {
                guard let result = try? await c.request("thread/resume", .object(params), timeout: 45),
                      (try? adoptCodexThread(result, cwd: cwd)) != nil else { return false }
            }
            let latest = try? await c.request("thread/turns/list", [
                "threadId": .string(sessionId), "limit": 1, "sortDirection": "desc", "itemsView": "notLoaded"
            ], timeout: 20)
            return latest?["data"]?.array?.first?["id"]?.string == expectedTurnId
        }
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
        guard p != .codex, let c = clients[p] else { return }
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
            let stop = r["stopReason"]?.string ?? "end_turn"
            if stop == "error", let failure = r["error"] {
                throw ACPError.rpc(code: failure["code"]?.int ?? -1,
                                   message: failure["message"]?.string ?? "The provider could not complete this turn.",
                                   data: failure["data"])
            }
            if ["rate_limit", "rate_limited", "quota_exhausted"].contains(stop) {
                let message = r["error"]?["message"]?.string ?? (stop == "quota_exhausted" ? "Provider usage limit reached" : "Rate limit reached")
                throw ACPError.rpc(code: 429, message: message, data: r["error"] ?? r)
            }
            return stop
        } catch let e as ACPError where e.isAuthError && UsageLimit.from(error: e) == nil {
            states[p] = .authNeeded(e.errorDescription)
            throw e
        }
    }

    func cancel(_ p: AgentProvider, sessionId: String) {
        if p == .codex {
            guard let turn = codexTurns[sessionId] else { return }
            turn.interruptRequested = true
            if let id = turn.id { interruptCodex(threadId: sessionId, turnId: id) }
            return
        }
        clients[p]?.notify("session/cancel", ["sessionId": .string(sessionId)])
    }

    func respondPermission(_ req: PendingPermissionRequest, optionId: String?) {
        guard let c = clients[req.provider] else { return }
        if let method = req.codexMethod {
            c.respond(id: req.rpcId, result: CodexProtocol.permissionResponse(method: method, selection: optionId))
            return
        }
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
            if p == .codex {
                _ = try? await client(for: p)
                return
            }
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
            if p == .codex {
                _ = try await client(for: p)
                if case .authNeeded = state(p) {
                    return .failure(ACPError.rpc(code: -32000, message: "Codex started. Sign in to send turns.", data: nil))
                }
                return .success("Connected · Codex · \(catalog(p).modelOption?.options.count ?? 0) models")
            }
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
        if let efforts = cat.effortsByModel { g.effortsByModel = efforts }
        if !cat.modes.isEmpty { g.modes = cat.modes; g.currentModeId = cat.currentModeId }
        catalogs[p] = g
        onCatalogUpdated?(catalogs)
    }

    // MARK: Incoming traffic

    private func handleNotification(_ p: AgentProvider, _ method: String, _ params: JSONValue) {
        if p == .codex {
            handleCodexNotification(method, params)
            return
        }
        switch method {
        case "session/update":
            guard let sid = params["sessionId"]?.string, !suppressedSessions.contains(sid) else { return }
            let update = params["update"] ?? .null
            if p == .claude, let limit = update["_meta"]?["_claude/rateLimit"] {
                onRateLimitEvent?(p, sid, limit)
            }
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
        if p == .codex {
            guard let request = CodexProtocol.permissionRequest(id: id, method: method, params: params) else {
                client.respondError(id: id, code: -32601, message: "Codex request is unsupported in Auth")
                return
            }
            guard let turn = codexTurns[request.sessionId],
                  let requestTurn = params["turnId"]?.string, requestTurn == turn.id,
                  let handler = onPermissionRequest else {
                client.respond(id: id, result: CodexProtocol.permissionResponse(method: method, selection: nil))
                return
            }
            handler(request)
            return
        }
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

extension AgentManager {
    private func refreshCodexCatalog(_ client: ACPClient) async throws {
        var cursor: String?
        var models: [JSONValue] = []
        repeat {
            let result = try await client.request("model/list", ["limit": 50, "cursor": cursor.map(JSONValue.string) ?? .null], timeout: 20)
            guard let page = result["data"]?.array else { throw ACPError.invalidResponse("Codex App Server model/list") }
            models.append(contentsOf: page)
            let next = result["nextCursor"]?.string
            guard next != cursor else { break }
            cursor = next
        } while cursor != nil && models.count < 250
        mergeGlobalCatalog(.codex, CodexProtocol.catalog(models))
    }

    private func adoptCodexThread(_ result: JSONValue, cwd: String) throws -> SessionInfo {
        guard let thread = result["thread"], let id = thread["id"]?.string,
              let effectiveCwd = result["cwd"]?.string ?? thread["cwd"]?.string,
              CodexProtocol.workspace(effectiveCwd) == CodexProtocol.workspace(cwd),
              result["sandbox"]?["type"]?.string == "readOnly",
              result["approvalPolicy"]?.string == "never" else {
            throw ACPError.invalidResponse("Codex did not confirm the requested workspace and read-only sandbox")
        }
        let catalog = catalog(.codex)
        sessionCatalogs[id] = catalog
        liveSessions[.codex, default: []].insert(id)
        return SessionInfo(sessionId: id, catalog: catalog)
    }

    func refreshCodexRateLimits() async {
        guard let c = clients[.codex], c.isRunning,
              let result = try? await c.request("account/rateLimits/read", [:], timeout: 20),
              let limits = result["rateLimits"] else { return }
        recordCodexRateLimits(limits)
    }

    private func recordCodexRateLimits(_ limits: JSONValue) {
        for key in ["primary", "secondary"] {
            guard let window = limits[key], let used = window["usedPercent"]?.doubleValue else { continue }
            let label = window["windowDurationMins"]?.int.map { "\($0) min" } ?? key
            onRateLimitEvent?(.codex, "", ["window": .string(label),
                                         "remainingFraction": .double(max(0, min(1, 1 - used / 100))),
                                         "resetsAt": window["resetsAt"] ?? .null])
        }
    }

    /// A short-lived connection to desktop history. Turn submission only uses
    /// the regular Auth client, which always points at Auth's own store.
    private func connectDesktopCodex() async throws -> ACPClient {
        let env = BinaryResolver.agentEnvironment()
        guard let path = BinaryResolver.resolve(.codex, override: binaryOverrides[.codex], environment: env) else {
            throw ACPError.binaryMissing(.codex)
        }
        try FileManager.default.createDirectory(at: probeDirectory, withIntermediateDirectories: true)
        let transport = ACPTransport(executable: path, arguments: BinaryResolver.launchArguments(for: .codex),
                                     environment: env, currentDirectory: probeDirectory)
        let c = ACPClient(provider: .codex, transport: transport)
        try c.start()
        do {
            _ = try await c.request("initialize", CodexProtocol.initialize, timeout: 30)
            c.notify("initialized", .null)
            return c
        } catch {
            c.terminate()
            throw error
        }
    }

    func codexThreadPage(cursor: String?) async throws -> JSONValue {
        let c = try await connectDesktopCodex()
        defer { c.terminate() }
        return try await c.request("thread/list", [
            "limit": 25, "sortKey": "updated_at", "modelProviders": [],
            "sourceKinds": ["cli", "vscode", "appServer"], "cursor": cursor.map(JSONValue.string) ?? .null
        ], timeout: 30)
    }

    func codexHistory(threadId: String) async throws -> JSONValue {
        let c = try await connectDesktopCodex()
        defer { c.terminate() }
        let metadata = try await c.request("thread/read", ["threadId": .string(threadId), "includeTurns": false], timeout: 30)
        guard metadata["thread"]?["status"]?["type"]?.string != "active" else {
            throw ACPError.invalidResponse("Wait for the Codex thread to finish its current turn")
        }
        let page = try? await c.request("thread/turns/list", [
            "threadId": .string(threadId), "limit": 5, "itemsView": "summary"
        ], timeout: 30)
        if let rows = page?["data"]?.array, !rows.isEmpty {
            return ["thread": metadata["thread"] ?? .null, "turns": .array(rows), "newestFirst": true]
        }
        // Some Codex builds expose older histories only after loading the thread.
        let resumed = try await c.request("thread/resume", [
            "threadId": .string(threadId), "excludeTurns": false, "sandbox": "read-only", "approvalPolicy": "never"
        ], timeout: 45)
        return ["thread": resumed["thread"] ?? .null, "turns": resumed["thread"]?["turns"] ?? []]
    }

    func forkCodexThread(threadId: String, turnId: String, cwd: String) async throws -> SessionInfo {
        let c = try await client(for: .codex)
        var params = CodexProtocol.threadParameters(cwd: cwd)
        params["threadId"] = .string(threadId)
        params["lastTurnId"] = .string(turnId)
        params["ephemeral"] = false
        params["excludeTurns"] = true
        let result = try await c.request("thread/fork", .object(params), timeout: 60)
        return try adoptCodexThread(result, cwd: cwd)
    }

    func readDesktopCodexHistory(threadId: String, through turnId: String) async throws -> [JSONValue] {
        let client = try await connectDesktopCodex()
        defer { client.terminate() }
        var turns: [JSONValue] = []
        var cursor: String?
        var seenCursors: Set<String> = []
        repeat {
            let page = try? await client.request("thread/turns/list", [
                "threadId": .string(threadId), "limit": 4, "itemsView": "full", "sortDirection": "asc",
                "cursor": cursor.map(JSONValue.string) ?? .null
            ], timeout: 30)
            guard let page, let rows = page["data"]?.array else {
                if !turns.isEmpty { throw ACPError.invalidResponse("Could not load all turns from the Codex fork.") }
                break
            }
            if let anchor = rows.firstIndex(where: { $0["id"]?.string == turnId && $0["status"]?.string == "completed" }) {
                turns.append(contentsOf: rows[...anchor])
                return turns
            }
            turns.append(contentsOf: rows)
            cursor = page["nextCursor"]?.string
            if let cursor, !seenCursors.insert(cursor).inserted {
                throw ACPError.invalidResponse("Codex returned a repeated history page.")
            }
        } while cursor != nil
        if turns.isEmpty {
            let resumed = try await client.request("thread/resume", [
                "threadId": .string(threadId), "excludeTurns": false,
                "sandbox": "read-only", "approvalPolicy": "never"
            ], timeout: 45)
            if let rows = resumed["thread"]?["turns"]?.array,
               let anchor = rows.firstIndex(where: { $0["id"]?.string == turnId && $0["status"]?.string == "completed" }) {
                return Array(rows[...anchor])
            }
        }
        throw ACPError.invalidResponse("The selected completed Codex turn could not be read.")
    }

    func promptCodex(threadId: String, cwd: String, text: String, model: String?, effort: String?,
                     allowWrites: Bool) async throws -> String {
        let c = try await client(for: .codex)
        guard codexTurns[threadId] == nil else { throw ACPError.invalidResponse("Codex thread already has an active turn") }
        if case .authNeeded = state(.codex) {
            throw ACPError.rpc(code: -32000, message: "Sign in to Codex to continue.", data: nil)
        }
        let turn = CodexTurn()
        return try await withCheckedThrowingContinuation { continuation in
            turn.continuation = continuation
            codexTurns[threadId] = turn
            Task { @MainActor in
                do {
                    let result = try await c.request("turn/start", CodexProtocol.turnParameters(
                        threadId: threadId, cwd: cwd, text: text, model: model, effort: effort, allowWrites: allowWrites
                    ), timeout: 45)
                    guard codexTurns[threadId] === turn else { return }
                    guard let id = result["turn"]?["id"]?.string else {
                        throw ACPError.invalidResponse("Codex did not acknowledge the turn")
                    }
                    acceptCodexTurn(turn, threadId: threadId, id: id)
                } catch {
                    guard codexTurns[threadId] === turn else { return }
                    if let e = error as? ACPError, case .timeout = e, turn.id != nil { return }
                    finishCodexTurn(threadId, result: .failure(error))
                }
            }
        }
    }

    func steerCodex(threadId: String, text: String) async throws {
        guard let c = clients[.codex], let turnId = codexTurns[threadId]?.id else {
            throw ACPError.invalidResponse("Codex has no active turn to steer")
        }
        _ = try await c.request("turn/steer", [
            "threadId": .string(threadId), "expectedTurnId": .string(turnId), "input": CodexProtocol.textInput(text)
        ], timeout: 30)
    }

    private func acceptCodexTurn(_ turn: CodexTurn, threadId: String, id: String) {
        guard turn.id == nil, codexLastTurnIds[threadId] != id else { return }
        turn.id = id
        onCodexTurnStarted?(threadId, id)
        if turn.interruptRequested { interruptCodex(threadId: threadId, turnId: id) }
    }

    private func interruptCodex(threadId: String, turnId: String) {
        guard let c = clients[.codex] else { return }
        Task { _ = try? await c.request("turn/interrupt", ["threadId": .string(threadId), "turnId": .string(turnId)], timeout: 15) }
    }

    private func failCodexTurns(_ error: Error) {
        for id in Array(codexTurns.keys) { finishCodexTurn(id, result: .failure(error)) }
        codexLastTurnIds.removeAll()
    }

    private func finishCodexTurn(_ id: String, result: Result<String, Error>) {
        guard let turn = codexTurns.removeValue(forKey: id) else { return }
        codexLastTurnIds[id] = turn.id
        turn.continuation?.resume(with: result)
        turn.continuation = nil
    }

    private func handleCodexNotification(_ method: String, _ params: JSONValue) {
        if method == "account/rateLimits/updated" {
            if let limits = params["rateLimits"] { recordCodexRateLimits(limits) }
            return
        }
        if method == "account/updated" {
            states[.codex] = params["authMode"]?.string == nil ? .authNeeded(nil) : .ready
            return
        }
        guard let thread = params["threadId"]?.string else { return }
        if method == "serverRequest/resolved", let id = params["requestId"] {
            onCodexRequestResolved?(thread, id)
            return
        }
        guard let turn = codexTurns[thread] else { return }
        let id = params["turnId"]?.string ?? params["turn"]?["id"]?.string
        if method == "turn/started", let id {
            acceptCodexTurn(turn, threadId: thread, id: id)
            return
        }
        guard let id, id == turn.id else { return }
        func delta(_ text: String?, thought: Bool = false) {
            guard let text, !text.isEmpty else { return }
            onSessionUpdate?(.codex, thread, [
                "sessionUpdate": thought ? "agent_thought_chunk" : "agent_message_chunk",
                "content": ["type": "text", "text": .string(text)]
            ])
        }
        switch method {
        case "item/agentMessage/delta":
            if let item = params["itemId"]?.string { turn.messageItems.insert(item) }
            delta(params["delta"]?.string)
        case "item/reasoning/summaryTextDelta":
            delta(params["delta"]?.string, thought: true)
        case "item/started", "item/completed":
            guard let item = params["item"] else { return }
            let completed = method == "item/completed"
            if completed, item["type"]?.string == "agentMessage", let itemId = item["id"]?.string,
               turn.messageItems.insert(itemId).inserted { delta(item["text"]?.string) }
            if let update = CodexProtocol.toolUpdate(item, completed: completed) { onSessionUpdate?(.codex, thread, update) }
        case "thread/tokenUsage/updated":
            guard let last = params["tokenUsage"]?["last"] else { return }
            onPromptUsage?(.codex, thread, ["usage": last])
        case "turn/completed":
            let outcome = params["turn"]?["status"]?.string
            if outcome == "completed" || outcome == "interrupted" {
                finishCodexTurn(thread, result: .success(outcome == "completed" ? "end_turn" : "cancelled"))
            } else {
                let error = params["turn"]?["error"]
                let message = error?["message"]?.string ?? "Codex turn failed"
                finishCodexTurn(thread, result: .failure(ACPError.rpc(code: -1, message: message, data: error)))
            }
        default: break
        }
    }
}
