import Foundation

public actor ACPClient {
    private let transport: any JSONRPCTransport
    private var nextID = 1
    private var pending: [JSONRPCID: CheckedContinuation<JSONRPCMessage, any Error>] = [:]
    private var readTask: Task<Void, Never>?
    private var updatesContinuation: AsyncStream<ACPSessionNotification>.Continuation?
    private var permissionsContinuation: AsyncStream<ACPPermissionRequest>.Continuation?
    public let updates: AsyncStream<ACPSessionNotification>
    public let permissionRequests: AsyncStream<ACPPermissionRequest>

    public init(transport: any JSONRPCTransport) {
        self.transport = transport
        var updateContinuation: AsyncStream<ACPSessionNotification>.Continuation?
        self.updates = AsyncStream { updateContinuation = $0 }
        self.updatesContinuation = updateContinuation
        var permissionContinuation: AsyncStream<ACPPermissionRequest>.Continuation?
        self.permissionRequests = AsyncStream { permissionContinuation = $0 }
        self.permissionsContinuation = permissionContinuation
    }

    public func start() {
        guard readTask == nil else { return }
        readTask = Task {
            await self.readLoop()
        }
    }

    public func initialize(clientName: String, clientVersion: String) async throws -> ACPInitializeResult {
        let params = ACPInitializeParams(
            clientCapabilities: ACPClientCapabilities(
                fs: ACPFileSystemCapabilities(readTextFile: true, writeTextFile: true)
            ),
            clientInfo: ACPImplementation(name: clientName, version: clientVersion)
        )
        let result = try await request(method: "initialize", params: params.jsonValue())
        return try result.decode(ACPInitializeResult.self)
    }

    public func newSession(cwd: String) async throws -> ACPNewSessionResult {
        let result = try await request(
            method: "session/new",
            params: .object([
                "cwd": .string(cwd),
                "mcpServers": .array([]),
            ])
        )
        return try ACPMessages.newSessionResult(from: result)
    }

    public func setModel(sessionID: String, model: String) async throws -> ACPConfigOptionResult {
        let result = try await request(
            method: "session/set_config_option",
            params: .object([
                "sessionId": .string(sessionID),
                "configId": .string("model"),
                "value": .string(model),
            ])
        )
        return ACPMessages.configOptionResult(from: result)
    }

    public func prompt(sessionID: String, text: String) async throws -> ACPPromptResult {
        let result = try await request(
            method: "session/prompt",
            params: .object([
                "sessionId": .string(sessionID),
                "prompt": .array([
                    .object([
                        "type": .string("text"),
                        "text": .string(text),
                    ]),
                ]),
            ])
        )
        return ACPPromptResult(stopReason: result["stopReason"]?.string ?? "")
    }

    public func cancel(sessionID: String) async throws {
        let message = JSONRPCMessage(
            method: "session/cancel",
            params: .object(["sessionId": .string(sessionID)])
        )
        try await transport.send(message)
    }

    public func respond(to request: ACPPermissionRequest, optionID: String) async throws {
        let message = JSONRPCMessage(id: request.id, result: ACPMessages.permissionResult(optionID: optionID))
        try await transport.send(message)
    }

    public func deny(_ request: ACPPermissionRequest) async throws {
        let message = JSONRPCMessage(id: request.id, result: ACPMessages.permissionCancelled())
        try await transport.send(message)
    }

    public func readTextFileResponse(id: JSONRPCID, content: String) async throws {
        try await transport.send(JSONRPCMessage(id: id, result: .object(["content": .string(content)])))
    }

    public func stop() {
        readTask?.cancel()
        readTask = nil
        updatesContinuation?.finish()
        permissionsContinuation?.finish()
        let waiters = pending
        pending.removeAll()
        for (_, waiter) in waiters {
            waiter.resume(throwing: ACPDecodeError.malformed("client stopped"))
        }
    }

    private func request(method: String, params: JSONValue) async throws -> JSONValue {
        start()
        let id = JSONRPCID.number(nextID)
        nextID += 1
        let message = JSONRPCMessage(id: id, method: method, params: params)
        let response: JSONRPCMessage = try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            Task {
                do {
                    try await self.transport.send(message)
                } catch {
                    self.failPending(id: id, error: error)
                }
            }
        }
        if let error = response.error {
            throw ACPDecodeError.agentError(code: error.code, message: error.message)
        }
        return response.result ?? .null
    }

    private func failPending(id: JSONRPCID, error: any Error) {
        if let waiter = pending.removeValue(forKey: id) {
            waiter.resume(throwing: error)
        }
    }

    private func readLoop() async {
        while !Task.isCancelled {
            do {
                let message = try await transport.receiveNext()
                handle(message)
            } catch {
                let waiters = pending
                pending.removeAll()
                for (_, waiter) in waiters {
                    waiter.resume(throwing: error)
                }
                return
            }
        }
    }

    private func handle(_ message: JSONRPCMessage) {
        if let id = message.id, message.method == nil {
            if let waiter = pending.removeValue(forKey: id) {
                waiter.resume(returning: message)
            }
            return
        }
        guard let method = message.method, let params = message.params else {
            return
        }
        switch method {
        case "session/update":
            if let update = ACPMessages.sessionUpdate(from: params) {
                updatesContinuation?.yield(update)
            }
        case "session/request_permission":
            if let id = message.id, let request = ACPMessages.permissionRequest(id: id, params: params) {
                permissionsContinuation?.yield(request)
            }
        default:
            break
        }
    }
}
