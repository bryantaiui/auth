import AppKit
import Foundation
import SwiftUI

enum CanvasAttentionState: Int, Comparable, Equatable, Sendable {
    case idle = 0
    case doneUnread = 1
    case working = 2
    case blocked = 3

    static func < (lhs: CanvasAttentionState, rhs: CanvasAttentionState) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var badgeColor: Color {
        switch self {
        case .blocked: return Theme.warning
        case .working: return Theme.textPrimary
        case .doneUnread: return Theme.success
        case .idle: return .clear
        }
    }

    var label: String {
        switch self {
        case .blocked: return "Needs Permission"
        case .working: return "Running"
        case .doneUnread: return "Unread Result"
        case .idle: return "Idle"
        }
    }
}

/// Prevents macOS idle sleep while an agent is actively running, releasing cleanly when idle or disabled.
@MainActor
final class KeepAwakeController {
    private var token: NSObjectProtocol?
    private(set) var isActive: Bool = false

    func update(streamingCount: Int, enabled: Bool) {
        let shouldHold = enabled && streamingCount > 0
        if shouldHold && token == nil {
            token = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled, .automaticTerminationDisabled],
                reason: "Auth AI agent turn active"
            )
            isActive = true
        } else if !shouldHold, let existing = token {
            ProcessInfo.processInfo.endActivity(existing)
            token = nil
            isActive = false
        }
    }

    func release() {
        if let existing = token {
            ProcessInfo.processInfo.endActivity(existing)
            token = nil
        }
        isActive = false
    }
}

@MainActor
final class AttentionManager: ObservableObject {
    @Published private(set) var unreadCompletedCanvasIds: Set<UUID> = []
    @Published private(set) var unreadBlockIdsByCanvas: [UUID: Set<UUID>] = [:]
    @Published private(set) var keepAwakeActive: Bool = false

    private let keepAwake = KeepAwakeController()

    func attentionState(
        for canvasId: UUID,
        isStreaming: Bool,
        hasPendingPermission: Bool
    ) -> CanvasAttentionState {
        if hasPendingPermission { return .blocked }
        if isStreaming { return .working }
        if unreadCompletedCanvasIds.contains(canvasId) { return .doneUnread }
        return .idle
    }

    func updateStreamingCount(_ count: Int, keepAwakeEnabled: Bool, blockedCount: Int) {
        keepAwake.update(streamingCount: count, enabled: keepAwakeEnabled)
        keepAwakeActive = keepAwake.isActive
        let attentionTotal = blockedCount + unreadCompletedCanvasIds.count
        NSApp?.dockTile.badgeLabel = attentionTotal > 0 ? "\(attentionTotal)" : nil
    }

    func notifyPermissionRequested(
        canvasId: UUID,
        currentlyViewingCanvasId: UUID?,
        notificationsEnabled: Bool,
        soundEnabled: Bool
    ) {
        let appFocused = NSApp?.isActive ?? false
        let viewingSameCanvas = appFocused && currentlyViewingCanvasId == canvasId
        guard !viewingSameCanvas else { return }
        if notificationsEnabled {
            NSApp?.requestUserAttention(.informationalRequest)
        }
        if soundEnabled && notificationsEnabled {
            NSSound(named: "Tink")?.play()
        }
    }

    func notifyBlockFinished(
        canvasId: UUID,
        blockId: UUID,
        status: BlockStatus,
        currentlyViewingCanvasId: UUID?,
        notificationsEnabled: Bool,
        soundEnabled: Bool
    ) {
        guard status == .completed || status == .error else { return }
        let appFocused = NSApp?.isActive ?? false
        let viewingSameCanvas = appFocused && currentlyViewingCanvasId == canvasId
        if !viewingSameCanvas {
            unreadCompletedCanvasIds.insert(canvasId)
            unreadBlockIdsByCanvas[canvasId, default: []].insert(blockId)
            if notificationsEnabled {
                NSApp?.requestUserAttention(.informationalRequest)
                if soundEnabled {
                    NSSound(named: status == .completed ? "Glass" : "Basso")?.play()
                }
            }
        }
    }

    func markCanvasViewed(_ canvasId: UUID) {
        unreadCompletedCanvasIds.remove(canvasId)
        unreadBlockIdsByCanvas.removeValue(forKey: canvasId)
    }

    /// Returns the next canvas (in priority order: Blocked -> Done Unread -> Working) that needs attention.
    func nextAttentionCanvasId(
        orderedCanvasIds: [UUID],
        streamingCanvasIds: Set<UUID>,
        blockedCanvasIds: Set<UUID>,
        currentCanvasId: UUID?
    ) -> UUID? {
        let candidates = orderedCanvasIds.filter { id in
            blockedCanvasIds.contains(id) || unreadCompletedCanvasIds.contains(id) || streamingCanvasIds.contains(id)
        }
        guard !candidates.isEmpty else { return nil }
        let sorted = candidates.sorted { a, b in
            let sa = attentionState(for: a, isStreaming: streamingCanvasIds.contains(a), hasPendingPermission: blockedCanvasIds.contains(a))
            let sb = attentionState(for: b, isStreaming: streamingCanvasIds.contains(b), hasPendingPermission: blockedCanvasIds.contains(b))
            return sa > sb
        }
        if let current = currentCanvasId, sorted.first == current, sorted.count > 1 {
            return sorted[1]
        }
        return sorted.first
    }

    func shutdown() {
        keepAwake.release()
        keepAwakeActive = false
        NSApp?.dockTile.badgeLabel = nil
    }
}
