import Foundation

/// Immutable value-type snapshot of a canvas's cards and visual connectors.
struct CanvasSnapshot: Equatable, Sendable {
    var label: String
    var blocks: [BlockNode]
    var connectors: [CanvasConnector]
}

/// Bounded per-canvas multi-step Undo/Redo stack (`maxDepth = 50`).
/// Because `BlockNode` strings use Swift copy-on-write, 50 snapshots of a typical canvas occupy
/// negligible memory while supporting instant undo of deletes, moves, merges, resizes, colors, and arrows.
@MainActor
final class CanvasUndoStack {
    static let maxDepth = 50

    private(set) var undoStack: [CanvasSnapshot] = []
    private(set) var redoStack: [CanvasSnapshot] = []

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var undoLabel: String? { undoStack.last?.label }
    var redoLabel: String? { redoStack.last?.label }

    func record(_ snapshot: CanvasSnapshot) {
        undoStack.append(snapshot)
        if undoStack.count > Self.maxDepth {
            undoStack.removeFirst(undoStack.count - Self.maxDepth)
        }
        redoStack.removeAll()
    }

    func undo(current: CanvasSnapshot) -> CanvasSnapshot? {
        guard let target = undoStack.popLast() else { return nil }
        redoStack.append(CanvasSnapshot(label: target.label, blocks: current.blocks, connectors: current.connectors))
        if redoStack.count > Self.maxDepth {
            redoStack.removeFirst(redoStack.count - Self.maxDepth)
        }
        return target
    }

    func redo(current: CanvasSnapshot) -> CanvasSnapshot? {
        guard let target = redoStack.popLast() else { return nil }
        undoStack.append(CanvasSnapshot(label: target.label, blocks: current.blocks, connectors: current.connectors))
        if undoStack.count > Self.maxDepth {
            undoStack.removeFirst(undoStack.count - Self.maxDepth)
        }
        return target
    }
}
