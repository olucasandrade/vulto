import Foundation

public struct ACPImplementation: Codable, Equatable, Sendable {
    public var name: String
    public var version: String

    public init(name: String, version: String) {
        self.name = name
        self.version = version
    }
}

public struct ACPFileSystemCapabilities: Codable, Equatable, Sendable {
    public var readTextFile: Bool
    public var writeTextFile: Bool

    public init(readTextFile: Bool, writeTextFile: Bool) {
        self.readTextFile = readTextFile
        self.writeTextFile = writeTextFile
    }
}

public struct ACPClientCapabilities: Codable, Equatable, Sendable {
    public var fs: ACPFileSystemCapabilities
    public var terminal: Bool

    public init(fs: ACPFileSystemCapabilities, terminal: Bool = false) {
        self.fs = fs
        self.terminal = terminal
    }
}

public struct ACPInitializeParams: Codable, Equatable, Sendable {
    public var protocolVersion: Int
    public var clientCapabilities: ACPClientCapabilities
    public var clientInfo: ACPImplementation

    public init(protocolVersion: Int = 1, clientCapabilities: ACPClientCapabilities, clientInfo: ACPImplementation) {
        self.protocolVersion = protocolVersion
        self.clientCapabilities = clientCapabilities
        self.clientInfo = clientInfo
    }
}

public struct ACPInitializeResult: Codable, Equatable, Sendable {
    public var protocolVersion: Int
    public var agentCapabilities: JSONValue?
    public var agentInfo: ACPImplementation?
    public var authMethods: [JSONValue]?

    public init(
        protocolVersion: Int,
        agentCapabilities: JSONValue? = nil,
        agentInfo: ACPImplementation? = nil,
        authMethods: [JSONValue]? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.agentCapabilities = agentCapabilities
        self.agentInfo = agentInfo
        self.authMethods = authMethods
    }
}

public struct ACPPlanEntry: Codable, Equatable, Sendable {
    public var content: String
    public var priority: String
    public var status: String

    public init(content: String, priority: String, status: String) {
        self.content = content
        self.priority = priority
        self.status = status
    }
}

public enum ACPSessionUpdate: Equatable, Sendable {
    case userMessageChunk(text: String)
    case agentMessageChunk(messageID: String?, text: String)
    case agentThoughtChunk(messageID: String?, text: String)
    case toolCall(id: String, title: String, status: String?)
    case toolCallUpdate(id: String, status: String?)
    case plan(entries: [ACPPlanEntry])
    case other(kind: String)
}

public struct ACPSessionNotification: Equatable, Sendable {
    public var sessionID: String
    public var update: ACPSessionUpdate

    public init(sessionID: String, update: ACPSessionUpdate) {
        self.sessionID = sessionID
        self.update = update
    }
}

public struct ACPPermissionOption: Equatable, Sendable {
    public var optionID: String
    public var name: String
    public var kind: String

    public init(optionID: String, name: String, kind: String) {
        self.optionID = optionID
        self.name = name
        self.kind = kind
    }
}

public struct ACPPermissionRequest: Equatable, Sendable {
    public var id: JSONRPCID
    public var sessionID: String
    public var options: [ACPPermissionOption]
    public var toolTitle: String?
    public var command: String?

    public init(
        id: JSONRPCID, sessionID: String, options: [ACPPermissionOption], toolTitle: String?, command: String? = nil
    ) {
        self.id = id
        self.sessionID = sessionID
        self.options = options
        self.toolTitle = toolTitle
        self.command = command
    }
}

public struct ACPNewSessionResult: Equatable, Sendable {
    public var sessionID: String
    public var currentModelID: String?
    public var modelIDs: [String]
    public var modelConfigID: String?
    public var modelNames: [String: String]

    public init(sessionID: String, currentModelID: String?, modelIDs: [String],
        modelConfigID: String? = nil, modelNames: [String: String] = [:]
    ) {
        self.sessionID = sessionID
        self.currentModelID = currentModelID
        self.modelIDs = modelIDs
        self.modelConfigID = modelConfigID
        self.modelNames = modelNames
    }
}

public struct ACPPromptResult: Equatable, Sendable {
    public var stopReason: String

    public init(stopReason: String) {
        self.stopReason = stopReason
    }
}

public struct ACPConfigOptionResult: Equatable, Sendable {
    public var currentModelID: String?
    public var modelIDs: [String]
    public var modelConfigID: String?
    public var modelNames: [String: String]

    public init(currentModelID: String?, modelIDs: [String],
        modelConfigID: String? = nil, modelNames: [String: String] = [:]
    ) {
        self.currentModelID = currentModelID
        self.modelIDs = modelIDs
        self.modelConfigID = modelConfigID
        self.modelNames = modelNames
    }
}

public enum ACPDecodeError: LocalizedError, Equatable, Sendable {
    case malformed(String)
    case agentError(code: Int, message: String)

    public var errorDescription: String? {
        switch self {
        case .malformed(let message): message
        case .agentError(_, let message): message
        }
    }
}

public enum ACPMessages {
    public static func sessionUpdate(from params: JSONValue) -> ACPSessionNotification? {
        guard let sessionID = params["sessionId"]?.string, let update = params["update"] else {
            return nil
        }
        guard let kind = update["sessionUpdate"]?.string else {
            return nil
        }
        let parsed: ACPSessionUpdate
        switch kind {
        case "user_message_chunk":
            parsed = .userMessageChunk(text: textContent(update["content"]))
        case "agent_message_chunk":
            parsed = .agentMessageChunk(messageID: update["messageId"]?.string, text: textContent(update["content"]))
        case "agent_thought_chunk":
            parsed = .agentThoughtChunk(messageID: update["messageId"]?.string, text: textContent(update["content"]))
        case "tool_call":
            parsed = .toolCall(
                id: update["toolCallId"]?.string ?? "",
                title: update["title"]?.string ?? "",
                status: update["status"]?.string
            )
        case "tool_call_update":
            parsed = .toolCallUpdate(
                id: update["toolCallId"]?.string ?? "",
                status: update["status"]?.string
            )
        case "plan":
            parsed = .plan(entries: planEntries(update["entries"]))
        default:
            parsed = .other(kind: kind)
        }
        return ACPSessionNotification(sessionID: sessionID, update: parsed)
    }

    public static func permissionRequest(id: JSONRPCID, params: JSONValue) -> ACPPermissionRequest? {
        guard let sessionID = params["sessionId"]?.string else {
            return nil
        }
        let options = (params["options"]?.array ?? []).compactMap { value -> ACPPermissionOption? in
            guard let optionID = value["optionId"]?.string, let name = value["name"]?.string else {
                return nil
            }
            return ACPPermissionOption(optionID: optionID, name: name, kind: value["kind"]?.string ?? "")
        }
        return ACPPermissionRequest(
            id: id,
            sessionID: sessionID,
            options: options,
            toolTitle: params["toolCall"]?["title"]?.string,
            command: params["toolCall"]?["rawInput"]?["command"]?.string
        )
    }

    public static func newSessionResult(from result: JSONValue) throws -> ACPNewSessionResult {
        guard let sessionID = result["sessionId"]?.string else {
            throw ACPDecodeError.malformed("session/new result missing sessionId")
        }
        let models = configOptionResult(from: result)
        return ACPNewSessionResult(
            sessionID: sessionID, currentModelID: models.currentModelID, modelIDs: models.modelIDs,
            modelConfigID: models.modelConfigID, modelNames: models.modelNames
        )
    }

    public static func configOptionResult(from result: JSONValue) -> ACPConfigOptionResult {
        let options = result["configOptions"]?.array ?? []
        guard let model = options.first(where: { $0["category"]?.string == "model" })
            ?? options.first(where: { $0["id"]?.string == "model" })
        else { return ACPConfigOptionResult(currentModelID: nil, modelIDs: []) }
        let values = (model["options"]?.array ?? []).flatMap { $0["options"]?.array ?? [$0] }
        var ids: [String] = []
        var names: [String: String] = [:]
        for value in values {
            guard let id = value["value"]?.string ?? value.string, names[id] == nil else { continue }
            ids.append(id)
            names[id] = value["name"]?.string ?? id
        }
        return ACPConfigOptionResult(
            currentModelID: model["currentValue"]?.string, modelIDs: ids,
            modelConfigID: model["id"]?.string, modelNames: names
        )
    }

    public static func permissionResult(optionID: String) -> JSONValue {
        .object([
            "outcome": .object([
                "outcome": .string("selected"),
                "optionId": .string(optionID),
            ]),
        ])
    }

    public static func permissionCancelled() -> JSONValue {
        .object([
            "outcome": .object([
                "outcome": .string("cancelled"),
            ]),
        ])
    }

    private static func textContent(_ value: JSONValue?) -> String {
        guard let value else { return "" }
        if let text = value["text"]?.string { return text }
        return ""
    }

    private static func planEntries(_ value: JSONValue?) -> [ACPPlanEntry] {
        (value?.array ?? []).compactMap { entry in
            guard let content = entry["content"]?.string else { return nil }
            return ACPPlanEntry(
                content: content,
                priority: entry["priority"]?.string ?? "medium",
                status: entry["status"]?.string ?? "pending"
            )
        }
    }


}

public enum AgentProtocolKind: String, Codable, Sendable {
    case acp
    case codexAppServer
}

public struct ExternalAgent: Equatable, Sendable {
    public var id: String
    public var displayName: String
    public var protocolKind: AgentProtocolKind
    public var executable: String
    public var arguments: [String]
    public var badge: ModelBadge

    public init(
        id: String,
        displayName: String,
        protocolKind: AgentProtocolKind,
        executable: String,
        arguments: [String],
        badge: ModelBadge
    ) {
        self.id = id
        self.displayName = displayName
        self.protocolKind = protocolKind
        self.executable = executable
        self.arguments = arguments
        self.badge = badge
    }
}

public enum AgentCatalog {
    /// Commands verified against upstream docs on 2026-11-26.
    /// Qwen's flag has been both `--acp` and `--experimental-acp`; M1 checks `--help`.
    public static let builtins: [ExternalAgent] = [
        ExternalAgent(
            id: "opencode",
            displayName: "OpenCode",
            protocolKind: .acp,
            executable: "opencode",
            arguments: ["acp"],
            badge: .free
        ),
        ExternalAgent(
            id: "antigravity",
            displayName: "Antigravity",
            protocolKind: .acp,
            executable: "agy",
            arguments: ["acp", "--disable-telemetry"],
            badge: .plan
        ),
        ExternalAgent(
            id: "cursor",
            displayName: "Cursor",
            protocolKind: .acp,
            executable: "cursor-agent",
            arguments: ["acp"],
            badge: .plan
        ),
        ExternalAgent(
            id: "kimi",
            displayName: "Kimi Code",
            protocolKind: .acp,
            executable: "kimi",
            arguments: ["acp"],
            badge: .plan
        ),
        ExternalAgent(
            id: "gemini",
            displayName: "Gemini CLI",
            protocolKind: .acp,
            executable: "gemini",
            arguments: ["--acp"],
            badge: .plan
        ),
        ExternalAgent(
            id: "goose",
            displayName: "Goose",
            protocolKind: .acp,
            executable: "goose",
            arguments: ["acp"],
            badge: .plan
        ),
        ExternalAgent(
            id: "qwen",
            displayName: "Qwen Code",
            protocolKind: .acp,
            executable: "qwen",
            arguments: ["--acp"],
            badge: .plan
        ),
        ExternalAgent(
            id: "cline",
            displayName: "Cline",
            protocolKind: .acp,
            executable: "cline",
            arguments: ["--acp"],
            badge: .plan
        ),
        ExternalAgent(
            id: "codex",
            displayName: "Codex",
            protocolKind: .codexAppServer,
            executable: "codex",
            arguments: ["app-server"],
            badge: .plan
        ),
    ]
}

public enum ModelBadge: String, Codable, Sendable {
    case free
    case key
    case plan
}
