import Foundation
import SwiftUI

struct QuotaBucketSnapshot: Equatable, Sendable {
    var name: String
    var window: String          // e.g. "5h" | "weekly" | "unknown"
    var remainingFraction: Double?
    var resetTime: Date?
    var group: String? = nil
    var isExhausted: Bool { (remainingFraction ?? 1) <= 0.0001 }
}

struct AntigravityQuotaSnapshot: Equatable, Sendable {
    var fetchedAt: Date
    var buckets: [QuotaBucketSnapshot]
    var lowestRemainingFraction: Double? {
        buckets.compactMap(\.remainingFraction).min()
    }
    var primaryResetAt: Date? {
        buckets.filter { $0.remainingFraction != nil }
            .sorted { ($0.remainingFraction ?? 1) < ($1.remainingFraction ?? 1) }
            .first?.resetTime
    }
    var errorMessage: String?
}

struct ClaudeAnalyticsSnapshot: Equatable, Sendable {
    var scannedAt: Date
    var fileCount: Int = 0
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var cacheCreationTokens: Int = 0
    var cacheReadTokens: Int = 0
    var estimatedCostUSD: Double = 0
    var byModel: [String: Int] = [:]

    var totalTokens: Int { inputTokens + outputTokens + cacheCreationTokens + cacheReadTokens }
}

struct ObservedRateLimitWindow: Equatable, Sendable {
    var provider: AgentProvider
    var windowLabel: String?
    var remainingFraction: Double?
    var resetAt: Date?
    var observedAt: Date
}

enum RoutingQuota: Int {
    case available, low, exhausted

    init(remaining: Double) {
        if remaining <= 0.0001 { self = .exhausted }
        else if remaining <= 0.20 { self = .low }
        else { self = .available }
    }
}

@MainActor
final class QuotaService: ObservableObject {
    @Published private(set) var antigravityQuota: AntigravityQuotaSnapshot?
    @Published private(set) var claudeAnalytics: ClaudeAnalyticsSnapshot?
    @Published private(set) var observedWindows: [AgentProvider: ObservedRateLimitWindow] = [:]
    @Published private(set) var isRefreshing = false

    private var latestWindows: [AgentProvider: [String: ObservedRateLimitWindow]] = [:]
    private var lastAntigravityProbeAt: Date?
    private var lastClaudeScanAt: Date?
    private let ioQueue = DispatchQueue(label: "auth.quota.io", qos: .utility)

    nonisolated static let antigravityMinRefreshInterval: TimeInterval = 300
    nonisolated static let claudeMinScanInterval: TimeInterval = 45

    private var fileOffsets: [String: UInt64] = [:]
    private var seenClaudeMessageHashes: Set<UInt64> = []
    private var accumulatedClaude = ClaudeAnalyticsSnapshot(scannedAt: Date())

    /// On-demand refresh: throttled to 5 minutes for `agy usage --json` so opening the modal is snappy
    /// and cold app launch stays at zero subprocess overhead.
    func refreshIfNeeded(agyBinaryPath: String?, force: Bool = false) {
        refreshClaudeAnalytics(force: force)
        refreshAntigravityIfNeeded(agyBinaryPath: agyBinaryPath, force: force)
    }

    func refreshAntigravityIfNeeded(agyBinaryPath: String?, force: Bool = false) {
        let now = Date()
        if !force, let last = lastAntigravityProbeAt,
           now.timeIntervalSince(last) < Self.antigravityMinRefreshInterval {
            return
        }
        guard !isRefreshing else { return }
        probeAntigravityQuota(binaryPath: agyBinaryPath)
    }

    func recordObservedWindow(provider: AgentProvider, windowLabel: String?, remainingFraction: Double?, resetAt: Date?) {
        guard let fraction = remainingFraction, fraction.isFinite else { return }
        let window = ObservedRateLimitWindow(provider: provider, windowLabel: windowLabel,
            remainingFraction: min(1, max(0, fraction)), resetAt: resetAt, observedAt: Date())
        var windows = latestWindows[provider, default: [:]].filter { isCurrent($0.value, at: window.observedAt) }
        windows[windowLabel ?? "account"] = window
        latestWindows[provider] = windows
        observedWindows[provider] = windows.values.filter { isCurrent($0, at: window.observedAt) }
            .min { ($0.remainingFraction ?? 1) < ($1.remainingFraction ?? 1) }
    }

    private func isCurrent(_ window: ObservedRateLimitWindow, at now: Date) -> Bool {
        (window.resetAt ?? window.observedAt.addingTimeInterval(900)) > now
    }

    func routingQuota(for provider: AgentProvider, model: AgentConfigChoice? = nil, now: Date = Date()) -> RoutingQuota {
        if let model, provider == .antigravity, let snap = antigravityQuota {
            return Self.modelQuota(model, in: snap, now: now)
        }
        let identity = model.map { "\($0.name) \($0.value)".lowercased() }
        let fractions = latestWindows[provider, default: [:]].values.filter { window in
            guard isCurrent(window, at: now) else { return false }
            let family = provider == .claude ? UsageLimit.claudeFamily(for: window.windowLabel) : nil
            if let family { return identity?.contains(family) == true }
            return model == nil
        }.compactMap(\.remainingFraction)
        return RoutingQuota(remaining: fractions.min() ?? 1)
    }

    nonisolated static func modelQuota(_ model: AgentConfigChoice, in snapshot: AntigravityQuotaSnapshot, now: Date) -> RoutingQuota {
        guard snapshot.errorMessage == nil else { return .available }
        func normalized(_ value: String) -> String { String(value.lowercased().filter { $0.isLetter || $0.isNumber }) }
        let identities = [normalized(model.name), normalized(model.value)]
        let family: String?
        if identities.contains(where: { $0.contains("gemini") }) {
            family = "geminimodels"
        } else if identities.contains(where: { id in ["claude", "gpt", "sonnet", "opus", "haiku"].contains(where: id.contains) }) {
            family = "claudeandgptmodels"
        } else {
            family = nil
        }
        let matching = snapshot.buckets.filter { bucket in
            let isNamed = identities.contains(normalized(bucket.name))
            let isFamily = family != nil && bucket.group.map(normalized) == family
            return (isNamed || isFamily) && (bucket.resetTime ?? snapshot.fetchedAt.addingTimeInterval(300)) > now
        }
        return RoutingQuota(remaining: matching.compactMap(\.remainingFraction).min() ?? 1)
    }

    private func probeAntigravityQuota(binaryPath: String?) {
        isRefreshing = true
        lastAntigravityProbeAt = Date()
        ioQueue.async { [weak self] in
            guard let path = BinaryResolver.resolve(.antigravity, override: binaryPath) else {
                Task { @MainActor [weak self] in
                    self?.isRefreshing = false
                    self?.antigravityQuota = AntigravityQuotaSnapshot(
                        fetchedAt: Date(),
                        buckets: [],
                        errorMessage: "Antigravity CLI binary not found."
                    )
                }
                return
            }

            let proc = Process()
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.executableURL = URL(fileURLWithPath: path)
            proc.arguments = ["usage", "--json"]
            var env = ProcessInfo.processInfo.environment
            let existingPath = env["PATH"] ?? "/usr/bin:/bin"
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(NSHomeDirectory())/.local/bin:\(existingPath)"
            proc.environment = env
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = outPipe
            proc.standardError = errPipe

            let sem = DispatchSemaphore(value: 0)
            proc.terminationHandler = { _ in sem.signal() }

            do {
                try proc.run()
            } catch {
                Task { @MainActor [weak self] in
                    self?.isRefreshing = false
                    self?.antigravityQuota = AntigravityQuotaSnapshot(
                        fetchedAt: Date(),
                        buckets: [],
                        errorMessage: error.localizedDescription
                    )
                }
                return
            }

            // Drain pipes concurrently with wait so >64KB output cannot deadlock.
            var outData = Data()
            var errData = Data()
            let readGroup = DispatchGroup()
            readGroup.enter()
            DispatchQueue.global(qos: .utility).async {
                outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                readGroup.leave()
            }
            readGroup.enter()
            DispatchQueue.global(qos: .utility).async {
                errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                readGroup.leave()
            }

            let finished = sem.wait(timeout: .now() + 20)
            if finished == .timedOut {
                proc.terminate()
                _ = sem.wait(timeout: .now() + 1)
                _ = readGroup.wait(timeout: .now() + 2)
                Task { @MainActor [weak self] in
                    self?.isRefreshing = false
                    self?.antigravityQuota = AntigravityQuotaSnapshot(
                        fetchedAt: Date(),
                        buckets: [],
                        errorMessage: "Timed out probing agy usage."
                    )
                }
                return
            }

            _ = readGroup.wait(timeout: .now() + 2)
            _ = errData
            let parsed = Self.parseAntigravityUsageJSON(outData)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isRefreshing = false
                if let parsed {
                    self.antigravityQuota = parsed
                    if let first = parsed.buckets.first {
                        self.recordObservedWindow(
                            provider: .antigravity,
                            windowLabel: first.window,
                            remainingFraction: first.remainingFraction,
                            resetAt: first.resetTime
                        )
                    }
                } else {
                    self.antigravityQuota = AntigravityQuotaSnapshot(
                        fetchedAt: Date(),
                        buckets: [],
                        errorMessage: "Unable to parse agy usage JSON."
                    )
                }
            }
        }
    }

    func refreshClaudeAnalytics(force: Bool = false) {
        let now = Date()
        if !force, let last = lastClaudeScanAt, now.timeIntervalSince(last) < Self.claudeMinScanInterval {
            return
        }
        lastClaudeScanAt = now
        let projectsRoot = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects", isDirectory: true)
        let currentOffsets = fileOffsets
        let currentSeen = seenClaudeMessageHashes
        let currentSummary = accumulatedClaude

        ioQueue.async { [weak self] in
            var offsets = currentOffsets
            var seen = currentSeen
            var summary = currentSummary
            summary.scannedAt = Date()

            let fm = FileManager.default
            guard fm.fileExists(atPath: projectsRoot.path),
                  let enumerator = fm.enumerator(
                    at: projectsRoot,
                    includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                    options: [.skipsHiddenFiles]
                  ) else {
                Task { @MainActor [weak self] in
                    self?.claudeAnalytics = summary
                }
                return
            }

            var filesCount = 0
            let chunkBytes = 128 * 1024
            for case let url as URL in enumerator {
                guard url.pathExtension.lowercased() == "jsonl" else { continue }
                filesCount += 1
                let path = url.path
                let attrs = try? url.resourceValues(forKeys: [.fileSizeKey])
                let fileSize = UInt64(max(0, attrs?.fileSize ?? 0))
                var startOffset = offsets[path] ?? 0
                if fileSize < startOffset {
                    startOffset = 0
                }
                guard fileSize > startOffset,
                      let fh = try? FileHandle(forReadingFrom: url) else { continue }
                defer { try? fh.close() }
                try? fh.seek(toOffset: startOffset)

                var pending = Data()
                var bytesConsumed: UInt64 = 0
                while true {
                    let chunk: Data = autoreleasepool {
                        (try? fh.read(upToCount: chunkBytes)) ?? Data()
                    }
                    if chunk.isEmpty { break }
                    bytesConsumed += UInt64(chunk.count)
                    pending.append(chunk)
                    if let lastNL = pending.lastIndex(of: 0x0A) {
                        let completeEnd = pending.index(after: lastNL)
                        let lineBlock = Data(pending[pending.startIndex..<completeEnd])
                        pending.removeSubrange(pending.startIndex..<completeEnd)
                        autoreleasepool {
                            let delta = Self.parseClaudeJSONLChunk(lineBlock, seenMessageHashes: &seen)
                            summary.inputTokens += delta.inputTokens
                            summary.outputTokens += delta.outputTokens
                            summary.cacheCreationTokens += delta.cacheCreationTokens
                            summary.cacheReadTokens += delta.cacheReadTokens
                            summary.estimatedCostUSD += delta.estimatedCostUSD
                            for (model, toks) in delta.byModel {
                                summary.byModel[model, default: 0] += toks
                            }
                        }
                    }
                }
                if !pending.isEmpty {
                    autoreleasepool {
                        let delta = Self.parseClaudeJSONLChunk(pending, seenMessageHashes: &seen)
                        summary.inputTokens += delta.inputTokens
                        summary.outputTokens += delta.outputTokens
                        summary.cacheCreationTokens += delta.cacheCreationTokens
                        summary.cacheReadTokens += delta.cacheReadTokens
                        summary.estimatedCostUSD += delta.estimatedCostUSD
                        for (model, toks) in delta.byModel {
                            summary.byModel[model, default: 0] += toks
                        }
                    }
                }
                offsets[path] = startOffset + bytesConsumed
            }
            summary.fileCount = filesCount

            let finalOffsets = offsets
            let finalSeen = seen
            let finalSummary = summary
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.fileOffsets = finalOffsets
                self.seenClaudeMessageHashes = finalSeen
                self.accumulatedClaude = finalSummary
                self.claudeAnalytics = finalSummary
            }
        }
    }

    // MARK: - Pure parsers (exposed for self-tests)

    nonisolated static func parseAntigravityUsageJSON(_ data: Data) -> AntigravityQuotaSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let status = (root["status"] as? String)?.uppercased()
        if let status, status != "SUCCESS" {
            let msg = (root["error"] as? String) ?? "agy usage returned status \(status)"
            return AntigravityQuotaSnapshot(fetchedAt: Date(), buckets: [], errorMessage: msg)
        }
        let commandObj = root["command"] as? [String: Any]
        let dataObj = (commandObj?["data"] as? [String: Any]) ?? (root["data"] as? [String: Any]) ?? root
        let groups = (dataObj["groups"] as? [[String: Any]]) ?? []

        var buckets: [QuotaBucketSnapshot] = []
        for group in groups {
            let groupName = (group["name"] as? String) ?? "Models"
            for b in (group["buckets"] as? [[String: Any]]) ?? [] {
                let name = (b["name"] as? String) ?? groupName
                let window = (b["window"] as? String) ?? "unknown"
                let rem: Double? = {
                    if let d = b["remaining_fraction"] as? Double { return d }
                    if let i = b["remaining_fraction"] as? Int { return Double(i) }
                    if let d = b["remainingFraction"] as? Double { return d }
                    return nil
                }()
                let resetStr = (b["reset_time"] as? String) ?? (b["resetTime"] as? String)
                let resetDate = resetStr.flatMap { parseISO8601($0) }
                buckets.append(QuotaBucketSnapshot(
                    name: name,
                    window: window,
                    remainingFraction: rem,
                    resetTime: resetDate,
                    group: groupName
                ))
            }
        }
        return AntigravityQuotaSnapshot(fetchedAt: Date(), buckets: buckets, errorMessage: nil)
    }

    nonisolated private static func fnv1a64(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h ^= UInt64(b); h &*= 0x100000001b3 }
        return h
    }

    nonisolated static func parseClaudeJSONLChunk(_ data: Data, seenMessageHashes: inout Set<UInt64>) -> ClaudeAnalyticsSnapshot {
        var snapshot = ClaudeAnalyticsSnapshot(scannedAt: Date())
        var cursor = data.startIndex
        while cursor < data.endIndex {
            let nl = data[cursor...].firstIndex(of: 0x0A) ?? data.endIndex
            if nl > cursor {
                let slice = data[cursor..<nl]
                if let obj = try? JSONSerialization.jsonObject(with: Data(slice)) as? [String: Any],
                   let msg = obj["message"] as? [String: Any],
                   (msg["role"] as? String) == "assistant" {
                    let model = (msg["model"] as? String) ?? "claude"
                    if model != "<synthetic>" {
                        var isDuplicate = false
                        if let msgId = msg["id"] as? String, !msgId.isEmpty {
                            if !seenMessageHashes.insert(fnv1a64(msgId)).inserted { isDuplicate = true }
                        }
                        if !isDuplicate, let usage = msg["usage"] as? [String: Any] {
                            let input = (usage["input_tokens"] as? Int) ?? 0
                            let output = (usage["output_tokens"] as? Int) ?? 0
                            let cacheCreate = (usage["cache_creation_input_tokens"] as? Int) ?? 0
                            let cacheRead = (usage["cache_read_input_tokens"] as? Int) ?? 0

                            snapshot.inputTokens += input
                            snapshot.outputTokens += output
                            snapshot.cacheCreationTokens += cacheCreate
                            snapshot.cacheReadTokens += cacheRead
                            snapshot.byModel[model, default: 0] += (input + output + cacheCreate + cacheRead)
                            snapshot.estimatedCostUSD += estimateClaudeCostUSD(
                                model: model,
                                inputTokens: input,
                                outputTokens: output,
                                cacheCreationTokens: cacheCreate,
                                cacheReadTokens: cacheRead
                            )
                        }
                    }
                }
            }
            if nl == data.endIndex { break }
            cursor = data.index(after: nl)
        }
        return snapshot
    }

    nonisolated static func parseClaudeJSONLData(_ data: Data, seenMessageIds: inout Set<String>) -> ClaudeAnalyticsSnapshot {
        var snapshot = ClaudeAnalyticsSnapshot(scannedAt: Date())
        guard let text = String(data: data, encoding: .utf8) else { return snapshot }
        for line in text.split(whereSeparator: \.isNewline) {
            guard !line.isEmpty,
                  let lineData = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  let msg = obj["message"] as? [String: Any],
                  (msg["role"] as? String) == "assistant" else {
                continue
            }
            let model = (msg["model"] as? String) ?? "claude"
            if model == "<synthetic>" { continue }
            if let msgId = msg["id"] as? String, !msgId.isEmpty {
                if !seenMessageIds.insert(msgId).inserted { continue }
            }
            guard let usage = msg["usage"] as? [String: Any] else { continue }
            let input = (usage["input_tokens"] as? Int) ?? 0
            let output = (usage["output_tokens"] as? Int) ?? 0
            let cacheCreate = (usage["cache_creation_input_tokens"] as? Int) ?? 0
            let cacheRead = (usage["cache_read_input_tokens"] as? Int) ?? 0

            snapshot.inputTokens += input
            snapshot.outputTokens += output
            snapshot.cacheCreationTokens += cacheCreate
            snapshot.cacheReadTokens += cacheRead
            snapshot.byModel[model, default: 0] += (input + output + cacheCreate + cacheRead)
            snapshot.estimatedCostUSD += estimateClaudeCostUSD(
                model: model,
                inputTokens: input,
                outputTokens: output,
                cacheCreationTokens: cacheCreate,
                cacheReadTokens: cacheRead
            )
        }
        return snapshot
    }

    nonisolated static func estimateClaudeCostUSD(
        model: String,
        inputTokens: Int,
        outputTokens: Int,
        cacheCreationTokens: Int,
        cacheReadTokens: Int
    ) -> Double {
        let lower = model.lowercased()
        let inPerM: Double
        let outPerM: Double
        if lower.contains("opus") {
            inPerM = 15.0; outPerM = 75.0
        } else if lower.contains("haiku") {
            inPerM = 0.8; outPerM = 4.0
        } else {
            // Sonnet & default pricing baseline ($3 / $15 per 1M).
            inPerM = 3.0; outPerM = 15.0
        }
        let cacheCreatePerM = inPerM * 1.25
        let cacheReadPerM = inPerM * 0.10
        return (Double(inputTokens) * inPerM
            + Double(outputTokens) * outPerM
            + Double(cacheCreationTokens) * cacheCreatePerM
            + Double(cacheReadTokens) * cacheReadPerM) / 1_000_000.0
    }

    nonisolated static func formatCountdown(to target: Date, from now: Date = Date()) -> String {
        let remaining = Int(max(0, target.timeIntervalSince(now)))
        if remaining <= 0 { return "now" }
        let days = remaining / 86_400
        let hours = (remaining % 86_400) / 3600
        let mins = (remaining % 3600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(mins)m" }
        if mins > 0 { return "\(mins)m" }
        return "\(remaining)s"
    }

    nonisolated private static let isoLock = NSLock()
    nonisolated(unsafe) private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    nonisolated(unsafe) private static let isoBasic: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    nonisolated private static func parseISO8601(_ str: String) -> Date? {
        isoLock.lock(); defer { isoLock.unlock() }
        return isoFrac.date(from: str) ?? isoBasic.date(from: str)
    }
}
