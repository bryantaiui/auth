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

    /// Compact single-line serialization (NDJSON-safe: JSONEncoder escapes newlines inside strings).
    func encodedLine() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.withoutEscapingSlashes]
        var data = try e.encode(self)
        data.append(0x0A)
        return data
    }

    static func parse(_ data: Data) -> JSONValue? { try? JSONDecoder().decode(JSONValue.self, from: data) }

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

struct AgentConfigChoice: Equatable, Hashable, Identifiable, Sendable {
    var value: String
    var name: String
    var description: String?
    var id: String { value }
}

struct AgentConfigOption: Equatable, Identifiable, Sendable {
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

struct AgentMode: Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var description: String?
}

/// Everything Auth needs to render pickers for one agent, from `session/new`.
struct AgentCatalog: Equatable, Sendable {
    var configOptions: [AgentConfigOption] = []
    var modes: [AgentMode] = []
    var currentModeId: String?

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
        case .ask:
            return ids.contains("default") ? "default" : modes.first?.id
        case .autoInWorkspace:
            for candidate in ["auto", "accept-edits", "acceptEdits"] where ids.contains(candidate) { return candidate }
            return ids.contains("default") ? "default" : nil
        }
    }
}

// MARK: - Permission requests

struct PermissionOptionInfo: Equatable, Identifiable, Sendable {
    var optionId: String
    var name: String
    var kind: String          // allow_once | allow_always | reject_once | reject_always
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
    var detail: String?
    var options: [PermissionOptionInfo]
    var receivedAt = Date()

    init(rpcId: JSONValue, provider: AgentProvider, params: JSONValue) {
        self.rpcId = rpcId
        self.provider = provider
        sessionId = params["sessionId"]?.string ?? ""
        let tc = params["toolCall"] ?? .null
        toolCallId = tc["toolCallId"]?.string
        title = tc["title"]?.string ?? "Tool request"
        kind = tc["kind"]?.string
        locations = ACPParsing.locations(from: tc)
        detail = ACPParsing.commandDetail(from: tc)
        options = (params["options"]?.array ?? []).compactMap { o in
            guard let id = o["optionId"]?.string else { return nil }
            return PermissionOptionInfo(optionId: id, name: o["name"]?.string ?? id, kind: o["kind"]?.string ?? "")
        }
    }
}

// MARK: - Parsing helpers shared by the stream handler and permission requests

enum ACPParsing {
    /// Paths a tool call touches: `locations[].path` (or bare strings) plus diff paths.
    static func locations(from toolCall: JSONValue) -> [String] {
        var out: [String] = []
        for loc in toolCall["locations"]?.array ?? [] {
            if let p = loc["path"]?.string ?? loc.string { out.append(p) }
        }
        for item in toolCall["content"]?.array ?? [] where item["type"]?.string == "diff" {
            if let p = item["path"]?.string { out.append(p) }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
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
