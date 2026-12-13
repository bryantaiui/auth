import Foundation

enum UsageLimit {
    static func cooldown(for failure: FailureClassification, reportedAt: Date) -> Date? {
        switch failure.kind {
        case .quotaExhausted: return failure.resetAt ?? reportedAt.addingTimeInterval(900)
        case .rateLimited: return failure.resetAt ?? reportedAt.addingTimeInterval(120)
        default: return nil
        }
    }

    /// Some provider adapters put a quota banner in an otherwise empty successful response.
    /// Match the complete banner so an answer discussing quotas does not trigger a retry.
    static func notice(_ text: String, now: Date = Date()) -> FailureClassification? {
        guard text.utf8.count <= 240 else { return nil }
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = message.lowercased().replacingOccurrences(of: "’", with: "'")
        let pattern = #"^(you've hit your (?:usage )?limit|you have (?:hit|reached) your (?:usage )?limit|you(?:'ve| have) reached your (?:usage )?limit|(?:claude )?usage limit (?:reached|exceeded)|rate limit (?:reached|exceeded))[.!]?(?:[ \t·—–-]+resets?(?: at| in)? [^\n]+)?[.!]?$"#
        guard normalized.range(of: pattern, options: .regularExpression) != nil else { return nil }
        let kind: FailureKind = normalized.hasPrefix("rate limit") ? .rateLimited : .quotaExhausted
        let reset = clockReset(in: message, now: now)
            ?? FailureClassifier.parseResetDate(from: message, now: now)
        return FailureClassification(kind: kind, resetAt: reset, cleanMessage: message)
    }

    static func claudeFamily(for window: String?) -> String? {
        switch window {
        case "seven_day_opus": return "opus"
        case "seven_day_sonnet": return "sonnet"
        default: return nil
        }
    }

    static func modelFamily(for error: Error, provider: AgentProvider) -> String? {
        guard provider == .claude, let rpc = error as? ACPError, case .rpc(_, _, let data) = rpc else { return nil }
        let limit = data?["rateLimit"] ?? data?["rate_limit_info"]
        return claudeFamily(for: limit?["rateLimitType"]?.string ?? limit?["rate_limit_type"]?.string)
    }

    static func from(error: Error, now: Date = Date()) -> FailureClassification? {
        guard let error = error as? ACPError else { return nil }
        if case .rpc(let code, let message, let data) = error {
            let kind = FailureClassifier.classify(message: message).kind
            if kind == .providerRefused { return nil }
            let type = (data?["errorKind"]?.string ?? data?["type"]?.string ?? "").lowercased()
            let limited: FailureKind
            let notice = notice(message, now: now)
            if kind == .quotaExhausted || notice?.kind == .quotaExhausted ||
                ["quota_exhausted", "insufficient_quota", "usage_limit", "billing_error", "account_on_hold"].contains(type) {
                limited = .quotaExhausted
            } else if kind == .rateLimited || code == 429 || ["rate_limit", "rate_limited", "rate_limit_error"].contains(type) {
                limited = .rateLimited
            } else { return notice }
            let window = data?["rateLimit"] ?? data?["rate_limit_info"] ?? data
            let values = [window?["resetAt"], window?["resetsAt"], window?["resets_at"]]
            let timestamp = values.compactMap { $0?.doubleValue }.first
            let declared = timestamp.flatMap { value -> Date? in
                guard value.isFinite else { return nil }
                return Date(timeIntervalSince1970: value > 10_000_000_000 ? value / 1000 : value)
            }
            let seconds = data?["retryAfterSeconds"]?.doubleValue
            let retryAfter = seconds.flatMap { value -> Date? in
                value.isFinite && value >= 0 ? now.addingTimeInterval(value) : nil
            }
            let reset = declared ?? retryAfter ?? notice?.resetAt ?? FailureClassifier.parseResetDate(from: message, now: now)
            return FailureClassification(kind: limited, resetAt: reset, cleanMessage: message)
        }
        return nil
    }

    private static func clockReset(in original: String, now: Date) -> Date? {
        let pattern = #"resets?(?: at)? (?:(today|tomorrow)\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)(?:\s*\(([^)]+)\))?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: original, range: NSRange(original.startIndex..., in: original)) else { return nil }
        func group(_ index: Int) -> String? {
            Range(match.range(at: index), in: original).map { String(original[$0]) }
        }
        guard let hour = group(2).flatMap(Int.init), (1...12).contains(hour) else { return nil }
        let minute = group(3).flatMap(Int.init) ?? 0
        guard minute < 60 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        if let zone = group(5) {
            guard let timeZone = TimeZone(identifier: zone) ?? TimeZone(abbreviation: zone) else { return nil }
            calendar.timeZone = timeZone
        }
        var start = calendar.startOfDay(for: now)
        if group(1)?.lowercased() == "tomorrow" {
            start = calendar.date(byAdding: .day, value: 1, to: start) ?? start
        }
        let targetHour = hour % 12 + (group(4)?.lowercased() == "pm" ? 12 : 0)
        guard let result = calendar.date(bySettingHour: targetHour, minute: minute, second: 0, of: start) else { return nil }
        if group(1) == nil && result <= now { return calendar.date(byAdding: .day, value: 1, to: result) }
        return result
    }
}
