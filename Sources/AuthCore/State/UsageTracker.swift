import Foundation

/// Single tracked AI turn across Antigravity or Claude.
struct UsageEvent: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var timestamp: Date = Date()
    var provider: AgentProvider
    var modelId: String?
    var modelName: String?
    var canvasId: UUID
    var blockId: UUID
    var inputTokens: Int?
    var outputTokens: Int?
    var totalTokens: Int
    var isEstimated: Bool
    var tokenLimit: Int?
    var toolCallCount: Int = 0
    var costUSD: Double?

    var displayModel: String {
        if let n = modelName, !n.isEmpty { return n }
        if let m = modelId, !m.isEmpty { return m }
        return provider.displayName
    }
}

enum UsageTimeframe: String, CaseIterable, Identifiable, Sendable {
    case today = "Today"
    case week = "7D"
    case month = "30D"
    case all = "All"

    var id: String { rawValue }

    func cutoffDate(now: Date = Date()) -> Date? {
        let cal = Calendar.current
        switch self {
        case .today: return cal.startOfDay(for: now)
        case .week: return cal.date(byAdding: .day, value: -7, to: now)
        case .month: return cal.date(byAdding: .day, value: -30, to: now)
        case .all: return nil
        }
    }
}

struct ModelUsageRow: Identifiable, Equatable, Sendable {
    var id: String
    var modelLabel: String
    var requests: Int
    var tokens: Int
}

struct ProviderUsageSummary: Equatable, Sendable {
    var provider: AgentProvider
    var requestCount: Int
    var totalTokens: Int
    var estimatedTokens: Int
    var reportedTokens: Int
    var toolCallCount: Int
    var latestContextUsed: Int?
    var latestContextLimit: Int?
    var modelBreakdown: [ModelUsageRow]
}

struct UsageComparison: Equatable, Sendable {
    var antigravity: ProviderUsageSummary
    var claude: ProviderUsageSummary
    var totalRequests: Int
    var totalTokens: Int
    var antigravityTokenShare: Double
    var claudeTokenShare: Double
    var antigravityRequestShare: Double
    var claudeRequestShare: Double
}

struct LocalClaudeCLIStats: Equatable, Sendable {
    var messageCount: Int
    var sessionCount: Int
    var toolCallCount: Int
    var lastComputedDate: String?
}

/// Tracks per-turn token, request, and tool usage for Antigravity and Claude locally.
@MainActor
final class UsageTracker: ObservableObject {
    nonisolated static let maxStoredEvents = 10_000

    @Published private(set) var events: [UsageEvent] = []
    @Published private(set) var claudeCLIStats: LocalClaudeCLIStats?

    private let store: CanvasStore
    private let ioQueue = DispatchQueue(label: "auth.usage.persistence", qos: .utility)
    private var saveWork: DispatchWorkItem?
    private var indexByBlockId: [UUID: Int] = [:]

    var usageURL: URL { store.root.appendingPathComponent("usage.json") }

    init(store: CanvasStore, loadImmediately: Bool = true) {
        self.store = store
        if loadImmediately {
            loadFromDiskOrBackfillAsync()
            loadLocalClaudeCLIStats()
        }
    }

    func loadFromDiskOrBackfillAsync() {
        let url = usageURL
        ioQueue.async { [weak self] in
            if FileManager.default.fileExists(atPath: url.path),
               let data = try? Data(contentsOf: url),
               let decoded = try? CanvasStore.makeDecoder().decode([UsageEvent].self, from: data) {
                let trimmed = Array(decoded.suffix(Self.maxStoredEvents))
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if self.events.isEmpty {
                            self.events = trimmed
                            self.rebuildIndex()
                        }
                    }
                }
            } else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.backfillFromStoreAsync() }
                }
            }
        }
    }

    func loadFromDiskOrBackfill() {
        let url = usageURL
        if FileManager.default.fileExists(atPath: url.path),
           let data = try? Data(contentsOf: url),
           let decoded = try? CanvasStore.makeDecoder().decode([UsageEvent].self, from: data) {
            events = Array(decoded.suffix(Self.maxStoredEvents))
            rebuildIndex()
        } else {
            backfillFromStoreAsync()
        }
    }

    func loadLocalClaudeCLIStats() {
        let statsURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/stats-cache.json")
        ioQueue.async { [weak self] in
            guard let data = try? Data(contentsOf: statsURL),
                  let json = JSONValue.parse(data),
                  let daily = json["dailyActivity"]?.array else { return }
            var msgs = 0
            var sess = 0
            var tools = 0
            for entry in daily {
                msgs += entry["messageCount"]?.int ?? 0
                sess += entry["sessionCount"]?.int ?? 0
                tools += entry["toolCallCount"]?.int ?? 0
            }
            let lastDate = json["lastComputedDate"]?.string
            let parsed = LocalClaudeCLIStats(messageCount: msgs, sessionCount: sess, toolCallCount: tools, lastComputedDate: lastDate)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.claudeCLIStats = parsed }
            }
        }
    }

    /// Upserts usage for a single block turn (`blockId` is unique per prompt turn unless retried, which updates cleanly).
    func recordOrUpdateTurn(
        provider: AgentProvider,
        modelId: String?,
        modelName: String?,
        canvasId: UUID,
        blockId: UUID,
        reportedTokens: Int?,
        tokenLimit: Int?,
        inputTokens: Int? = nil,
        outputTokens: Int? = nil,
        promptChars: Int = 0,
        responseChars: Int = 0,
        thinkingChars: Int = 0,
        toolCallCount: Int = 0,
        costUSD: Double? = nil,
        timestamp: Date = Date()
    ) {
        let totalReported: Int? = {
            if let reportedTokens, reportedTokens > 0 { return reportedTokens }
            if let inp = inputTokens, let out = outputTokens, inp + out > 0 { return inp + out }
            return nil
        }()
        let estimatedFallback = max(1, (promptChars + responseChars + thinkingChars) / 4)
        let effectiveTotal = totalReported ?? estimatedFallback
        let isEstimated = totalReported == nil

        if let idx = indexByBlockId[blockId], events.indices.contains(idx) {
            var e = events[idx]
            e.timestamp = timestamp
            e.provider = provider
            if let modelId { e.modelId = modelId }
            if let modelName { e.modelName = modelName }
            if let inputTokens { e.inputTokens = inputTokens }
            if let outputTokens { e.outputTokens = outputTokens }
            if totalReported != nil || e.isEstimated {
                e.totalTokens = effectiveTotal
                e.isEstimated = isEstimated
            }
            if let tokenLimit { e.tokenLimit = tokenLimit }
            e.toolCallCount = max(e.toolCallCount, toolCallCount)
            if let costUSD { e.costUSD = costUSD }
            events[idx] = e
        } else {
            let event = UsageEvent(
                timestamp: timestamp,
                provider: provider,
                modelId: modelId,
                modelName: modelName,
                canvasId: canvasId,
                blockId: blockId,
                inputTokens: inputTokens,
                outputTokens: outputTokens,
                totalTokens: effectiveTotal,
                isEstimated: isEstimated,
                tokenLimit: tokenLimit,
                toolCallCount: toolCallCount,
                costUSD: costUSD
            )
            events.append(event)
            if events.count > Self.maxStoredEvents {
                events.removeFirst(events.count - Self.maxStoredEvents)
                rebuildIndex()
            } else {
                indexByBlockId[blockId] = events.count - 1
            }
        }
        scheduleSave()
    }

    func resetAllStats() {
        events.removeAll()
        indexByBlockId.removeAll()
        saveNow()
    }

    func filteredEvents(timeframe: UsageTimeframe, now: Date = Date()) -> [UsageEvent] {
        guard let cutoff = timeframe.cutoffDate(now: now) else { return events }
        return events.filter { $0.timestamp >= cutoff }
    }

    func summary(for provider: AgentProvider, timeframe: UsageTimeframe, now: Date = Date()) -> ProviderUsageSummary {
        let matched = filteredEvents(timeframe: timeframe, now: now).filter { $0.provider == provider }
        var total = 0
        var estimated = 0
        var reported = 0
        var tools = 0
        var latestUsed: Int?
        var latestLimit: Int?
        var latestDate = Date.distantPast
        var byModel: [String: (requests: Int, tokens: Int)] = [:]

        for ev in matched {
            total += ev.totalTokens
            if ev.isEstimated { estimated += ev.totalTokens } else { reported += ev.totalTokens }
            tools += ev.toolCallCount
            if ev.timestamp >= latestDate, ev.tokenLimit != nil || !ev.isEstimated {
                latestDate = ev.timestamp
                latestUsed = ev.totalTokens
                latestLimit = ev.tokenLimit
            }
            let key = ev.displayModel
            var cur = byModel[key] ?? (0, 0)
            cur.requests += 1
            cur.tokens += ev.totalTokens
            byModel[key] = cur
        }

        let breakdown = byModel.map {
            ModelUsageRow(id: $0.key, modelLabel: $0.key, requests: $0.value.requests, tokens: $0.value.tokens)
        }.sorted {
            if $0.tokens != $1.tokens { return $0.tokens > $1.tokens }
            return $0.requests > $1.requests
        }

        return ProviderUsageSummary(
            provider: provider,
            requestCount: matched.count,
            totalTokens: total,
            estimatedTokens: estimated,
            reportedTokens: reported,
            toolCallCount: tools,
            latestContextUsed: latestUsed,
            latestContextLimit: latestLimit,
            modelBreakdown: breakdown
        )
    }

    func comparison(timeframe: UsageTimeframe, now: Date = Date()) -> UsageComparison {
        let agy = summary(for: .antigravity, timeframe: timeframe, now: now)
        let claude = summary(for: .claude, timeframe: timeframe, now: now)
        let totalReq = agy.requestCount + claude.requestCount
        let totalTok = agy.totalTokens + claude.totalTokens
        let agyTokShare = totalTok > 0 ? Double(agy.totalTokens) / Double(totalTok) : 0.5
        let claudeTokShare = totalTok > 0 ? Double(claude.totalTokens) / Double(totalTok) : 0.5
        let agyReqShare = totalReq > 0 ? Double(agy.requestCount) / Double(totalReq) : 0.5
        let claudeReqShare = totalReq > 0 ? Double(claude.requestCount) / Double(totalReq) : 0.5

        return UsageComparison(
            antigravity: agy,
            claude: claude,
            totalRequests: totalReq,
            totalTokens: totalTok,
            antigravityTokenShare: agyTokShare,
            claudeTokenShare: claudeTokShare,
            antigravityRequestShare: agyReqShare,
            claudeRequestShare: claudeReqShare
        )
    }

    static func formatTokens(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000.0)
        }
        return "\(count)"
    }

    // MARK: Persistence & Backfill

    private func rebuildIndex() {
        indexByBlockId.removeAll(keepingCapacity: true)
        for (i, ev) in events.enumerated() {
            indexByBlockId[ev.blockId] = i
        }
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveNow() }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: work)
    }

    func saveNow(wait: Bool = false) {
        saveWork?.cancel()
        saveWork = nil
        let snapshot = events
        let url = usageURL
        let store = self.store
        let writeBlock: @Sendable () -> Void = {
            if let data = try? CanvasStore.makeEncoder().encode(snapshot) {
                try? store.atomicWrite(data, to: url)
            }
        }
        if wait {
            ioQueue.sync(execute: writeBlock)
        } else {
            ioQueue.async(execute: writeBlock)
        }
    }

    private func backfillFromStoreAsync() {
        let canvasesDir = store.canvasesDir
        ioQueue.async { [weak self] in
            let files = (try? FileManager.default.contentsOfDirectory(at: canvasesDir, includingPropertiesForKeys: nil)) ?? []
            let decoder = CanvasStore.makeDecoder()
            var discovered: [UsageEvent] = []
            for url in files where url.pathExtension == "json" {
                guard let data = try? Data(contentsOf: url),
                      let doc = try? decoder.decode(CanvasDocument.self, from: data) else { continue }
                for b in doc.blocks where b.isImportedCodexHistory != true && !b.status.isActive && (!b.responseMarkdown.isEmpty || !b.thinkingText.isEmpty || b.tokenUsed != nil) {
                    let est = max(1, (b.promptText.count + b.responseMarkdown.count + b.thinkingText.count) / 4)
                    let reported = b.tokenUsed
                    discovered.append(UsageEvent(
                        timestamp: b.updatedAt,
                        provider: b.agent,
                        modelId: b.modelId,
                        modelName: b.modelName,
                        canvasId: doc.id,
                        blockId: b.id,
                        totalTokens: reported ?? est,
                        isEstimated: reported == nil,
                        tokenLimit: b.tokenLimit,
                        toolCallCount: b.toolCalls.count
                    ))
                }
            }
            discovered.sort { $0.timestamp < $1.timestamp }
            let trimmed = Array(discovered.suffix(Self.maxStoredEvents))
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.events.isEmpty else { return }
                    self.events = trimmed
                    self.rebuildIndex()
                    self.saveNow()
                }
            }
        }
    }
}
