import Foundation

/// State for one app-server turn. The request reply acknowledges submission, while
/// turn/completed is the terminal event.
@MainActor
final class CodexTurn {
    var id: String?
    var interruptRequested = false
    var messageItems: Set<String> = []
    var continuation: CheckedContinuation<String, Error>?
}

enum CodexProtocol {
    static let initialize: JSONValue = [
        "clientInfo": ["name": "auth", "title": "Auth", "version": "0.1.0"]
    ]

    static func catalog(_ models: [JSONValue]) -> AgentCatalog {
        var catalog = AgentCatalog()
        let choices: [AgentConfigChoice] = models.compactMap { model in
            guard let id = model["model"]?.string ?? model["id"]?.string else { return nil }
            return AgentConfigChoice(value: id, name: model["displayName"]?.string ?? id,
                                     description: model["description"]?.string)
        }
        let preferred = models.first { $0["isDefault"]?.bool == true } ?? models.first
        catalog.configOptions = [
            AgentConfigOption(id: "model", name: "Model", category: "model",
                              currentValue: preferred?["model"]?.string ?? preferred?["id"]?.string,
                              options: choices)
        ]
        var perModel: [String: [AgentConfigChoice]] = [:]
        for model in models {
            guard let id = model["model"]?.string ?? model["id"]?.string else { continue }
            let levels: [AgentConfigChoice] = (model["supportedReasoningEfforts"]?.array ?? []).compactMap {
                guard let effort = $0["reasoningEffort"]?.string else { return nil }
                return AgentConfigChoice(value: effort, name: effort.capitalized, description: $0["description"]?.string)
            }
            perModel[id] = levels
        }
        catalog.effortsByModel = perModel
        return catalog
    }

    static func textInput(_ text: String) -> JSONValue {
        [["type": "text", "text": .string(text), "textElements": []]]
    }

    static func workspace(_ path: String) -> URL {
        URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
    }

    static func threadParameters(cwd: String) -> [String: JSONValue] {
        ["cwd": .string(cwd), "sandbox": "read-only", "approvalPolicy": "never"]
    }

    static func turnParameters(threadId: String, cwd: String, text: String, model: String?,
                               effort: String?, allowWrites: Bool) -> JSONValue {
        var parameters: [String: JSONValue] = [
            "threadId": .string(threadId), "input": textInput(text), "cwd": .string(cwd),
            "approvalPolicy": allowWrites ? "on-request" : "never",
            "sandboxPolicy": allowWrites
                ? ["type": "workspaceWrite", "writableRoots": [.string(cwd)], "networkAccess": false]
                : ["type": "readOnly"]
        ]
        if let model, model != "default", !model.isEmpty { parameters["model"] = .string(model) }
        if let effort, effort != "default", !effort.isEmpty { parameters["effort"] = .string(effort) }
        return .object(parameters)
    }

    static func toolUpdate(_ item: JSONValue, completed: Bool) -> JSONValue? {
        guard let id = item["id"]?.string, let type = item["type"]?.string else { return nil }
        let title: String
        let kind: String
        switch type {
        case "commandExecution": title = item["command"]?.string ?? "Command"; kind = "execute"
        case "fileChange": title = "File changes"; kind = "edit"
        case "mcpToolCall", "dynamicToolCall":
            title = item["tool"]?.string ?? "Tool call"; kind = "other"
        case "webSearch": title = item["query"]?.string ?? "Web search"; kind = "search"
        default: return nil
        }
        let failed = ["failed", "declined"].contains(item["status"]?.string)
            || (item["exitCode"]?.int.map { $0 != 0 } ?? false)
        var update: [String: JSONValue] = [
            "sessionUpdate": completed ? "tool_call_update" : "tool_call",
            "toolCallId": .string(id), "title": .string(String(title.prefix(500))), "kind": .string(kind),
            "status": completed ? (failed ? "failed" : "completed") : "in_progress"
        ]
        if let text = item["aggregatedOutput"]?.string {
            update["content"] = [["type": "content", "content": ["type": "text", "text": .string(String(text.prefix(16384)))]]]
        }
        if let changes = item["changes"]?.array {
            update["content"] = .array(changes.prefix(64).compactMap { change in
                guard let path = change["path"]?.string else { return nil }
                let patch = String((change["diff"]?.string ?? "").prefix(16384))
                return ["type": "content", "content": ["type": "text", "text": .string(path + "\n" + patch)]]
            })
            update["locations"] = .array(changes.prefix(64).compactMap { change in
                change["path"].map { ["path": $0] }
            })
        }
        return .object(update)
    }
}

struct CodexQuestion: Identifiable, Equatable, Sendable {
    var id: String
    var title: String
    var prompt: String
    var options: [String]
    var secret: Bool
}

extension CodexProtocol {
    static func permissionRequest(id: JSONValue, method: String, params: JSONValue) -> PendingPermissionRequest? {
        guard let thread = params["threadId"]?.string else { return nil }
        let title: String
        let kind: String
        switch method {
        case "item/commandExecution/requestApproval":
            let host = params["networkApprovalContext"]?["host"]?.string
            title = host.map { "Network access to \($0)" } ?? "Run command"
            kind = "execute"
        case "item/fileChange/requestApproval": title = "Change workspace files"; kind = "edit"
        case "item/permissions/requestApproval": title = "Request additional permissions"; kind = "permissions"
        case "item/tool/requestUserInput": title = "Answer Codex"; kind = "question"
        case "mcpServer/elicitation/request": title = "Provide input to an MCP server"; kind = "question"
        default: return nil
        }
        var request = PendingPermissionRequest(rpcId: id, provider: .codex, params: [
            "sessionId": .string(thread), "toolCall": [
                "title": .string(title), "kind": .string(kind), "toolCallId": params["itemId"] ?? .null
            ]
        ])
        request.codexMethod = method
        request.detail = params["command"]?.string ?? params["reason"]?.string ?? params["message"]?.string
        request.locations = [params["cwd"]?.string, params["grantRoot"]?.string].compactMap { $0 }
        if method == "item/tool/requestUserInput" {
            request.codexQuestions = (params["questions"]?.array ?? []).compactMap {
                guard let id = $0["id"]?.string, let prompt = $0["question"]?.string else { return nil }
                return CodexQuestion(id: id, title: $0["header"]?.string ?? "", prompt: prompt,
                                     options: ($0["options"]?.array ?? []).compactMap { $0["label"]?.string },
                                     secret: $0["isSecret"]?.bool ?? false)
            }
        } else {
            request.options = [PermissionOptionInfo(optionId: "decline", name: "Decline", kind: "reject_once")]
            if method == "item/fileChange/requestApproval" || method == "item/commandExecution/requestApproval" {
                request.options.append(PermissionOptionInfo(optionId: "accept", name: "Allow Once", kind: "allow_once"))
            }
        }
        return request
    }

    static func permissionResponse(method: String, selection: String?) -> JSONValue {
        switch method {
        case "item/tool/requestUserInput":
            let answers = selection.flatMap { JSONValue.parse(Data($0.utf8)) } ?? [:]
            return ["answers": answers]
        case "item/permissions/requestApproval":
            return ["permissions": [:], "scope": "turn"]
        case "mcpServer/elicitation/request":
            return ["action": "decline", "content": .null]
        default:
            return ["decision": selection == "accept" ? "accept" : "decline"]
        }
    }
}

extension CodexProtocol {
    static func importedPrompt(_ turn: JSONValue) -> String {
        (turn["items"]?.array ?? []).filter { $0["type"]?.string == "userMessage" }.flatMap { item in
            (item["content"]?.array ?? []).compactMap { content -> String? in
                if let text = content["text"]?.string { return text }
                return (content["path"]?.string ?? content["url"]?.string).map { "Attachment: \($0)" }
            }
        }.joined(separator: "\n")
    }

    static func importedBlocks(turns: [JSONValue], threadId: String? = nil, cwd: String) -> [BlockNode] {
        var blocks: [BlockNode] = []
        for turn in turns {
            guard let id = turn["id"]?.string else { continue }
            let items = turn["items"]?.array ?? []
            var block = BlockNode(parentId: blocks.last?.id, position: .zero, agent: .codex,
                                  promptText: importedPrompt(turn))
            block.responseMarkdown = items.filter { $0["type"]?.string == "agentMessage" }
                .compactMap { $0["text"]?.string }.joined(separator: "\n\n")
            block.toolCalls = items.compactMap { item in
                guard let u = toolUpdate(item, completed: true), let toolId = u["toolCallId"]?.string else { return nil }
                var record = ToolCallRecord(id: toolId, title: "Tool", kind: nil, status: "completed")
                WorkspaceController.merge(into: &record, from: u)
                return record
            }
            block.thinkingText = items.filter { $0["type"]?.string == "reasoning" }
                .flatMap { $0["summary"]?.array ?? [] }.compactMap(\.string).joined(separator: "\n")
            block.status = turn["status"]?.string == "completed" ? .completed : .cancelled
            block.acpSessionId = threadId
            block.codexTurnId = id
            block.isImportedCodexHistory = true
            block.sessionCwd = cwd
            if let parent = blocks.last {
                block.position = CanvasPoint(x: parent.position.x + Double(TreeLayoutEngine.defaultCardWidth + TreeLayoutEngine.horizontalGap), y: 0)
            }
            blocks.append(block)
        }
        if threadId != nil, let index = blocks.indices.last { blocks[index].ownsSessionTip = true }
        return blocks
    }
}
