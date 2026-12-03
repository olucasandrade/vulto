import Foundation
import VultoSecrets

public enum ACPEvent: Sendable {
    case update(turnID: UUID, ACPSessionNotification)
    case permission(turnID: UUID, ACPPermissionRequest)
    case turnEnded(turnID: UUID, result: ACPPromptResult)
    case disconnected(message: String)
}

public actor ACPClient {
    private struct PendingResponse {
        let continuation: CheckedContinuation<JSONRPCMessage, any Error>
        let turn: Turn?
    }

    private struct Turn: Equatable {
        let id: UUID
        let sessionID: String
    }

    private struct FileWrite {
        let workspace: ACPWorkspace
        let destination: URL
        let content: String
    }

    private let transport: any JSONRPCTransport
    private let redactor: SecretRedactor
    private var nextID = 1
    private var pending: [JSONRPCID: PendingResponse] = [:]
    private var permissions: [JSONRPCID: ACPPermissionRequest] = [:]
    private var writes: [JSONRPCID: FileWrite] = [:]
    private var workspaces: [String: ACPWorkspace] = [:]
    private var capabilities: JSONValue?
    private var loadingSessionID: String?
    private var replay: [AgentConversationMessage] = []
    private var replayMessageID: String?
    private var activeTurn: Turn?
    private var cancelling = false
    private var readTask: Task<Void, Never>?
    private var terminalError: (any Error)?
    private let eventsContinuation: AsyncStream<ACPEvent>.Continuation
    public nonisolated let events: AsyncStream<ACPEvent>

    public init(transport: any JSONRPCTransport, redactor: SecretRedactor = SecretRedactor()) {
        self.transport = transport
        self.redactor = redactor.includingEnvironment()
        (events, eventsContinuation) = AsyncStream.makeStream()
    }

    public func start() {
        guard readTask == nil, terminalError == nil else { return }
        readTask = Task { await readLoop() }
    }

    public func initialize(clientName: String, clientVersion: String) async throws -> ACPInitializeResult {
        let params = ACPInitializeParams(
            clientCapabilities: ACPClientCapabilities(
                fs: ACPFileSystemCapabilities(readTextFile: true, writeTextFile: true)
            ),
            clientInfo: ACPImplementation(name: clientName, version: clientVersion)
        )
        let result = try await request(method: "initialize", params: params.jsonValue())
        let initialized = try result.decode(ACPInitializeResult.self)
        capabilities = initialized.agentCapabilities
        return initialized
    }

    public func newSession(cwd: String) async throws -> ACPNewSessionResult {
        guard cwd.hasPrefix("/") else { throw ACPDecodeError.malformed("The session directory must be absolute.") }
        let result = try await request(
            method: "session/new",
            params: .object(["cwd": .string(cwd), "mcpServers": .array([])])
        )
        let session = try ACPMessages.newSessionResult(from: result)
        workspaces[session.sessionID] = ACPWorkspace(cwd: cwd)
        return session
    }

    public func listConversations() async throws -> [AgentConversation] {
        guard capabilities?["loadSession"]?.bool == true,
              capabilities?["sessionCapabilities"]?["list"]?.object != nil else { return [] }
        var params: [String: JSONValue] = [:]
        var seen: Set<String> = []
        var conversations: [AgentConversation] = []
        let timestamp = ISO8601DateFormatter()
        let fractionalTimestamp = ISO8601DateFormatter()
        fractionalTimestamp.formatOptions.insert(.withFractionalSeconds)
        repeat {
            try Task.checkCancellation()
            let result = try await request(method: "session/list", params: .object(params))
            for item in result["sessions"]?.array ?? [] {
                guard let id = item["sessionId"]?.string, !id.isEmpty,
                      let cwd = item["cwd"]?.string, cwd.hasPrefix("/") else { continue }
                let updatedAt = item["updatedAt"]?.string.flatMap { fractionalTimestamp.date(from: $0) ?? timestamp.date(from: $0) }
                conversations.append(AgentConversation(id: id, cwd: cwd, title: item["title"]?.string ?? "", updatedAt: updatedAt))
            }
            guard let cursor = result["nextCursor"]?.string, seen.insert(cursor).inserted else { break }
            params["cursor"] = .string(cursor)
        } while true
        return conversations
    }

    public func loadConversation(id: String, cwd: String) async throws -> (ACPNewSessionResult, [AgentConversationMessage]) {
        guard capabilities?["loadSession"]?.bool == true else {
            throw ACPDecodeError.malformed("This agent does not support loading saved conversations.")
        }
        guard cwd.hasPrefix("/"), activeTurn == nil, loadingSessionID == nil else {
            throw ACPDecodeError.malformed("The conversation cannot be loaded in this session.")
        }
        loadingSessionID = id
        defer {
            loadingSessionID = nil
            replay = []
            replayMessageID = nil
        }
        let result = try await request(method: "session/load", params: .object([
            "sessionId": .string(id), "cwd": .string(cwd), "mcpServers": .array([]),
        ]))
        workspaces[id] = ACPWorkspace(cwd: cwd)
        let models = ACPMessages.configOptionResult(from: result)
        let session = ACPNewSessionResult(
            sessionID: id, currentModelID: models.currentModelID, modelIDs: models.modelIDs,
            modelConfigID: models.modelConfigID, modelNames: models.modelNames
        )
        let history = replay.map { AgentConversationMessage(role: $0.role, text: redactor.redact($0.text)) }
        return (session, history)
    }

    public func setModel(sessionID: String, model: String, configID: String = "model") async throws -> ACPConfigOptionResult {
        let result = try await request(
            method: "session/set_config_option",
            params: .object([
                "sessionId": .string(sessionID),
                "configId": .string(configID),
                "value": .string(model),
            ])
        )
        return ACPMessages.configOptionResult(from: result)
    }

    public func prompt(
        sessionID: String, text: String, attachments: [String] = [], turnID: UUID = UUID()
    ) async throws -> ACPPromptResult {
        if let terminalError { throw terminalError }
        guard activeTurn == nil else { throw ACPDecodeError.malformed("An agent turn is already running.") }
        let turn = Turn(id: turnID, sessionID: sessionID)
        activeTurn = turn
        cancelling = false
        defer {
            if activeTurn == turn { activeTurn = nil }
        }
        let body = RedactingPrompt.make(text: text, attachments: attachments, redactor: redactor)
        let content = body.messages.map { message in
            JSONValue.object(["type": .string("text"), "text": .string(message.content)])
        }
        let result = try await request(
            method: "session/prompt",
            params: .object([
                "sessionId": .string(sessionID),
                "prompt": .array(content),
            ]),
            turn: turn
        )
        return ACPPromptResult(stopReason: result["stopReason"]?.string ?? "")
    }

    public func cancel(sessionID: String) async throws {
        if activeTurn?.sessionID == sessionID { cancelling = true }
        try await transport.send(JSONRPCMessage(method: "session/cancel", params: .object(["sessionId": .string(sessionID)])))
        try await cancelPermissions(sessionID: sessionID)
    }

    public func respond(to request: ACPPermissionRequest, optionID: String) async throws {
        guard permissions[request.id] == request, activeTurn?.sessionID == request.sessionID, !cancelling,
              request.options.contains(where: { $0.optionID == optionID && $0.kind == "allow_once" })
        else { return }
        permissions[request.id] = nil
        if let write = writes.removeValue(forKey: request.id) {
            let response: JSONRPCMessage
            do {
                try write.workspace.write(write.content, to: write.destination)
                response = JSONRPCMessage(id: request.id, result: .object([:]))
            } catch {
                response = errorResponse(request.id, code: JSONRPCStandardError.internalError, error.localizedDescription)
            }
            try await transport.send(response)
        } else {
            try await transport.send(JSONRPCMessage(id: request.id, result: ACPMessages.permissionResult(optionID: optionID)))
        }
    }

    public func deny(_ request: ACPPermissionRequest) async throws {
        guard permissions.removeValue(forKey: request.id) != nil else { return }
        if writes.removeValue(forKey: request.id) != nil {
            try await transport.send(errorResponse(request.id, code: JSONRPCStandardError.internalError, "File write declined."))
        } else {
            try await sendCancelled(request.id)
        }
    }

    public func readTextFileResponse(id: JSONRPCID, content: String) async throws {
        try await transport.send(JSONRPCMessage(id: id, result: .object(["content": .string(redactor.redact(content))])))
    }

    public func stop() {
        finish(ACPDecodeError.malformed("The agent session ended."), notify: false)
        readTask?.cancel()
    }

    private func request(method: String, params: JSONValue, turn: Turn? = nil) async throws -> JSONValue {
        if let terminalError { throw terminalError }
        start()
        let id = JSONRPCID.number(nextID)
        nextID += 1
        let message = JSONRPCMessage(id: id, method: method, params: params)
        let response: JSONRPCMessage = try await withCheckedThrowingContinuation { continuation in
            pending[id] = PendingResponse(continuation: continuation, turn: turn)
            Task {
                do {
                    try await transport.send(message)
                } catch {
                    pending.removeValue(forKey: id)?.continuation.resume(throwing: error)
                }
            }
        }
        if let error = response.error {
            throw ACPDecodeError.agentError(code: error.code, message: error.message)
        }
        return response.result ?? .null
    }

    private func readLoop() async {
        do {
            while !Task.isCancelled {
                try await handle(transport.receiveNext())
            }
        } catch {
            finish(error, notify: true)
        }
    }

    private func handle(_ message: JSONRPCMessage) async throws {
        if message.isResponse, let id = message.id, let response = pending.removeValue(forKey: id) {
            if let turn = response.turn, turn == activeTurn {
                activeTurn = nil
                if message.error == nil {
                    let result = ACPPromptResult(stopReason: message.result?["stopReason"]?.string ?? "")
                    eventsContinuation.yield(.turnEnded(turnID: turn.id, result: result))
                }
                response.continuation.resume(returning: message)
                try await cancelPermissions(sessionID: turn.sessionID)
            } else {
                response.continuation.resume(returning: message)
            }
            return
        }

        let params = message.params ?? .null
        if message.method == "session/update", let update = ACPMessages.sessionUpdate(from: params) {
            if let turn = activeTurn, !cancelling, update.sessionID == turn.sessionID {
                eventsContinuation.yield(.update(turnID: turn.id, update))
            } else if update.sessionID == loadingSessionID {
                switch update.update {
                case .userMessageChunk(let text):
                    appendReplay(text, role: .user, messageID: params["update"]?["messageId"]?.string)
                case .agentMessageChunk(let id, let text):
                    appendReplay(text, role: .assistant, messageID: id)
                default: break
                }
            }
        }
        guard let id = message.id, let method = message.method else { return }
        switch method {
        case "session/request_permission":
            if let permission = ACPMessages.permissionRequest(id: id, params: params),
               permission.sessionID == activeTurn?.sessionID, !cancelling
            {
                enqueuePermission(permission)
            } else {
                try await sendCancelled(id)
            }
        case "fs/read_text_file", "fs/write_text_file":
            try await handleFileRequest(id: id, method: method, params: params)
        default:
            try await transport.send(errorResponse(id, code: JSONRPCStandardError.methodNotFound, "Vulto does not support this method."))
        }
    }

    private func appendReplay(_ text: String, role: AgentConversationMessage.Role, messageID: String?) {
        guard !text.isEmpty else { return }
        if let index = replay.indices.last, replay[index].role == role,
           messageID == nil || replayMessageID == messageID {
            replay[index].text.append(text)
        } else {
            replay.append(AgentConversationMessage(role: role, text: text))
            replayMessageID = messageID
        }
    }

    private func handleFileRequest(id: JSONRPCID, method: String, params: JSONValue) async throws {
        guard let sessionID = params["sessionId"]?.string, let workspace = workspaces[sessionID],
              let path = params["path"]?.string
        else {
            try await transport.send(errorResponse(id, code: JSONRPCStandardError.invalidParams, "A session and an absolute path are required."))
            return
        }

        let response: JSONRPCMessage
        do {
            if method == "fs/read_text_file" {
                let content = try workspace.read(path: path, line: params["line"]?.int, limit: params["limit"]?.int, redactor: redactor)
                response = JSONRPCMessage(id: id, result: .object(["content": .string(content)]))
            } else {
                guard sessionID == activeTurn?.sessionID, !cancelling, let content = params["content"]?.string else {
                    try await transport.send(errorResponse(id, code: JSONRPCStandardError.invalidParams, "File writes require approval during a running turn."))
                    return
                }
                let destination = try workspace.resolve(path)
                writes[id] = FileWrite(workspace: workspace, destination: destination, content: content)
                enqueuePermission(ACPPermissionRequest(
                    id: id, sessionID: sessionID,
                    options: [ACPPermissionOption(optionID: "once", name: "Approve", kind: "allow_once")],
                    toolTitle: "Write \(destination.path)"
                ))
                return
            }
        } catch {
            try await transport.send(errorResponse(id, code: JSONRPCStandardError.internalError, error.localizedDescription))
            return
        }
        try await transport.send(response)
    }

    private func enqueuePermission(_ request: ACPPermissionRequest) {
        guard let activeTurn else { return }
        permissions[request.id] = request
        eventsContinuation.yield(.permission(turnID: activeTurn.id, request))
    }

    private func cancelPermissions(sessionID: String) async throws {
        for request in permissions.values.filter({ $0.sessionID == sessionID }) {
            try await deny(request)
        }
    }

    private func sendCancelled(_ id: JSONRPCID) async throws {
        try await transport.send(JSONRPCMessage(id: id, result: ACPMessages.permissionCancelled()))
    }

    private func errorResponse(_ id: JSONRPCID, code: Int, _ message: String) -> JSONRPCMessage {
        JSONRPCMessage(id: id, error: JSONRPCErrorBody(code: code, message: redactor.redact(message)))
    }

    private func finish(_ error: any Error, notify: Bool) {
        guard terminalError == nil else { return }
        terminalError = error
        let waiters = pending.values
        pending.removeAll()
        for waiter in waiters { waiter.continuation.resume(throwing: error) }
        permissions.removeAll()
        writes.removeAll()
        activeTurn = nil
        if notify { eventsContinuation.yield(.disconnected(message: redactor.redact(error.localizedDescription))) }
        eventsContinuation.finish()
    }
}
