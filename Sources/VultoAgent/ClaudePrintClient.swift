import Foundation
import VultoSecrets

/// Uses Claude Code's own sign-in through its headless JSON stream. The calling
/// process disables tools, hooks, and project integrations for this entry.
public actor ClaudePrintClient: LocalAgentClient {
    public nonisolated let events: AsyncStream<ACPEvent>
    private let output: AsyncStream<ACPEvent>.Continuation
    private let transport: any JSONRPCTransport
    private let redactor: SecretRedactor
    private var reader: Task<Void, Never>?
    private var closed = false
    private var activeTurn: UUID?
    private var sawDelta = false
    private var interrupted = false
    private let session = UUID().uuidString

    public init(transport: any JSONRPCTransport, redactor: SecretRedactor = SecretRedactor()) {
        self.transport = transport
        self.redactor = redactor.includingEnvironment()
        (events, output) = AsyncStream.makeStream()
    }

    public func initialize(clientName: String, clientVersion: String) async throws -> ACPInitializeResult {
        reader = Task { await readLoop() }
        return ACPInitializeResult(protocolVersion: 1)
    }

    public func newSession(cwd: String) async throws -> ACPNewSessionResult {
        ACPNewSessionResult(sessionID: session, currentModelID: nil, modelIDs: [])
    }

    public func setModel(sessionID: String, model: String, configID: String) async throws -> ACPConfigOptionResult {
        ACPConfigOptionResult(currentModelID: nil, modelIDs: [])
    }

    public func prompt(sessionID: String, text: String, attachments: [String], turnID: UUID) async throws -> ACPPromptResult {
        guard !closed, sessionID == session, activeTurn == nil else { throw ACPDecodeError.malformed("Claude Code is busy or disconnected.") }
        let safe = RedactingPrompt.make(text: text, attachments: attachments, redactor: redactor)
        let message = safe.messages.map(\.content).joined(separator: "\n\n")
        activeTurn = turnID
        sawDelta = false
        interrupted = false
        try await send([
            "type": .string("user"), "session_id": .string(""),
            "message": .object(["role": .string("user"), "content": .string(message)]),
            "parent_tool_use_id": .null,
        ])
        return ACPPromptResult(stopReason: "")
    }

    public func cancel(sessionID: String) async throws {
        guard sessionID == session, activeTurn != nil else { return }
        interrupted = true
        try await send([
            "type": .string("control_request"), "request_id": .string(UUID().uuidString),
            "request": .object(["subtype": .string("interrupt")]),
        ])
    }

    public func respond(to request: ACPPermissionRequest, optionID: String) async throws {}
    public func deny(_ request: ACPPermissionRequest) async throws {}

    public func stop() {
        finish()
        reader?.cancel()
    }

    private func send(_ payload: [String: JSONValue]) async throws {
        try await transport.send(JSONRPCMessage(jsonrpc: nil, params: .object(payload)))
    }

    private func readLoop() async {
        do {
            while !Task.isCancelled {
                if let payload = try await transport.receiveNext().params { handle(payload) }
            }
        } catch {
            if !closed { output.yield(.disconnected(message: redactor.redact(error.localizedDescription))) }
            finish()
        }
    }

    private func handle(_ payload: JSONValue) {
        guard let activeTurn else { return }
        switch payload["type"]?.string {
        case "stream_event":
            if let text = payload["event"]?["delta"]?["text"]?.string, !text.isEmpty {
                sawDelta = true
                reply(text, turn: activeTurn)
            }
        case "assistant" where !sawDelta:
            for item in payload["message"]?["content"]?.array ?? [] {
                if let text = item["text"]?.string { reply(text, turn: activeTurn) }
            }
        case "result":
            if payload["is_error"]?.bool == true, !interrupted, !sawDelta {
                if let message = payload["result"]?.string { reply(message, turn: activeTurn) }
                else if let messages = payload["errors"]?.array?.compactMap(\.string), !messages.isEmpty {
                    reply(messages.joined(separator: "\n"), turn: activeTurn)
                }
            }
            let reason = interrupted ? "cancelled" : payload["is_error"]?.bool == true ? "failed" : "end_turn"
            output.yield(.turnEnded(turnID: activeTurn, result: .init(stopReason: reason)))
            self.activeTurn = nil
        default:
            break
        }
    }

    private func reply(_ text: String, turn: UUID) {
        output.yield(.update(turnID: turn, .init(sessionID: session, update: .agentMessageChunk(messageID: nil, text: text))))
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        output.finish()
    }
}
