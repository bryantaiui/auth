import Foundation

extension WorkspaceController {
    /// Non-destructive kinds that may be auto-approved even when the agent reports no locations.
    nonisolated static let autoApprovableWithoutLocations: Set<String> = ["read", "edit", "search", "think"]
    /// Safe read-only kinds auto-approved under `.default`.
    nonisolated static let safeReadOnlyKinds: Set<String> = ["read", "search", "think", "fetch"]

    func handlePermissionRequest(_ incoming: PendingPermissionRequest) {
        var req = incoming
        guard let owner = sessionOwners[req.sessionId], let doc = documents[owner.canvas] else {
            agents.respondPermission(req, optionId: nil) // no live turn owns this session
            return
        }
        req.canvasId = owner.canvas
        req.blockId = owner.block
        streamingStore.buffer(for: owner.block)?.hasTurnActivity = true
        streamingStore.buffer(for: owner.block)?.hasNonMessageActivity = true
        streamingStore.touchActivity(for: owner.block)

        // Make sure the tool card exists so the banner and audit pill have a home.
        if let tcId = req.toolCallId {
            mutateBlock(owner.canvas, owner.block) { b in
                if !b.toolCalls.contains(where: { $0.id == tcId }) {
                    b.toolCalls.append(ToolCallRecord(id: tcId, title: req.title, kind: req.kind, status: "pending",
                                                      locations: req.locations))
                }
            }
        }

        if req.provider != .codex, Self.shouldAutoApprove(
            policy: doc.permissionPolicy,
            kind: req.kind,
            locations: req.locations,
            workspace: doc.workspacePath,
            isUserQuestion: req.isUserQuestion,
            hasUnverifiablePaths: req.hasUnverifiablePaths
        ) {
            let preferred: PermissionOptionInfo? = {
                if doc.permissionPolicy == .turbo {
                    return req.options.first(where: { $0.kind == "allow_always" })
                        ?? req.options.first(where: { $0.kind == "allow_once" })
                        ?? req.options.first(where: { $0.isAllow })
                }
                return req.options.first(where: { $0.kind == "allow_once" }) ?? req.options.first(where: { $0.isAllow })
            }()
            if let option = preferred {
                agents.respondPermission(req, optionId: option.optionId)
                if let tcId = req.toolCallId {
                    mutateBlock(owner.canvas, owner.block) { b in
                        if let i = b.toolCalls.firstIndex(where: { $0.id == tcId }) { b.toolCalls[i].autoApproved = true }
                    }
                }
                return
            }
        }

        pendingPermissions.append(req)
        mutateBlock(owner.canvas, owner.block) { if $0.status == .streaming { $0.status = .awaitingPermission } }
        attentionManager.notifyPermissionRequested(
            canvasId: owner.canvas,
            currentlyViewingCanvasId: focusedSession?.activeCanvasId,
            notificationsEnabled: preferences.notificationsEnabled,
            soundEnabled: preferences.notificationSoundEnabled
        )
        updateAttentionTracking()
    }

    /// User picked an option (or `nil` = cancel) on a permission banner.
    func resolvePermission(_ reqId: UUID, optionId: String?) {
        guard let i = pendingPermissions.firstIndex(where: { $0.id == reqId }) else { return }
        let req = pendingPermissions.remove(at: i)
        if let bid = req.blockId { streamingStore.touchActivity(for: bid) }
        agents.respondPermission(req, optionId: optionId)
        restoreStreamingStatus(for: req)
        updateAttentionTracking()
    }

    /// Responds `cancelled` to (and removes) every pending request matching `predicate`.
    func cancelPermissions(where predicate: (PendingPermissionRequest) -> Bool) {
        let matching = pendingPermissions.filter(predicate)
        guard !matching.isEmpty else { return }
        pendingPermissions.removeAll(where: predicate)
        for req in matching {
            agents.respondPermission(req, optionId: nil)
            restoreStreamingStatus(for: req)
        }
        updateAttentionTracking()
    }

    func clearResolvedCodexRequest(threadId: String, rpcId: JSONValue) {
        guard let index = pendingPermissions.firstIndex(where: {
            $0.provider == .codex && $0.sessionId == threadId && $0.rpcId == rpcId
        }) else { return }
        let request = pendingPermissions.remove(at: index)
        restoreStreamingStatus(for: request)
        updateAttentionTracking()
    }

    private func restoreStreamingStatus(for req: PendingPermissionRequest) {
        guard let c = req.canvasId, let b = req.blockId else { return }
        let stillWaiting = pendingPermissions.contains { $0.blockId == b }
        if !stillWaiting {
            mutateBlock(c, b, touch: false) { if $0.status == .awaitingPermission { $0.status = .streaming } }
        }
    }

    func permissions(for blockId: UUID) -> [PendingPermissionRequest] {
        pendingPermissions.filter { $0.blockId == blockId }
    }

    func permissions(forCanvas canvasId: UUID?) -> [PendingPermissionRequest] {
        guard let canvasId else { return [] }
        return pendingPermissions.filter { $0.canvasId == canvasId }
    }

    /// Evaluates Auth's 4-mode local permission policy (`requestReview`, `default`, `auto`, `turbo`).
    nonisolated static func shouldAutoApprove(
        policy: PermissionPolicy,
        kind: String?,
        locations: [String],
        workspace: String?,
        isUserQuestion: Bool = false,
        hasUnverifiablePaths: Bool = false
    ) -> Bool {
        // Clarifying user questions (`interaction_*`) must never be auto-approved, even in Turbo.
        if isUserQuestion { return false }
        switch policy {
        case .requestReview:
            return false
        case .default:
            if hasUnverifiablePaths { return false }
            guard let kind, safeReadOnlyKinds.contains(kind) else { return false }
            if locations.isEmpty { return true }
            if let workspace {
                let root = canonicalPath(workspace, relativeTo: nil)
                return locations.allSatisfy { isInside(canonicalPath($0, relativeTo: workspace), root: root) }
            }
            return false
        case .auto:
            if hasUnverifiablePaths { return false }
            if let workspace {
                return shouldAutoApprove(kind: kind, locations: locations, workspace: workspace)
            }
            guard let kind, safeReadOnlyKinds.contains(kind), locations.isEmpty else { return false }
            return true
        case .turbo:
            return true
        }
    }

    /// Auto-approve only when every touched path is inside the workspace and nothing is a delete.
    nonisolated static func shouldAutoApprove(kind: String?, locations: [String], workspace: String) -> Bool {
        if kind == "delete" { return false }
        if locations.isEmpty { return kind.map(autoApprovableWithoutLocations.contains) ?? false }
        let root = canonicalPath(workspace, relativeTo: nil)
        return locations.allSatisfy { isInside(canonicalPath($0, relativeTo: workspace), root: root) }
    }

    nonisolated static func isInside(_ path: String, root: String) -> Bool {
        let r = root.hasSuffix("/") ? root : root + "/"
        return path == root || path.hasPrefix(r)
    }

    /// Absolute, `..`-free, symlink-resolved path. Missing tails are resolved through their deepest
    /// existing ancestor so `/tmp/x/new.txt` and `/private/tmp/x/new.txt` compare equal.
    nonisolated static func canonicalPath(_ raw: String, relativeTo base: String?) -> String {
        var path = (raw as NSString).expandingTildeInPath
        if path.hasPrefix("file://"), let u = URL(string: path) { path = u.path }
        if !path.hasPrefix("/") {
            path = ((base ?? FileManager.default.currentDirectoryPath) as NSString).appendingPathComponent(path)
        }
        let standardized = URL(fileURLWithPath: path).standardizedFileURL
        var existing = standardized
        var tail: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" {
            tail.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        var resolved = existing.resolvingSymlinksInPath()
        for component in tail { resolved.appendPathComponent(component) }
        return resolved.standardizedFileURL.path
    }
}
