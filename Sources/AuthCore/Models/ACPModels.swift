import Foundation

// MARK: - JSONValue

/// Lossless, permissive JSON value used for every ACP payload.
enum JSONValue: Codable, Equatable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null; return }
        if let b = try? c.decode(Bool.self) { self = .bool(b); return }
        if let i = try? c.decode(Int.self) { self = .int(i); return }
        if let d = try? c.decode(Double.self) { self = .double(d); return }
        if let s = try? c.decode(String.self) { self = .string(s); return }
        if let a = try? c.decode([JSONValue].self) { self = .array(a); return }
        if let o = try? c.decode([String: JSONValue].self) { self = .object(o); return }
        throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON value")
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .int(let i): try c.encode(i)
        case .double(let d): try c.encode(d)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    subscript(index: Int) -> JSONValue? {
        if case .array(let a) = self, a.indices.contains(index) { return a[index] }
        return nil
    }

    var string: String? { if case .string(let s) = self { return s }; return nil }
    var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    var array: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    var object: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
    var isNull: Bool { self == .null }
    var int: Int? {
        switch self {
        case .int(let i): return i
        case .double(let d) where d.rounded() == d && abs(d) < 9.0e15: return Int(d)
        case .string(let s): return Int(s)
        default: return nil
        }
    }
    var doubleValue: Double? {
        switch self {
        case .double(let d): return d
        case .int(let i): return Double(i)
        case .string(let s): return Double(s)
        default: return nil
        }
    }

    /// Compact single-line serialization (NDJSON-safe: JSONEncoder escapes newlines inside strings).
    func encodedLine() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.withoutEscapingSlashes]
        var data = try e.encode(self)
        data.append(0x0A)
        return data
    }

    static func parse(_ data: Data) -> JSONValue? {
        guard let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }
        return fromFoundation(obj)
    }

    private static func fromFoundation(_ any: Any) -> JSONValue {
        if any is NSNull { return .null }
        if let s = any as? String { return .string(s) }
        if let num = any as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return .bool(num.boolValue)
            }
            if CFNumberIsFloatType(num as CFNumber) {
                return .double(num.doubleValue)
            }
            return .int(num.intValue)
        }
        if let arr = any as? [Any] {
            var out: [JSONValue] = []
            out.reserveCapacity(arr.count)
            for item in arr { out.append(fromFoundation(item)) }
            return .array(out)
        }
        if let dict = any as? [String: Any] {
            var out: [String: JSONValue] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict { out[k] = fromFoundation(v) }
            return .object(out)
        }
        return .null
    }

    var compactDescription: String {
        guard let d = try? JSONEncoder().encode(self) else { return "" }
        return String(decoding: d, as: UTF8.self)
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
                     ExpressibleByDictionaryLiteral, ExpressibleByArrayLiteral, ExpressibleByNilLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int) { self = .int(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, b in b }))
    }
    init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    init(nilLiteral: ()) { self = .null }
}

// MARK: - Agent configuration (models / effort / modes)

struct AgentConfigChoice: Codable, Equatable, Hashable, Identifiable, Sendable {
    var value: String
    var name: String
    var description: String?
    var id: String { value }
}

struct AgentConfigOption: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var category: String?
    var currentValue: String?
    var options: [AgentConfigChoice]

    init(id: String, name: String, category: String?, currentValue: String?, options: [AgentConfigChoice]) {
        self.id = id; self.name = name; self.category = category
        self.currentValue = currentValue; self.options = options
    }

    init?(json: JSONValue) {
        guard let id = json["id"]?.string else { return nil }
        self.id = id
        name = json["name"]?.string ?? id
        category = json["category"]?.string
        currentValue = json["currentValue"]?.string
        var flat: [AgentConfigChoice] = []
        for opt in json["options"]?.array ?? [] {
            if let v = opt["value"]?.string {
                flat.append(AgentConfigChoice(value: v, name: opt["name"]?.string ?? v, description: opt["description"]?.string))
            } else if let group = opt["options"]?.array { // grouped select options
                for g in group {
                    if let v = g["value"]?.string {
                        flat.append(AgentConfigChoice(value: v, name: g["name"]?.string ?? v, description: g["description"]?.string))
                    }
                }
            }
        }
        options = flat
    }

    func displayName(for value: String?) -> String? {
        guard let value else { return nil }
        return options.first { $0.value == value }?.name ?? value
    }
}

struct AgentMode: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var description: String?
}

/// Everything Auth needs to render pickers for one agent, from `session/new`.
struct AgentCatalog: Codable, Equatable, Sendable {
    var configOptions: [AgentConfigOption] = []
    var modes: [AgentMode] = []
    var currentModeId: String?
    var effortsByModel: [String: [AgentConfigChoice]]?

    func effortOption(for model: String?) -> AgentConfigOption? {
        guard let model, let choices = effortsByModel?[model] else { return effortOption }
        return AgentConfigOption(id: "effort", name: "Reasoning effort", category: "thought_level",
                                 currentValue: nil, options: choices)
    }

    var modelOption: AgentConfigOption? { configOptions.first { $0.category == "model" } ?? configOptions.first { $0.id == "model" } }
    var effortOption: AgentConfigOption? {
        configOptions.first { $0.category == "thought_level" }
            ?? configOptions.first { $0.id == "effort" || $0.id == "thought_level" }
    }

    init() {}

    init(sessionResult r: JSONValue) {
        configOptions = (r["configOptions"]?.array ?? []).compactMap(AgentConfigOption.init(json:))
        if modelOptionMissing, let models = r["models"] {
            // Fallback: legacy `models.availableModels`.
            let choices = (models["availableModels"]?.array ?? []).compactMap { m -> AgentConfigChoice? in
                guard let id = m["modelId"]?.string else { return nil }
                return AgentConfigChoice(value: id, name: m["name"]?.string ?? id, description: m["description"]?.string)
            }
            if !choices.isEmpty {
                configOptions.insert(AgentConfigOption(id: "model", name: "Model", category: "model",
                                                       currentValue: models["currentModelId"]?.string, options: choices), at: 0)
            }
        }
        applyModes(r["modes"])
    }

    private var modelOptionMissing: Bool { modelOption == nil }

    mutating func applyModes(_ modesJSON: JSONValue?) {
        guard let m = modesJSON, m != .null else { return }
        currentModeId = m["currentModeId"]?.string ?? currentModeId
        let list = (m["availableModes"]?.array ?? []).compactMap { j -> AgentMode? in
            guard let id = j["id"]?.string else { return nil }
            return AgentMode(id: id, name: j["name"]?.string ?? id, description: j["description"]?.string)
        }
        if !list.isEmpty { modes = list }
    }

    mutating func applyConfigOptions(_ json: JSONValue?) {
        guard let arr = json?.array else { return }
        let parsed = arr.compactMap(AgentConfigOption.init(json:))
        if !parsed.isEmpty { configOptions = parsed }
    }

    /// ACP mode for Auth's per-canvas permission policy.
    func modeId(for policy: PermissionPolicy) -> String? {
        let ids = Set(modes.map(\.id))
        switch policy {
        case .requestReview, .default:
            return ids.contains("default") ? "default" : modes.first?.id
        case .auto:
            for candidate in ["auto", "accept-edits", "acceptEdits"] where ids.contains(candidate) { return candidate }
            return ids.contains("default") ? "default" : nil
        case .turbo:
            for candidate in ["bypassPermissions", "auto", "accept-edits", "acceptEdits"] where ids.contains(candidate) { return candidate }
            return ids.contains("default") ? "default" : nil
        }
    }
}

// MARK: - Permission requests

struct PermissionOptionInfo: Equatable, Identifiable, Sendable {
    var optionId: String
    var name: String
    var kind: String          // allow_once | allow_always | reject_once | reject_always
    var securityWarning: String? = nil
    var id: String { optionId }
    var isAllow: Bool { kind.hasPrefix("allow") }
}

struct PendingPermissionRequest: Identifiable, Equatable, Sendable {
    var id = UUID()
    var rpcId: JSONValue
    var provider: AgentProvider
    var sessionId: String
    var canvasId: UUID?
    var blockId: UUID?
    var toolCallId: String?
    var title: String
    var kind: String?
    var locations: [String]
    var hasUnverifiablePaths: Bool = false
    var detail: String?
    var securityWarning: String? = nil
    var codexMethod: String?
    var codexQuestions: [CodexQuestion]?
    var options: [PermissionOptionInfo]
    var receivedAt = Date()

    /// Antigravity sends clarifying user questions over `session/request_permission`
    /// with toolCallId prefixed by `interaction_`. Never auto-approve these.
    var isUserQuestion: Bool {
        codexQuestions != nil || toolCallId?.hasPrefix("interaction_") == true
    }

    init(rpcId: JSONValue, provider: AgentProvider, params: JSONValue) {
        self.rpcId = rpcId
        self.provider = provider
        sessionId = params["sessionId"]?.string ?? ""
        let tc = params["toolCall"] ?? .null
        toolCallId = tc["toolCallId"]?.string
        title = tc["title"]?.string ?? "Tool request"
        kind = tc["kind"]?.string
        let extracted = ACPParsing.extractCheckedPaths(from: tc)
        locations = extracted.paths
        hasUnverifiablePaths = extracted.hasUnverifiablePaths
        detail = ACPParsing.commandDetail(from: tc)
        let tcWarning = tc["securityWarning"]?.string
            ?? tc["_meta"]?["agy"]?["security"]?["warning"]?.string
            ?? params["_meta"]?["agy"]?["security"]?["warning"]?.string
        options = (params["options"]?.array ?? []).compactMap { o in
            guard let id = o["optionId"]?.string else { return nil }
            let warn = o["securityWarning"]?.string
                ?? o["_meta"]?["agy"]?["security"]?["warning"]?.string
            return PermissionOptionInfo(
                optionId: id,
                name: o["name"]?.string ?? id,
                kind: o["kind"]?.string ?? "",
                securityWarning: warn
            )
        }
        securityWarning = tcWarning ?? options.compactMap(\.securityWarning).first
    }
}

struct FailureClassification: Equatable, Sendable {
    var kind: FailureKind
    var resetAt: Date?
    var cleanMessage: String
}

enum FailureClassifier {
    static func classify(error: Error? = nil, message: String? = nil) -> FailureClassification {
        let rawMessage = message ?? error?.localizedDescription ?? "Unknown error"
        let trimmed = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()

        if let acpErr = error as? ACPError {
            if acpErr.isAuthError {
                return FailureClassification(kind: .authentication, resetAt: nil, cleanMessage: trimmed)
            }
            switch acpErr {
            case .processExited:
                // Only classify as exit unless stderr contains a stronger quota/rate/auth signal.
                if let inner = classifyFromText(lower, raw: trimmed), inner.kind != .unknown {
                    return inner
                }
                return FailureClassification(kind: .agentExited, resetAt: nil, cleanMessage: trimmed)
            case .binaryMissing:
                return FailureClassification(kind: .agentExited, resetAt: nil, cleanMessage: trimmed)
            case .timeout, .launchFailed, .invalidResponse, .rpc:
                break
            }
        }

        if let fromText = classifyFromText(lower, raw: trimmed) {
            return fromText
        }
        return FailureClassification(kind: .unknown, resetAt: nil, cleanMessage: trimmed)
    }

    private static func classifyFromText(_ lower: String, raw: String) -> FailureClassification? {
        if lower.contains("authenticat") || lower.contains("not logged in") || lower.contains("log in")
            || lower.contains("login") || lower.contains("sign in") || lower.contains("oauth")
            || lower.contains("unauthorized") || lower.contains("invalid api key") || lower.contains("401") {
            return FailureClassification(kind: .authentication, resetAt: nil, cleanMessage: raw)
        }
        if lower.contains("quota") || lower.contains("usage limit") || lower.contains("credit")
            || lower.contains("billing") || lower.contains("budget") || lower.contains("insufficient_quota")
            || lower.contains("hit your limit") || lower.contains("out of usage") {
            return FailureClassification(kind: .quotaExhausted, resetAt: parseResetDate(from: raw), cleanMessage: raw)
        }
        if lower.contains("rate limit") || lower.contains("rate_limit") || lower.contains("too many requests")
            || lower.contains("429") || lower.contains("throttl") || lower.contains("overloaded") {
            return FailureClassification(kind: .rateLimited, resetAt: parseResetDate(from: raw), cleanMessage: raw)
        }
        if lower.contains("context length") || lower.contains("context_length") || lower.contains("prompt is too long")
            || lower.contains("too many tokens") || lower.contains("maximum context") || lower.contains("token limit") {
            return FailureClassification(kind: .contextTooLong, resetAt: nil, cleanMessage: raw)
        }
        if lower.contains("model not found") || lower.contains("model_not_found") || lower.contains("unsupported model")
            || lower.contains("model unavailable") || lower.contains("does not exist") {
            return FailureClassification(kind: .modelUnavailable, resetAt: nil, cleanMessage: raw)
        }
        if lower.contains("content policy") || lower.contains("safety") || lower.contains("refused")
            || lower.contains("policy violation") || lower.contains("blocked by") {
            return FailureClassification(kind: .providerRefused, resetAt: nil, cleanMessage: raw)
        }
        return nil
    }

    static func parseResetDate(from text: String, now: Date = Date()) -> Date? {
        // Check ISO8601 timestamps inside the message.
        if let range = text.range(of: #"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z?"#, options: .regularExpression) {
            let token = String(text[range])
            let f1 = ISO8601DateFormatter()
            f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f1.date(from: token) { return d }
            let f2 = ISO8601DateFormatter()
            f2.formatOptions = [.withInternetDateTime]
            if let d = f2.date(from: token) { return d }
        }
        // Check relative durations such as "2h 15m", "45m", "30s".
        var seconds: TimeInterval = 0
        let pattern = #"(\d+)\s*(h|hr|hrs|hour|hours|m|min|mins|minute|minutes|s|sec|secs|second|seconds)\b"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
            let ns = text as NSString
            let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            for match in matches where match.numberOfRanges >= 3 {
                let value = Double(ns.substring(with: match.range(at: 1))) ?? 0
                let unit = ns.substring(with: match.range(at: 2)).lowercased()
                if unit.hasPrefix("h") { seconds += value * 3600 }
                else if unit.hasPrefix("m") { seconds += value * 60 }
                else if unit.hasPrefix("s") { seconds += value }
            }
        }
        return seconds > 0 ? now.addingTimeInterval(seconds) : nil
    }
}

// MARK: - Parsing helpers shared by the stream handler and permission requests

enum ACPParsing {
    /// Paths a tool call touches: `locations[].path` (or bare strings) plus diff paths.
    static func locations(from toolCall: JSONValue) -> [String] {
        extractCheckedPaths(from: toolCall).paths
    }

    /// Extracts all path locations from `locations`, `content` diffs, AND `rawInput`/`args`.
    /// Flags `hasUnverifiablePaths = true` when a path-bearing field cannot be cleanly resolved.
    static func extractCheckedPaths(from toolCall: JSONValue) -> (paths: [String], hasUnverifiablePaths: Bool) {
        var out: [String] = []
        var unverifiable = false

        for loc in toolCall["locations"]?.array ?? [] {
            if let p = loc["path"]?.string ?? loc.string {
                if !p.isEmpty { out.append(p) }
            } else {
                unverifiable = true
            }
        }
        for item in toolCall["content"]?.array ?? [] where item["type"]?.string == "diff" {
            if let p = item["path"]?.string, !p.isEmpty { out.append(p) }
        }

        let raw = toolCall["rawInput"] ?? toolCall["args"]
        let pathKeys = [
            "path", "file_path", "filepath", "file", "target_file", "TargetFile",
            "AbsolutePath", "directory", "Directory", "dir", "cwd", "destination",
            "dest", "source", "src", "paths", "files"
        ]
        if case .object(let dict) = raw {
            for key in pathKeys {
                guard let val = dict[key] else { continue }
                switch val {
                case .string(let s):
                    let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        unverifiable = true
                    } else {
                        out.append(trimmed)
                    }
                case .array(let arr):
                    for item in arr {
                        if let s = item.string, !s.isEmpty {
                            out.append(s)
                        } else {
                            unverifiable = true
                        }
                    }
                case .null:
                    break
                default:
                    unverifiable = true
                }
            }
        }

        var seen = Set<String>()
        let unique = out.filter { seen.insert($0).inserted }
        return (unique, unverifiable)
    }

    /// A human-readable command/argument summary for execute-style tools.
    static func commandDetail(from toolCall: JSONValue) -> String? {
        let raw = toolCall["rawInput"] ?? toolCall["args"]
        for key in ["command", "Command", "CommandLine", "cmd", "query", "url", "pattern"] {
            if let v = raw?[key]?.string, !v.isEmpty { return v }
            if let arr = raw?[key]?.array {
                let s = arr.compactMap(\.string).joined(separator: " ")
                if !s.isEmpty { return s }
            }
        }
        return nil
    }

    /// Extracts displayable text from a ContentBlock (`{type:"text", text}` or resource links).
    static func text(fromContentBlock c: JSONValue) -> String? {
        switch c["type"]?.string {
        case "text": return c["text"]?.string
        case "resource_link": return c["uri"]?.string.map { "<\($0)>" }
        case "resource": return c["resource"]?["text"]?.string
        default: return c["text"]?.string
        }
    }
}
