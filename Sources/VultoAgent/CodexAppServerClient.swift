import Foundation
import VultoSecrets

public protocol LocalAgentClient: Actor {
    nonisolated var events: AsyncStream<ACPEvent> { get }
    func initialize(clientName: String, clientVersion: String) async throws -> ACPInitializeResult
    func newSession(cwd: String) async throws -> ACPNewSessionResult
    func listConversations() async throws -> [AgentConversation]
    func loadConversation(id: String, cwd: String) async throws -> (ACPNewSessionResult, [AgentConversationMessage])
    func setModel(sessionID: String, model: String, configID: String) async throws -> ACPConfigOptionResult
    func prompt(sessionID: String, text: String, attachments: [String], turnID: UUID) async throws -> ACPPromptResult
    func cancel(sessionID: String) async throws
    func respond(to request: ACPPermissionRequest, optionID: String) async throws
    func deny(_ request: ACPPermissionRequest) async throws
    func stop()
}

extension LocalAgentClient {
    public func listConversations() async throws -> [AgentConversation] { [] }

    public func loadConversation(id: String, cwd: String) async throws -> (ACPNewSessionResult, [AgentConversationMessage]) {
        throw ACPDecodeError.malformed("This agent does not support loading saved conversations.")
    }
}

extension ACPClient: LocalAgentClient {}

/// The app-server wire protocol is independent of ACP. Only the presentation events are shared.
public actor CodexAppServerClient: LocalAgentClient {
    public nonisolated let events: AsyncStream<ACPEvent>
    private let eventsOutput: AsyncStream<ACPEvent>.Continuation
    private let transport: any JSONRPCTransport
    private let redactor: SecretRedactor
    private var reader: Task<Void, Never>?
    private var pending: [JSONRPCID: CheckedContinuation<JSONValue, any Error>] = [:]
    private var approvals: [JSONRPCID: ACPPermissionRequest] = [:]
    private var nextID = 0
    private var stopped = false
    private var models: [String] = []
    private var modelNames: [String: String] = [:]
    private var selectedModel: String?
    private var thread: String?
    private var turn: UUID?
    private var wireTurn: String?
    private var lastCompletedWireTurn: String?
    private var cancelPending = false

    public init(transport: any JSONRPCTransport, redactor: SecretRedactor = SecretRedactor()) {
        self.transport = transport
        self.redactor = redactor.includingEnvironment()
        (events, eventsOutput) = AsyncStream.makeStream()
    }

    public func initialize(clientName: String, clientVersion: String) async throws -> ACPInitializeResult {
        reader = Task { await readLoop() }
        _ = try await request("initialize", [
            "clientInfo": .object(["name": .string("vulto"), "title": .string(clientName), "version": .string(clientVersion)]),
        ])
        try await transport.send(JSONRPCMessage(jsonrpc: nil, method: "initialized"))
        let account = try await request("account/read", ["refreshToken": .bool(false)])
        if account["requiresOpenaiAuth"]?.bool == true && account["account"]?.object == nil {
            throw ACPDecodeError.malformed("Sign in with codex login, then reconnect Codex.")
        }
        return ACPInitializeResult(protocolVersion: 1)
    }

    public typealias PlanUsage = ProviderPlanUsage

    public func planUsage() async throws -> [PlanUsage] {
        Self.decodePlanUsage(try await request("account/rateLimits/read", [:]))
    }

    static func decodePlanUsage(_ response: JSONValue) -> [PlanUsage] {
        var buckets = response["rateLimitsByLimitId"]?.object ?? [:]
        if buckets.isEmpty, let legacy = response["rateLimits"], legacy.object != nil {
            buckets[legacy["limitId"]?.string ?? "codex"] = legacy
        }
        return buckets.keys.sorted().flatMap { key in
            let bucket = buckets[key]
            let name = bucket["limitName"]?.string ?? (key == "codex" ? "Codex" : key)
            return ["primary", "secondary"].compactMap { window -> PlanUsage? in
                let limit = bucket[window]
                let used: Double
                switch limit["usedPercent"] {
                case .int(let value): used = Double(value)
                case .double(let value): used = value
                default: return nil
                }
                guard used.isFinite else { return nil }
                return PlanUsage(
                    id: key + "/" + window, name: name, plan: bucket["planType"]?.string,
                    durationMinutes: limit["windowDurationMins"]?.int, remainingPercent: 100 - min(max(used, 0), 100)
                )
            }
        }
    }

    public func listConversations() async throws -> [AgentConversation] {
        var params: [String: JSONValue] = [
            "limit": .int(100), "sortKey": .string("updated_at"),
            "sourceKinds": .array([.string("cli"), .string("vscode"), .string("appServer")]),
            "modelProviders": .array([]),
        ]
        var seen: Set<String> = []
        var conversations: [AgentConversation] = []
        repeat {
            try Task.checkCancellation()
            let result = try await request("thread/list", params)
            for item in result["data"]?.array ?? [] where item["ephemeral"]?.bool != true {
                guard let id = item["id"]?.string, !id.isEmpty,
                      let cwd = item["cwd"]?.string, cwd.hasPrefix("/") else { continue }
                conversations.append(AgentConversation(
                    id: id, cwd: cwd, title: item["name"]?.string ?? "", preview: item["preview"]?.string ?? "",
                    updatedAt: item["updatedAt"]?.int.map { Date(timeIntervalSince1970: Double($0)) }
                ))
            }
            guard let cursor = result["nextCursor"]?.string, seen.insert(cursor).inserted else { break }
            params["cursor"] = .string(cursor)
        } while true
        return conversations
    }

    public func newSession(cwd: String) async throws -> ACPNewSessionResult {
        let (session, _) = try await openThread(cwd: cwd, id: nil)
        return session
    }

    public func loadConversation(id: String, cwd: String) async throws -> (ACPNewSessionResult, [AgentConversationMessage]) {
        try await openThread(cwd: cwd, id: id)
    }

    private func openThread(cwd: String, id: String?) async throws -> (ACPNewSessionResult, [AgentConversationMessage]) {
        let listed = try? await request("model/list", ["limit": .int(100)])
        models = []
        modelNames = [:]
        for item in listed?["data"]?.array ?? [] where item["hidden"]?.bool != true {
            guard let id = item["model"]?.string else { continue }
            models.append(id)
            modelNames[id] = item["displayName"]?.string ?? id
        }
        var params: [String: JSONValue] = [
            "cwd": .string(cwd), "approvalPolicy": .string("on-request"), "sandbox": .string("read-only"),
            "approvalsReviewer": .string("user"),
        ]
        params["threadId"] = id.map(JSONValue.string)
        let result = try await request(id == nil ? "thread/start" : "thread/resume", params)
        guard let threadID = result["thread"]?["id"]?.string, id == nil || id == threadID else {
            throw ACPDecodeError.malformed("Codex did not return the expected thread.")
        }
        thread = threadID
        selectedModel = result["model"]?.string
        let session = ACPNewSessionResult(
            sessionID: threadID, currentModelID: selectedModel, modelIDs: models, modelConfigID: "model", modelNames: modelNames
        )
        let history = (result["thread"]?["turns"]?.array ?? []).flatMap { $0["items"]?.array ?? [] }
            .compactMap { item -> AgentConversationMessage? in
                switch item["type"]?.string {
                case "userMessage":
                    let text = (item["content"]?.array ?? []).filter { $0["type"]?.string == "text" }
                        .compactMap { $0["text"]?.string }.joined(separator: "\n")
                    return AgentConversationMessage(role: .user, text: redactor.redact(text))
                case "agentMessage":
                    guard let text = item["text"]?.string else { return nil }
                    return AgentConversationMessage(role: .assistant, text: redactor.redact(text))
                default:
                    return nil
                }
            }
        return (session, history)
    }

    public func setModel(sessionID: String, model: String, configID: String) async throws -> ACPConfigOptionResult {
        guard thread == sessionID, models.contains(model) else { throw ACPDecodeError.malformed("Model unavailable.") }
        selectedModel = model
        return ACPConfigOptionResult(currentModelID: model, modelIDs: models, modelConfigID: "model", modelNames: modelNames)
    }

    public func prompt(sessionID: String, text: String, attachments: [String], turnID: UUID) async throws -> ACPPromptResult {
        guard thread == sessionID, turn == nil else { throw ACPDecodeError.malformed("Codex is busy.") }
        let safe = RedactingPrompt.make(text: text, attachments: attachments, redactor: redactor)
        let input = safe.messages.map { JSONValue.object([
            "type": .string("text"), "text": .string($0.content), "text_elements": .array([]),
        ]) }
        turn = turnID
        wireTurn = nil
        cancelPending = false
        var params: [String: JSONValue] = ["threadId": .string(sessionID), "input": .array(input)]
        params["model"] = selectedModel.map(JSONValue.string)
        do {
            let result = try await request("turn/start", params)
            if turn == turnID {
                wireTurn = result["turn"]?["id"]?.string ?? wireTurn
                if cancelPending { try await cancel(sessionID: sessionID) }
            }
        } catch {
            if turn == turnID { finishTurn("failed") }
            throw error
        }
        return ACPPromptResult(stopReason: "")
    }

    public func cancel(sessionID: String) async throws {
        guard thread == sessionID, turn != nil else { return }
        cancelPending = true
        let waiting = Array(approvals.values)
        for approval in waiting { try await deny(approval) }
        guard let wireTurn else { return }
        _ = try await request("turn/interrupt", ["threadId": .string(sessionID), "turnId": .string(wireTurn)])
    }

    public func respond(to request: ACPPermissionRequest, optionID: String) async throws {
        guard approvals.removeValue(forKey: request.id) != nil, optionID == "once", !cancelPending else { return }
        try await decision(request.id, "accept")
    }

    public func deny(_ request: ACPPermissionRequest) async throws {
        guard approvals.removeValue(forKey: request.id) != nil else { return }
        try await decision(request.id, "decline")
    }

    public func stop() {
        shutdown(nil)
        reader?.cancel()
    }

    private func request(_ method: String, _ params: [String: JSONValue]) async throws -> JSONValue {
        guard !stopped else { throw CancellationError() }
        nextID += 1
        let id = JSONRPCID.number(nextID)
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            Task {
                do { try await transport.send(JSONRPCMessage(jsonrpc: nil, id: id, method: method, params: .object(params))) }
                catch { pending.removeValue(forKey: id)?.resume(throwing: error) }
            }
        }
    }

    private func readLoop() async {
        do {
            while !Task.isCancelled { try await handle(transport.receiveNext()) }
        } catch {
            shutdown(error)
        }
    }

    private func handle(_ message: JSONRPCMessage) async throws {
        if message.isResponse, let id = message.id, let waiting = pending.removeValue(forKey: id) {
            if let error = message.error { waiting.resume(throwing: ACPDecodeError.agentError(code: error.code, message: error.message)) }
            else { waiting.resume(returning: message.result ?? .null) }
            return
        }
        let params = message.params
        let incomingTurn = params?["turnId"]?.string ?? params?["turn"]?["id"]?.string
        let obsolete = incomingTurn.map { $0 == lastCompletedWireTurn || (wireTurn != nil && wireTurn != $0) } ?? false
        if let id = message.id, let method = message.method {
            if method == "item/commandExecution/requestApproval" || method == "item/fileChange/requestApproval" {
                guard let thread, let turn, params?["threadId"]?.string == thread, !cancelPending, !obsolete else {
                    try await decision(id, "decline")
                    return
                }
                let approval = ACPPermissionRequest(
                    id: id, sessionID: thread, options: [.init(optionID: "once", name: "Approve once", kind: "allow_once")],
                    toolTitle: method.contains("fileChange") ? "Codex requests a file change" : "Codex requests a command",
                    command: params?["command"]?.string ?? params?["reason"]?.string
                )
                approvals[id] = approval
                eventsOutput.yield(.permission(turnID: turn, approval))
            } else {
                try await transport.send(JSONRPCMessage(jsonrpc: nil, id: id, error: .init(
                    code: JSONRPCStandardError.methodNotFound, message: "Vulto does not handle this request."
                )))
            }
            return
        }
        guard let turn, let thread, params?["threadId"]?.string == thread, !obsolete else { return }
        switch message.method {
        case "turn/started":
            wireTurn = params?["turn"]?["id"]?.string
        case "item/agentMessage/delta":
            if let delta = params?["delta"]?.string {
                eventsOutput.yield(.update(turnID: turn, .init(sessionID: thread, update: .agentMessageChunk(
                    messageID: params?["itemId"]?.string, text: delta
                ))))
            }
        case "turn/completed":
            lastCompletedWireTurn = incomingTurn
            let status = params?["turn"]?["status"]?.string
            finishTurn(status == "completed" ? "end_turn" : status == "interrupted" ? "cancelled" : "failed")
        default:
            break
        }
    }

    private func decision(_ id: JSONRPCID, _ value: String) async throws {
        try await transport.send(JSONRPCMessage(jsonrpc: nil, id: id, result: .object(["decision": .string(value)])))
    }

    private func finishTurn(_ reason: String) {
        if let turn { eventsOutput.yield(.turnEnded(turnID: turn, result: ACPPromptResult(stopReason: reason))) }
        turn = nil
        wireTurn = nil
        approvals.removeAll()
    }

    private func shutdown(_ error: (any Error)?) {
        guard !stopped else { return }
        stopped = true
        for waiting in pending.values { waiting.resume(throwing: error ?? CancellationError()) }
        pending.removeAll()
        if let error { eventsOutput.yield(.disconnected(message: redactor.redact(error.localizedDescription))) }
        eventsOutput.finish()
    }
}
