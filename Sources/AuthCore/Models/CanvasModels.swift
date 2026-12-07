import Foundation
import SwiftUI

// MARK: - Enums

enum AgentProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case antigravity
    case claude
    var id: String { rawValue }
    var displayName: String { self == .antigravity ? "Antigravity" : "Claude" }
}

enum PermissionPolicy: String, Codable, CaseIterable, Sendable {
    case ask
    case autoInWorkspace

    var shortLabel: String { self == .ask ? "Ask" : "Auto" }
    var longLabel: String {
        self == .ask ? "Ask before running tools" : "Auto-approve in workspace"
    }
}

/// Curated, eye-friendly card tints (see `Theme.cardTint`).
enum CardColor: String, Codable, CaseIterable, Identifiable, Sendable {
    case `default`, indigo, terracotta, emerald, amber, rose, violet, slate
    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    /// Unknown raw values (from a newer build) fall back to `.default` instead of failing the decode.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = CardColor(rawValue: raw) ?? .default
    }
}

enum BlockStatus: String, Codable, Sendable {
    case idle, streaming, awaitingPermission, completed, cancelled, error

    var isActive: Bool { self == .streaming || self == .awaitingPermission }
}

// MARK: - Value types

struct CanvasPoint: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
    static let zero = CanvasPoint(x: 0, y: 0)
}

struct FileDiffRecord: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var path: String
    var oldText: String?
    var newText: String
}

struct ToolCallRecord: Codable, Identifiable, Equatable, Sendable {
    var id: String                  // ACP toolCallId
    var title: String
    var kind: String?               // read, edit, execute, search, delete, etc.
    var status: String              // pending, in_progress, completed, failed
    var locations: [String] = []
    var outputText: String = ""
    var diffs: [FileDiffRecord] = []
    var autoApproved: Bool = false
}

struct BlockNode: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var parentId: UUID?
    var position: CanvasPoint
    var isManuallyPositioned: Bool = false
    /// User-resized card width in world points (`nil` = default width).
    var customWidth: Double?
    var cardColor: CardColor = .default

    var agent: AgentProvider
    var modelId: String?
    var modelName: String?
    var effortLevel: String?

    var promptText: String
    var thinkingText: String = ""
    var responseMarkdown: String = ""
    var toolCalls: [ToolCallRecord] = []
    var status: BlockStatus = .idle
    var errorMessage: String?

    var acpSessionId: String?
    var ownsSessionTip: Bool = false
    var sessionCwd: String?
    var tokenUsed: Int?
    var tokenLimit: Int?

    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    init(id: UUID = UUID(), parentId: UUID? = nil, position: CanvasPoint, agent: AgentProvider,
         modelId: String? = nil, modelName: String? = nil, effortLevel: String? = nil,
         promptText: String) {
        self.id = id
        self.parentId = parentId
        self.position = position
        self.agent = agent
        self.modelId = modelId
        self.modelName = modelName
        self.effortLevel = effortLevel
        self.promptText = promptText
    }

    private enum CodingKeys: String, CodingKey {
        case id, parentId, position, isManuallyPositioned, customWidth, cardColor, agent, modelId, modelName, effortLevel
        case promptText, thinkingText, responseMarkdown, toolCalls, status, errorMessage
        case acpSessionId, ownsSessionTip, sessionCwd, tokenUsed, tokenLimit, createdAt, updatedAt
    }

    /// Tolerant decoder: any missing non-essential key falls back to its default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        parentId = try c.decodeIfPresent(UUID.self, forKey: .parentId)
        position = try c.decodeIfPresent(CanvasPoint.self, forKey: .position) ?? .zero
        isManuallyPositioned = try c.decodeIfPresent(Bool.self, forKey: .isManuallyPositioned) ?? false
        customWidth = (try? c.decodeIfPresent(Double.self, forKey: .customWidth)).flatMap { $0 }.flatMap { $0.isFinite ? $0 : nil }
        cardColor = (try? c.decodeIfPresent(CardColor.self, forKey: .cardColor)).flatMap { $0 } ?? .default
        agent = try c.decodeIfPresent(AgentProvider.self, forKey: .agent) ?? .antigravity
        modelId = try c.decodeIfPresent(String.self, forKey: .modelId)
        modelName = try c.decodeIfPresent(String.self, forKey: .modelName)
        effortLevel = try c.decodeIfPresent(String.self, forKey: .effortLevel)
        promptText = try c.decodeIfPresent(String.self, forKey: .promptText) ?? ""
        thinkingText = try c.decodeIfPresent(String.self, forKey: .thinkingText) ?? ""
        responseMarkdown = try c.decodeIfPresent(String.self, forKey: .responseMarkdown) ?? ""
        toolCalls = try c.decodeIfPresent([ToolCallRecord].self, forKey: .toolCalls) ?? []
        status = try c.decodeIfPresent(BlockStatus.self, forKey: .status) ?? .idle
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
        acpSessionId = try c.decodeIfPresent(String.self, forKey: .acpSessionId)
        ownsSessionTip = try c.decodeIfPresent(Bool.self, forKey: .ownsSessionTip) ?? false
        sessionCwd = try c.decodeIfPresent(String.self, forKey: .sessionCwd)
        tokenUsed = try c.decodeIfPresent(Int.self, forKey: .tokenUsed)
        tokenLimit = try c.decodeIfPresent(Int.self, forKey: .tokenLimit)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    var allDiffs: [FileDiffRecord] { toolCalls.flatMap(\.diffs) }
    var touchedFiles: [String] {
        var seen = Set<String>()
        var out: [String] = []
        for d in allDiffs where !seen.contains(d.path) { seen.insert(d.path); out.append(d.path) }
        return out
    }
}

struct ViewportState: Codable, Equatable, Sendable {
    var offsetX: Double = 0
    var offsetY: Double = 0
    var scale: Double = 1.0

    static let minScale: Double = 0.25
    static let maxScale: Double = 1.80
}

struct CanvasDocument: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var title: String = "Untitled Canvas"
    var workspacePath: String? = nil
    var permissionPolicy: PermissionPolicy = .ask
    var defaultAgent: AgentProvider = .antigravity
    var viewport: ViewportState = ViewportState()
    var blocks: [BlockNode] = []
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    init(id: UUID = UUID(), title: String = "Untitled Canvas", defaultAgent: AgentProvider = .antigravity) {
        self.id = id
        self.title = title
        self.defaultAgent = defaultAgent
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, workspacePath, permissionPolicy, defaultAgent, viewport, blocks, createdAt, updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Untitled Canvas"
        workspacePath = try c.decodeIfPresent(String.self, forKey: .workspacePath)
        permissionPolicy = try c.decodeIfPresent(PermissionPolicy.self, forKey: .permissionPolicy) ?? .ask
        defaultAgent = try c.decodeIfPresent(AgentProvider.self, forKey: .defaultAgent) ?? .antigravity
        viewport = try c.decodeIfPresent(ViewportState.self, forKey: .viewport) ?? ViewportState()
        blocks = try c.decodeIfPresent([BlockNode].self, forKey: .blocks) ?? []
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    // MARK: Tree helpers

    func index(of id: UUID) -> Int? { blocks.firstIndex { $0.id == id } }
    func block(_ id: UUID?) -> BlockNode? {
        guard let id else { return nil }
        return blocks.first { $0.id == id }
    }
    func children(of id: UUID) -> [BlockNode] {
        blocks.filter { $0.parentId == id }.sorted { $0.createdAt < $1.createdAt }
    }
    /// Root → … → block (inclusive).
    func lineage(of id: UUID) -> [BlockNode] {
        var chain: [BlockNode] = []
        var cursor = block(id)
        var guardSet = Set<UUID>()
        while let b = cursor, !guardSet.contains(b.id) {
            guardSet.insert(b.id)
            chain.append(b)
            cursor = block(b.parentId)
        }
        return chain.reversed()
    }
    /// The block and all of its descendants.
    func subtreeIds(of id: UUID) -> Set<UUID> {
        var result: Set<UUID> = [id]
        var frontier = [id]
        while let next = frontier.popLast() {
            for child in blocks where child.parentId == next && !result.contains(child.id) {
                result.insert(child.id)
                frontier.append(child.id)
            }
        }
        return result
    }

    var summary: CanvasSummary {
        CanvasSummary(id: id, title: title, workspacePath: workspacePath, permissionPolicy: permissionPolicy,
                      defaultAgent: defaultAgent, createdAt: createdAt, updatedAt: updatedAt,
                      blockCount: blocks.count)
    }
}

struct CanvasSummary: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var title: String
    var workspacePath: String?
    var permissionPolicy: PermissionPolicy
    var defaultAgent: AgentProvider
    var createdAt: Date
    var updatedAt: Date
    var blockCount: Int
}

// MARK: - Preferences

enum AppearanceMode: String, Codable, CaseIterable, Sendable {
    case system, dark, light
    var label: String { rawValue.capitalized }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }

    var iconName: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .dark: return "moon.stars.fill"
        case .light: return "sun.max.fill"
        }
    }
}

struct Preferences: Codable, Equatable, Sendable {
    var appearance: AppearanceMode = .system
    var defaultAgent: AgentProvider = .antigravity
    var defaultModels: [String: String] = [:]   // provider rawValue → config value
    var defaultEfforts: [String: String] = [:]  // provider rawValue → config value
    var binaryOverrides: [String: String] = [:] // provider rawValue → absolute path
    var sendWithCommandReturn: Bool = false     // false: Return sends, ⇧Return newline
    var sidebarVisible: Bool = true
    var terminalVisible: Bool = false
    var terminalWidth: Double = 420
    var lastCanvasId: UUID?

    static let terminalMinWidth: Double = 300
    static let terminalMaxWidth: Double = 720

    init() {}

    private enum CodingKeys: String, CodingKey {
        case appearance, defaultAgent, defaultModels, defaultEfforts, binaryOverrides
        case sendWithCommandReturn, sidebarVisible, terminalVisible, terminalWidth, lastCanvasId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        appearance = try c.decodeIfPresent(AppearanceMode.self, forKey: .appearance) ?? .system
        defaultAgent = try c.decodeIfPresent(AgentProvider.self, forKey: .defaultAgent) ?? .antigravity
        defaultModels = try c.decodeIfPresent([String: String].self, forKey: .defaultModels) ?? [:]
        defaultEfforts = try c.decodeIfPresent([String: String].self, forKey: .defaultEfforts) ?? [:]
        binaryOverrides = try c.decodeIfPresent([String: String].self, forKey: .binaryOverrides) ?? [:]
        sendWithCommandReturn = try c.decodeIfPresent(Bool.self, forKey: .sendWithCommandReturn) ?? false
        sidebarVisible = try c.decodeIfPresent(Bool.self, forKey: .sidebarVisible) ?? true
        terminalVisible = try c.decodeIfPresent(Bool.self, forKey: .terminalVisible) ?? false
        let tw = try c.decodeIfPresent(Double.self, forKey: .terminalWidth) ?? 420
        terminalWidth = clamp(tw.isFinite ? tw : 420, Self.terminalMinWidth, Self.terminalMaxWidth)
        lastCanvasId = try c.decodeIfPresent(UUID.self, forKey: .lastCanvasId)
    }

    func binaryOverride(for p: AgentProvider) -> String? {
        guard let v = binaryOverrides[p.rawValue]?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { return nil }
        return v
    }
}
