import Foundation
import SwiftUI

// MARK: - Enums

enum AgentProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case antigravity
    case claude
    case codex
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .antigravity: return "Antigravity"
        case .claude: return "Claude"
        case .codex: return "Codex"
        }
    }
    var opposite: AgentProvider { self == .antigravity ? .claude : .antigravity }
}

enum PermissionPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    case requestReview
    case `default`
    case auto
    case turbo

    // Backward-compatibility aliases for existing call sites and tests.
    static let ask: PermissionPolicy = .requestReview
    static let autoInWorkspace: PermissionPolicy = .auto

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .requestReview: return "Request Review"
        case .default: return "Default"
        case .auto: return "Auto"
        case .turbo: return "Turbo"
        }
    }

    var compactLabel: String {
        switch self {
        case .requestReview: return "Review"
        case .default: return "Default"
        case .auto: return "Auto"
        case .turbo: return "Turbo"
        }
    }

    var longLabel: String {
        switch self {
        case .requestReview: return "Always ask before running tools or editing files"
        case .default: return "Auto-approve safe reads; ask before edits and commands"
        case .auto: return "Auto-approve edits and safe tools inside workspace"
        case .turbo: return "Auto-approve all local tools and commands without asking"
        }
    }

    var iconName: String {
        switch self {
        case .requestReview: return "hand.raised"
        case .default: return "shield"
        case .auto: return "checkmark.shield"
        case .turbo: return "bolt.shield"
        }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "requestReview", "ask": self = .requestReview
        case "default": self = .default
        case "auto", "autoInWorkspace": self = .auto
        case "turbo": self = .turbo
        default: self = .default
        }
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

/// How much of a canvas an agent sees when answering a prompt on it.
enum CanvasContextScope: String, Codable, CaseIterable, Sendable {
    case fullCanvas
    case branchOnly

    var label: String { self == .fullCanvas ? "Full Canvas" : "Strict Branch Only" }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = CanvasContextScope(rawValue: raw) ?? .fullCanvas
    }
}

/// Where the chat composer lives: the floating bottom pill or the right sidebar.
enum ChatDockMode: String, Codable, CaseIterable, Sendable {
    case bottomPill
    case rightSidebar

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ChatDockMode(rawValue: raw) ?? .bottomPill
    }
}

/// Which border of a card an aesthetic connector attaches to (`.auto` picks the nearest facing side).
enum ConnectorAnchor: String, Codable, CaseIterable, Sendable {
    case auto, top, right, bottom, left

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ConnectorAnchor(rawValue: raw) ?? .auto
    }
}

enum ConnectorLineStyle: String, Codable, CaseIterable, Sendable {
    case dashed, solid

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ConnectorLineStyle(rawValue: raw) ?? .dashed
    }
}

/// Purely visual aesthetic arrow between two cards. Ignored by AI context and tree layout.
struct CanvasConnector: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var fromBlockId: UUID
    var toBlockId: UUID
    var fromAnchor: ConnectorAnchor = .auto
    var toAnchor: ConnectorAnchor = .auto
    var color: CardColor = .default
    var style: ConnectorLineStyle = .dashed
    var label: String? = nil
    var createdAt: Date = Date()

    init(id: UUID = UUID(), fromBlockId: UUID, toBlockId: UUID,
         fromAnchor: ConnectorAnchor = .auto, toAnchor: ConnectorAnchor = .auto,
         color: CardColor = .default, style: ConnectorLineStyle = .dashed,
         label: String? = nil, createdAt: Date = Date()) {
        self.id = id
        self.fromBlockId = fromBlockId
        self.toBlockId = toBlockId
        self.fromAnchor = fromAnchor
        self.toAnchor = toAnchor
        self.color = color
        self.style = style
        self.label = label
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, fromBlockId, toBlockId, fromAnchor, toAnchor, color, style, label, createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        fromBlockId = try c.decode(UUID.self, forKey: .fromBlockId)
        toBlockId = try c.decode(UUID.self, forKey: .toBlockId)
        fromAnchor = (try? c.decodeIfPresent(ConnectorAnchor.self, forKey: .fromAnchor)).flatMap { $0 } ?? .auto
        toAnchor = (try? c.decodeIfPresent(ConnectorAnchor.self, forKey: .toAnchor)).flatMap { $0 } ?? .auto
        color = (try? c.decodeIfPresent(CardColor.self, forKey: .color)).flatMap { $0 } ?? .default
        style = (try? c.decodeIfPresent(ConnectorLineStyle.self, forKey: .style)).flatMap { $0 } ?? .dashed
        label = try c.decodeIfPresent(String.self, forKey: .label)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
}

enum DataStorageKind: String, Codable, Sendable {
    /// Zero-copy pointer to the user's own file or folder (any size).
    case linkedReference
    /// Copied into `~/Library/Application Support/Auth/Data/<canvasId>/`.
    case managedCopy

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = DataStorageKind(rawValue: raw) ?? .linkedReference
    }
}

/// A file or folder attached to a canvas's Data panel.
struct CanvasDataItem: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var displayName: String
    var path: String
    var isDirectory: Bool = false
    var byteSize: Int64 = 0
    var storageKind: DataStorageKind = .linkedReference
    var includeInContext: Bool = true
    var schemaSummary: String?
    var addedAt: Date = Date()

    init(id: UUID = UUID(), displayName: String, path: String, isDirectory: Bool = false, byteSize: Int64 = 0,
         storageKind: DataStorageKind = .linkedReference, includeInContext: Bool = true,
         schemaSummary: String? = nil, addedAt: Date = Date()) {
        self.id = id
        self.displayName = displayName
        self.path = path
        self.isDirectory = isDirectory
        self.byteSize = byteSize
        self.storageKind = storageKind
        self.includeInContext = includeInContext
        self.schemaSummary = schemaSummary
        self.addedAt = addedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, displayName, path, isDirectory, byteSize, storageKind, includeInContext, schemaSummary, addedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? (path as NSString).lastPathComponent
        isDirectory = try c.decodeIfPresent(Bool.self, forKey: .isDirectory) ?? false
        byteSize = try c.decodeIfPresent(Int64.self, forKey: .byteSize) ?? 0
        storageKind = (try? c.decodeIfPresent(DataStorageKind.self, forKey: .storageKind)).flatMap { $0 } ?? .linkedReference
        includeInContext = try c.decodeIfPresent(Bool.self, forKey: .includeInContext) ?? true
        schemaSummary = try c.decodeIfPresent(String.self, forKey: .schemaSummary)
        addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
    }

    /// Stable fingerprint of what the agent is told about this item (changes ⇒ re-inject context).
    var contextSignature: String {
        "\(id.uuidString)|\(path)|\(byteSize)|\(includeInContext)|\(schemaSummary ?? "")"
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

/// Archived response version created before retrying or switching agents on an existing card.
struct BlockRevision: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var agent: AgentProvider
    var modelId: String?
    var modelName: String?
    var effortLevel: String?
    var thinkingText: String = ""
    var responseMarkdown: String = ""
    var toolCalls: [ToolCallRecord] = []
    var status: BlockStatus = .completed
    var errorMessage: String?
    var tokenUsed: Int?
    var tokenLimit: Int?
    var createdAt: Date = Date()
    var codexThreadId: String?
    var codexTurnId: String?
}

enum FailureKind: String, Codable, Equatable, Sendable {
    case authentication
    case quotaExhausted
    case rateLimited
    case contextTooLong
    case modelUnavailable
    case providerRefused
    case agentExited
    case unknown

    var title: String {
        switch self {
        case .authentication: return "Sign-in Required"
        case .quotaExhausted: return "Quota Exhausted"
        case .rateLimited: return "Rate Limited"
        case .contextTooLong: return "Context Too Long"
        case .modelUnavailable: return "Model Unavailable"
        case .providerRefused: return "Request Refused"
        case .agentExited: return "Agent Exited"
        case .unknown: return "Request Failed"
        }
    }

    var badgeLabel: String {
        switch self {
        case .authentication: return "Auth"
        case .quotaExhausted: return "Quota"
        case .rateLimited: return "Rate Limit"
        case .contextTooLong: return "Context"
        case .modelUnavailable: return "Model"
        case .providerRefused: return "Refused"
        case .agentExited: return "Exited"
        case .unknown: return "Error"
        }
    }

    var supportsOppositeAgentHandoff: Bool {
        switch self {
        case .quotaExhausted, .rateLimited, .modelUnavailable, .providerRefused, .authentication:
            return true
        case .contextTooLong, .agentExited, .unknown:
            return false
        }
    }
}

struct QuickCommand: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var trigger: String
    var title: String
    var template: String
    var isBuiltIn: Bool = false

    static let builtIns: [QuickCommand] = [
        QuickCommand(
            id: UUID(uuidString: "A1000001-0000-0000-0000-000000000001")!,
            trigger: "explain",
            title: "Explain Code or Concept",
            template: "Explain clearly and concisely how this works, highlighting edge cases and key invariants:\n\n{{selection}}\n{{input}}",
            isBuiltIn: true
        ),
        QuickCommand(
            id: UUID(uuidString: "A1000001-0000-0000-0000-000000000002")!,
            trigger: "fix",
            title: "Diagnose & Fix Issue",
            template: "Find the root cause of the issue and implement a minimal, verified fix:\n\n{{selection}}\n{{input}}",
            isBuiltIn: true
        ),
        QuickCommand(
            id: UUID(uuidString: "A1000001-0000-0000-0000-000000000003")!,
            trigger: "test",
            title: "Write & Run Tests",
            template: "Write focused unit/integration tests covering normal paths and regressions, then run them to confirm pass:\n\n{{selection}}\n{{input}}",
            isBuiltIn: true
        ),
        QuickCommand(
            id: UUID(uuidString: "A1000001-0000-0000-0000-000000000004")!,
            trigger: "refactor",
            title: "Refactor Cleanly",
            template: "Refactor for clarity, zero duplicated logic, and strict type safety without changing external behavior:\n\n{{selection}}\n{{input}}",
            isBuiltIn: true
        ),
        QuickCommand(
            id: UUID(uuidString: "A1000001-0000-0000-0000-000000000005")!,
            trigger: "review",
            title: "Security & Bug Review",
            template: "Review the current changes or selection for bugs, race conditions, security flaws, and missing error handling:\n\n{{selection}}\n{{input}}",
            isBuiltIn: true
        )
    ]

    func expand(input: String, selection: String? = nil) -> String {
        let trimmedInput = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSel = selection?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var out = template
            .replacingOccurrences(of: "{{input}}", with: trimmedInput)
            .replacingOccurrences(of: "{{selection}}", with: trimmedSel)
        while out.contains("\n\n\n") {
            out = out.replacingOccurrences(of: "\n\n\n", with: "\n\n")
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct BlockNode: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var parentId: UUID?
    var position: CanvasPoint
    var isManuallyPositioned: Bool = false
    /// User-resized card width in world points (`nil` = default width).
    var customWidth: Double?
    /// User-resized card height (`nil` = auto-fit the full content; set ⇒ fixed height, body scrolls).
    var customHeight: Double?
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
    var codexTurnId: String?
    var reviewRun: ReviewRun?
    var reviewSourceId: UUID?
    var isImportedCodexHistory: Bool?
    var ownsSessionTip: Bool = false
    var sessionCwd: String?
    var tokenUsed: Int?
    var tokenLimit: Int?

    /// Optional provenance so Retrying focused or merged cards restores their full AI inputs.
    var focusedBlockIds: [UUID]? = nil
    var mergeSourceIds: [UUID]? = nil
    var mergeACPPrompt: String? = nil

    /// Archived response attempts + current active slot (nil = single unversioned response).
    var revisions: [BlockRevision]? = nil
    var activeRevisionIndex: Int? = nil

    /// V5 structured failure telemetry, checkpoint refs & isolated variant worktree metadata.
    var failureKind: FailureKind? = nil
    var failureResetAt: Date? = nil
    var servedModelId: String? = nil
    var autoIntent: AutoRouting.Intent? = nil
    var branchRouting: BranchRouting? = nil
    var autoSwitchedFrom: AgentProvider? = nil
    var failureLimitFamily: String? = nil
    var checkpointBeforeRef: String? = nil
    var checkpointAfterRef: String? = nil
    var worktreePath: String? = nil
    var worktreeBranch: String? = nil
    var variantGroupId: UUID? = nil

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
        case id, parentId, position, isManuallyPositioned, customWidth, customHeight, cardColor, agent, modelId, modelName, effortLevel
        case promptText, thinkingText, responseMarkdown, toolCalls, status, errorMessage
        case acpSessionId, codexTurnId, reviewRun, reviewSourceId, isImportedCodexHistory, ownsSessionTip, sessionCwd, tokenUsed, tokenLimit
        case focusedBlockIds, mergeSourceIds, mergeACPPrompt, revisions, activeRevisionIndex
        case failureKind, failureResetAt, servedModelId, checkpointBeforeRef, checkpointAfterRef, worktreePath, worktreeBranch, variantGroupId
        case autoIntent, branchRouting, autoSwitchedFrom, failureLimitFamily
        case createdAt, updatedAt
    }

    /// Tolerant decoder: any missing non-essential key falls back to its default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        parentId = try c.decodeIfPresent(UUID.self, forKey: .parentId)
        position = try c.decodeIfPresent(CanvasPoint.self, forKey: .position) ?? .zero
        isManuallyPositioned = try c.decodeIfPresent(Bool.self, forKey: .isManuallyPositioned) ?? false
        customWidth = (try? c.decodeIfPresent(Double.self, forKey: .customWidth)).flatMap { $0 }.flatMap { $0.isFinite ? $0 : nil }
        customHeight = (try? c.decodeIfPresent(Double.self, forKey: .customHeight)).flatMap { $0 }.flatMap { $0.isFinite ? $0 : nil }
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
        codexTurnId = try c.decodeIfPresent(String.self, forKey: .codexTurnId)
        reviewRun = try c.decodeIfPresent(ReviewRun.self, forKey: .reviewRun)
        reviewSourceId = try c.decodeIfPresent(UUID.self, forKey: .reviewSourceId)
        isImportedCodexHistory = try c.decodeIfPresent(Bool.self, forKey: .isImportedCodexHistory)
        ownsSessionTip = try c.decodeIfPresent(Bool.self, forKey: .ownsSessionTip) ?? false
        sessionCwd = try c.decodeIfPresent(String.self, forKey: .sessionCwd)
        tokenUsed = try c.decodeIfPresent(Int.self, forKey: .tokenUsed)
        tokenLimit = try c.decodeIfPresent(Int.self, forKey: .tokenLimit)
        focusedBlockIds = try c.decodeIfPresent([UUID].self, forKey: .focusedBlockIds)
        mergeSourceIds = try c.decodeIfPresent([UUID].self, forKey: .mergeSourceIds)
        mergeACPPrompt = try c.decodeIfPresent(String.self, forKey: .mergeACPPrompt)
        revisions = try c.decodeIfPresent([BlockRevision].self, forKey: .revisions)
        activeRevisionIndex = try c.decodeIfPresent(Int.self, forKey: .activeRevisionIndex)
        failureKind = (try? c.decodeIfPresent(FailureKind.self, forKey: .failureKind)).flatMap { $0 }
        failureResetAt = try? c.decodeIfPresent(Date.self, forKey: .failureResetAt)
        servedModelId = try? c.decodeIfPresent(String.self, forKey: .servedModelId)
        checkpointBeforeRef = try? c.decodeIfPresent(String.self, forKey: .checkpointBeforeRef)
        checkpointAfterRef = try? c.decodeIfPresent(String.self, forKey: .checkpointAfterRef)
        worktreePath = try? c.decodeIfPresent(String.self, forKey: .worktreePath)
        worktreeBranch = try? c.decodeIfPresent(String.self, forKey: .worktreeBranch)
        variantGroupId = try? c.decodeIfPresent(UUID.self, forKey: .variantGroupId)
        autoIntent = try? c.decodeIfPresent(AutoRouting.Intent.self, forKey: .autoIntent)
        branchRouting = try? c.decodeIfPresent(BranchRouting.self, forKey: .branchRouting)
        autoSwitchedFrom = try? c.decodeIfPresent(AgentProvider.self, forKey: .autoSwitchedFrom)
        failureLimitFamily = try? c.decodeIfPresent(String.self, forKey: .failureLimitFamily)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    var revisionCount: Int { max(1, revisions?.count ?? 0) }
    var currentRevisionIndex: Int {
        let n = revisionCount
        return min(max(0, activeRevisionIndex ?? (n - 1)), n - 1)
    }

    func makeRevisionSnapshot() -> BlockRevision {
        BlockRevision(
            id: UUID(),
            agent: agent,
            modelId: modelId,
            modelName: modelName,
            effortLevel: effortLevel,
            thinkingText: thinkingText,
            responseMarkdown: responseMarkdown,
            toolCalls: toolCalls,
            status: status,
            errorMessage: errorMessage,
            tokenUsed: tokenUsed,
            tokenLimit: tokenLimit,
            createdAt: updatedAt,
            codexThreadId: agent == .codex ? acpSessionId : nil,
            codexTurnId: codexTurnId
        )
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

    static let minScale: Double = 0.10
    static let maxScale: Double = 3.00
}

struct CanvasDocument: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var title: String = "Untitled Canvas"
    var workspacePath: String? = nil
    var extras: CanvasExtras?
    var codexSourceThreadId: String?
    var codexWorkspaceWrite: Bool?
    var permissionPolicy: PermissionPolicy = .default
    var defaultAgent: AgentProvider = .antigravity
    var viewport: ViewportState = ViewportState()
    var blocks: [BlockNode] = []
    var connectors: [CanvasConnector] = []
    var isPinned: Bool = false
    var isArchived: Bool = false
    var contextScope: CanvasContextScope = .fullCanvas
    var dataItems: [CanvasDataItem] = []
    /// Optional persisted warm-session context fingerprints (keyed by ACP sessionId).
    var sessionSnapshots: [String: SessionContextSnapshot]? = nil
    /// Opt-in project knowledge items (repo rules, skills, or learned lessons) enabled for this canvas.
    var enabledKnowledgeIds: [String] = []
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    init(id: UUID = UUID(), title: String = "Untitled Canvas", defaultAgent: AgentProvider = .antigravity, permissionPolicy: PermissionPolicy = .default) {
        self.id = id
        self.title = title
        self.defaultAgent = defaultAgent
        self.permissionPolicy = permissionPolicy
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, workspacePath, extras, codexSourceThreadId, codexWorkspaceWrite, permissionPolicy, defaultAgent, viewport, blocks, connectors
        case isPinned, isArchived, contextScope, dataItems, sessionSnapshots, enabledKnowledgeIds, createdAt, updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Untitled Canvas"
        workspacePath = try c.decodeIfPresent(String.self, forKey: .workspacePath)
        extras = try c.decodeIfPresent(CanvasExtras.self, forKey: .extras)
        codexSourceThreadId = try c.decodeIfPresent(String.self, forKey: .codexSourceThreadId)
        codexWorkspaceWrite = try c.decodeIfPresent(Bool.self, forKey: .codexWorkspaceWrite)
        permissionPolicy = try c.decodeIfPresent(PermissionPolicy.self, forKey: .permissionPolicy) ?? .ask
        defaultAgent = try c.decodeIfPresent(AgentProvider.self, forKey: .defaultAgent) ?? .antigravity
        viewport = try c.decodeIfPresent(ViewportState.self, forKey: .viewport) ?? ViewportState()
        blocks = try c.decodeIfPresent([BlockNode].self, forKey: .blocks) ?? []
        connectors = (try? c.decodeIfPresent([CanvasConnector].self, forKey: .connectors)).flatMap { $0 } ?? []
        isPinned = (try? c.decodeIfPresent(Bool.self, forKey: .isPinned)).flatMap { $0 } ?? false
        isArchived = (try? c.decodeIfPresent(Bool.self, forKey: .isArchived)).flatMap { $0 } ?? false
        contextScope = (try? c.decodeIfPresent(CanvasContextScope.self, forKey: .contextScope)).flatMap { $0 } ?? .fullCanvas
        dataItems = (try? c.decodeIfPresent([CanvasDataItem].self, forKey: .dataItems)).flatMap { $0 } ?? []
        sessionSnapshots = (try? c.decodeIfPresent([String: SessionContextSnapshot].self, forKey: .sessionSnapshots)).flatMap { $0 }
        enabledKnowledgeIds = (try? c.decodeIfPresent([String].self, forKey: .enabledKnowledgeIds)).flatMap { $0 } ?? []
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
                      blockCount: blocks.count, isPinned: isPinned, isArchived: isArchived, dataCount: dataItems.count)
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
    var isPinned: Bool = false
    var isArchived: Bool = false
    var dataCount: Int = 0

    init(id: UUID, title: String, workspacePath: String?, permissionPolicy: PermissionPolicy, defaultAgent: AgentProvider,
         createdAt: Date, updatedAt: Date, blockCount: Int, isPinned: Bool = false, isArchived: Bool = false, dataCount: Int = 0) {
        self.id = id
        self.title = title
        self.workspacePath = workspacePath
        self.permissionPolicy = permissionPolicy
        self.defaultAgent = defaultAgent
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.blockCount = blockCount
        self.isPinned = isPinned
        self.isArchived = isArchived
        self.dataCount = dataCount
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, workspacePath, permissionPolicy, defaultAgent, createdAt, updatedAt, blockCount
        case isPinned, isArchived, dataCount
    }

    /// Tolerant decoder so an `index.json` from an older build loads cleanly.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Untitled Canvas"
        workspacePath = try c.decodeIfPresent(String.self, forKey: .workspacePath)
        permissionPolicy = (try? c.decodeIfPresent(PermissionPolicy.self, forKey: .permissionPolicy)).flatMap { $0 } ?? .ask
        defaultAgent = (try? c.decodeIfPresent(AgentProvider.self, forKey: .defaultAgent)).flatMap { $0 } ?? .antigravity
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        blockCount = try c.decodeIfPresent(Int.self, forKey: .blockCount) ?? 0
        isPinned = (try? c.decodeIfPresent(Bool.self, forKey: .isPinned)).flatMap { $0 } ?? false
        isArchived = (try? c.decodeIfPresent(Bool.self, forKey: .isArchived)).flatMap { $0 } ?? false
        dataCount = (try? c.decodeIfPresent(Int.self, forKey: .dataCount)).flatMap { $0 } ?? 0
    }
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
    var defaultPermissionPolicy: PermissionPolicy = .default
    var useSystemFont: Bool = false
    var defaultModels: [String: String] = [:]   // provider rawValue → config value
    var defaultEfforts: [String: String] = [:]  // provider rawValue → config value
    var comparison: AgentComparison?
    var autoQuotaReset: [String: Date]?
    var binaryOverrides: [String: String] = [:] // provider rawValue → absolute path
    var sendWithCommandReturn: Bool = false     // false: Return sends, ⇧Return newline
    var sidebarVisible: Bool = true
    /// Right auxiliary hub (Chat · Terminal · Data · Split Canvas).
    var rightPaneVisible: Bool = false
    var rightPaneWidth: Double = 420
    /// Last opened right-pane tool: "hub", "chat", "terminal", "data".
    var rightPaneLastTool: String = "hub"
    var chatDockMode: ChatDockMode = .bottomPill
    /// Auto-sleep idle ACP worker processes after N minutes (0 = never).
    var idleAgentSleepMinutes: Int = 15
    /// Seconds of silence before a streaming turn shows a non-destructive stall warning (0 = disabled).
    var streamStallTimeoutSeconds: Int = 45
    var showPerformanceHUD: Bool = false
    /// V5 notifications, keep-awake, worktree isolation & reusable quick commands.
    var notificationsEnabled: Bool = true
    var notificationSoundEnabled: Bool = true
    var keepAwakeWhileStreaming: Bool = true
    var isolateAskBothWorktrees: Bool = true
    var quickCommands: [QuickCommand] = QuickCommand.builtIns
    var lastCanvasId: UUID?

    static let rightPaneMinWidth: Double = 320
    static let rightPaneMaxWidth: Double = 820
    static let rightPaneDefaultWidth: Double = 420

    // V1 names, kept so older call sites and preference files keep working.
    static var terminalMinWidth: Double { rightPaneMinWidth }
    static var terminalMaxWidth: Double { rightPaneMaxWidth }
    var terminalVisible: Bool {
        get { rightPaneVisible }
        set { rightPaneVisible = newValue }
    }
    var terminalWidth: Double {
        get { rightPaneWidth }
        set { rightPaneWidth = clamp(newValue.isFinite ? newValue : Self.rightPaneDefaultWidth, Self.rightPaneMinWidth, Self.rightPaneMaxWidth) }
    }

    init() {}

    private enum CodingKeys: String, CodingKey {
        case appearance, defaultAgent, defaultPermissionPolicy, useSystemFont, defaultModels, defaultEfforts, binaryOverrides, comparison
        case sendWithCommandReturn, sidebarVisible, rightPaneVisible, rightPaneWidth, rightPaneLastTool, chatDockMode
        case idleAgentSleepMinutes, streamStallTimeoutSeconds, showPerformanceHUD, autoQuotaReset
        case notificationsEnabled, notificationSoundEnabled, keepAwakeWhileStreaming, isolateAskBothWorktrees, quickCommands
        case terminalVisible, terminalWidth, lastCanvasId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        appearance = try c.decodeIfPresent(AppearanceMode.self, forKey: .appearance) ?? .system
        defaultAgent = try c.decodeIfPresent(AgentProvider.self, forKey: .defaultAgent) ?? .antigravity
        defaultPermissionPolicy = (try? c.decodeIfPresent(PermissionPolicy.self, forKey: .defaultPermissionPolicy)).flatMap { $0 } ?? .default
        useSystemFont = (try? c.decodeIfPresent(Bool.self, forKey: .useSystemFont)).flatMap { $0 } ?? false
        defaultModels = try c.decodeIfPresent([String: String].self, forKey: .defaultModels) ?? [:]
        defaultEfforts = try c.decodeIfPresent([String: String].self, forKey: .defaultEfforts) ?? [:]
        comparison = try c.decodeIfPresent(AgentComparison.self, forKey: .comparison)
        autoQuotaReset = try? c.decodeIfPresent([String: Date].self, forKey: .autoQuotaReset)
        binaryOverrides = try c.decodeIfPresent([String: String].self, forKey: .binaryOverrides) ?? [:]
        sendWithCommandReturn = try c.decodeIfPresent(Bool.self, forKey: .sendWithCommandReturn) ?? false
        sidebarVisible = try c.decodeIfPresent(Bool.self, forKey: .sidebarVisible) ?? true
        // V2 keys first, then the V1 terminal keys as a migration fallback.
        let legacyVisible = (try? c.decodeIfPresent(Bool.self, forKey: .terminalVisible)).flatMap { $0 }
        rightPaneVisible = (try? c.decodeIfPresent(Bool.self, forKey: .rightPaneVisible)).flatMap { $0 } ?? legacyVisible ?? false
        let legacyWidth = (try? c.decodeIfPresent(Double.self, forKey: .terminalWidth)).flatMap { $0 }
        let w = (try? c.decodeIfPresent(Double.self, forKey: .rightPaneWidth)).flatMap { $0 } ?? legacyWidth ?? Self.rightPaneDefaultWidth
        rightPaneWidth = clamp(w.isFinite ? w : Self.rightPaneDefaultWidth, Self.rightPaneMinWidth, Self.rightPaneMaxWidth)
        let tool = (try? c.decodeIfPresent(String.self, forKey: .rightPaneLastTool)).flatMap { $0 }
        rightPaneLastTool = tool ?? (legacyVisible == true ? "terminal" : "hub")
        chatDockMode = (try? c.decodeIfPresent(ChatDockMode.self, forKey: .chatDockMode)).flatMap { $0 } ?? .bottomPill
        let sleepMins = (try? c.decodeIfPresent(Int.self, forKey: .idleAgentSleepMinutes)).flatMap { $0 } ?? 15
        idleAgentSleepMinutes = max(0, sleepMins)
        let stallSecs = (try? c.decodeIfPresent(Int.self, forKey: .streamStallTimeoutSeconds)).flatMap { $0 } ?? 45
        streamStallTimeoutSeconds = max(0, stallSecs)
        showPerformanceHUD = (try? c.decodeIfPresent(Bool.self, forKey: .showPerformanceHUD)).flatMap { $0 } ?? false
        notificationsEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .notificationsEnabled)).flatMap { $0 } ?? true
        notificationSoundEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .notificationSoundEnabled)).flatMap { $0 } ?? true
        keepAwakeWhileStreaming = (try? c.decodeIfPresent(Bool.self, forKey: .keepAwakeWhileStreaming)).flatMap { $0 } ?? true
        isolateAskBothWorktrees = (try? c.decodeIfPresent(Bool.self, forKey: .isolateAskBothWorktrees)).flatMap { $0 } ?? true
        quickCommands = (try? c.decodeIfPresent([QuickCommand].self, forKey: .quickCommands)).flatMap { $0 } ?? QuickCommand.builtIns
        lastCanvasId = try c.decodeIfPresent(UUID.self, forKey: .lastCanvasId)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(appearance, forKey: .appearance)
        try c.encode(defaultAgent, forKey: .defaultAgent)
        try c.encode(defaultPermissionPolicy, forKey: .defaultPermissionPolicy)
        try c.encode(useSystemFont, forKey: .useSystemFont)
        try c.encode(defaultModels, forKey: .defaultModels)
        try c.encode(defaultEfforts, forKey: .defaultEfforts)
        try c.encode(binaryOverrides, forKey: .binaryOverrides)
        try c.encodeIfPresent(comparison, forKey: .comparison)
        try c.encodeIfPresent(autoQuotaReset, forKey: .autoQuotaReset)
        try c.encode(sendWithCommandReturn, forKey: .sendWithCommandReturn)
        try c.encode(sidebarVisible, forKey: .sidebarVisible)
        try c.encode(rightPaneVisible, forKey: .rightPaneVisible)
        try c.encode(rightPaneWidth, forKey: .rightPaneWidth)
        try c.encode(rightPaneLastTool, forKey: .rightPaneLastTool)
        try c.encode(chatDockMode, forKey: .chatDockMode)
        try c.encode(idleAgentSleepMinutes, forKey: .idleAgentSleepMinutes)
        try c.encode(streamStallTimeoutSeconds, forKey: .streamStallTimeoutSeconds)
        try c.encode(showPerformanceHUD, forKey: .showPerformanceHUD)
        try c.encodeIfPresent(lastCanvasId, forKey: .lastCanvasId)
    }

    func binaryOverride(for p: AgentProvider) -> String? {
        guard let v = binaryOverrides[p.rawValue]?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { return nil }
        return v
    }
}
