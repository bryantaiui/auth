import Foundation

/// Per-card observable live buffer so 20Hz token deltas only re-render the actively streaming
/// card/page/message instead of invalidating the entire `WorkspaceController.documents` graph.
@MainActor
final class StreamingBlockBuffer: ObservableObject {
    let blockId: UUID
    let canvasId: UUID

    @Published var responseMarkdown: String
    @Published var thinkingText: String
    @Published var isStalled: Bool = false
    @Published var stalledSeconds: Int = 0

    var hasTurnActivity = false
    var hasNonMessageActivity = false
    var lastActivityAt: Date = Date()
    var lastCheckpointAt: Date = Date()

    init(blockId: UUID, canvasId: UUID, responseMarkdown: String = "", thinkingText: String = "") {
        self.blockId = blockId
        self.canvasId = canvasId
        self.responseMarkdown = responseMarkdown
        self.thinkingText = thinkingText
    }
}

/// Manages active `StreamingBlockBuffer`s, coalesces 20Hz deltas, checkpoints into `CanvasDocument`
/// periodically, and evaluates per-turn inactivity stalls without affecting healthy tool turns.
@MainActor
final class StreamingStore {
    private var buffers: [UUID: StreamingBlockBuffer] = [:]
    private var pendingDeltas: [UUID: (canvasId: UUID, response: String, thinking: String)] = [:]
    private var flushScheduled = false

    /// Called every ~5s per streaming block so persistence / context stay warm without per-token re-renders.
    var onPeriodicCheckpoint: ((UUID, UUID, String, String) -> Void)?

    var hasActiveStreams: Bool { !buffers.isEmpty }
    var activeBlockIds: [UUID] { Array(buffers.keys) }
    var activeCanvasIds: Set<UUID> { Set(buffers.values.map(\.canvasId)) }

    func buffer(for blockId: UUID) -> StreamingBlockBuffer? {
        buffers[blockId]
    }

    @discardableResult
    func begin(blockId: UUID, canvasId: UUID, initialResponse: String = "", initialThinking: String = "") -> StreamingBlockBuffer {
        pendingDeltas[blockId] = nil
        let buf = StreamingBlockBuffer(
            blockId: blockId,
            canvasId: canvasId,
            responseMarkdown: initialResponse,
            thinkingText: initialThinking
        )
        buffers[blockId] = buf
        return buf
    }

    func append(blockId: UUID, canvasId: UUID, response: String = "", thinking: String = "") {
        guard !response.isEmpty || !thinking.isEmpty else { return }
        if buffers[blockId] == nil {
            _ = begin(blockId: blockId, canvasId: canvasId)
        }
        var entry = pendingDeltas[blockId] ?? (canvasId, "", "")
        entry.response += response
        entry.thinking += thinking
        pendingDeltas[blockId] = entry

        guard !flushScheduled else { return }
        flushScheduled = true
        let buf = buffers[blockId]
        let totalBytes = (buf?.responseMarkdown.utf8.count ?? 0) + (buf?.thinkingText.utf8.count ?? 0)
        let interval: TimeInterval = totalBytes >= 6144 ? 0.10 : 0.05
        DispatchQueue.main.asyncAfter(deadline: .now() + interval) { [weak self] in
            MainActor.assumeIsolated { self?.flushPending() }
        }
    }

    func touchActivity(for blockId: UUID) {
        guard let buf = buffers[blockId] else { return }
        buf.lastActivityAt = Date()
        if buf.isStalled {
            buf.isStalled = false
            buf.stalledSeconds = 0
        }
    }

    func flushPending(for blockId: UUID? = nil) {
        if blockId == nil { flushScheduled = false }
        let keys: [UUID]
        if let blockId {
            guard pendingDeltas[blockId] != nil else { return }
            keys = [blockId]
        } else {
            guard !pendingDeltas.isEmpty else { return }
            keys = Array(pendingDeltas.keys)
        }

        let now = Date()
        for id in keys {
            guard let delta = pendingDeltas.removeValue(forKey: id) else { continue }
            let buf = buffers[id] ?? begin(blockId: id, canvasId: delta.canvasId)
            if !delta.response.isEmpty { buf.responseMarkdown += delta.response }
            if !delta.thinking.isEmpty { buf.thinkingText += delta.thinking }
            buf.lastActivityAt = now
            if buf.isStalled {
                buf.isStalled = false
                buf.stalledSeconds = 0
            }
            if now.timeIntervalSince(buf.lastCheckpointAt) >= 5.0 {
                buf.lastCheckpointAt = now
                onPeriodicCheckpoint?(buf.canvasId, buf.blockId, buf.responseMarkdown, buf.thinkingText)
            }
        }
    }

    func snapshot(for blockId: UUID) -> (canvasId: UUID, response: String, thinking: String)? {
        flushPending(for: blockId)
        guard let buf = buffers[blockId] else { return nil }
        return (buf.canvasId, buf.responseMarkdown, buf.thinkingText)
    }

    func finishAndRemove(for blockId: UUID) -> (canvasId: UUID, response: String, thinking: String)? {
        flushPending(for: blockId)
        pendingDeltas[blockId] = nil
        guard let buf = buffers.removeValue(forKey: blockId) else { return nil }
        return (buf.canvasId, buf.responseMarkdown, buf.thinkingText)
    }

    func drop(blockId: UUID) {
        pendingDeltas[blockId] = nil
        buffers.removeValue(forKey: blockId)
    }

    func evaluateStalls(now: Date = Date(), thresholdSeconds: Int, awaitingPermissionIds: Set<UUID>) {
        guard thresholdSeconds > 0 else {
            for buf in buffers.values where buf.isStalled {
                buf.isStalled = false
                buf.stalledSeconds = 0
            }
            return
        }
        let threshold = TimeInterval(thresholdSeconds)
        for (id, buf) in buffers {
            if awaitingPermissionIds.contains(id) {
                buf.lastActivityAt = now
                if buf.isStalled {
                    buf.isStalled = false
                    buf.stalledSeconds = 0
                }
                continue
            }
            let elapsed = now.timeIntervalSince(buf.lastActivityAt)
            if elapsed >= threshold {
                let secs = Int(elapsed.rounded(.down))
                if !buf.isStalled || abs(buf.stalledSeconds - secs) >= 3 {
                    buf.isStalled = true
                    buf.stalledSeconds = secs
                }
            } else if buf.isStalled {
                buf.isStalled = false
                buf.stalledSeconds = 0
            }
        }
    }
}
