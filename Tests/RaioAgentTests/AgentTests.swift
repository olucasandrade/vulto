import Foundation
import XCTest
@testable import RaioAgent
@testable import RaioSecrets

final class AgentTests: XCTestCase {
    func testFramerSplitsChunksAndCRLF() throws {
        var framer = NewlineFramer()
        let first = try framer.append(Data("{\"jsonrpc\":\"2.0\",\"method\":\"session/update\"".utf8))
        XCTAssertTrue(first.isEmpty)
        let second = try framer.append(Data(",\"params\":{\"sessionId\":\"ses_1\"}}\r\n{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}\n".utf8))
        XCTAssertEqual(second.count, 2)
        XCTAssertEqual(second[0].method, "session/update")
        XCTAssertEqual(second[1].id, .number(1))
        XCTAssertTrue(second[1].isResponse)
    }

    func testEncodeRoundTrip() throws {
        let message = JSONRPCMessage(
            id: .string("abc"),
            method: "session/cancel",
            params: .object(["sessionId": .string("ses_1")])
        )
        let data = try NewlineFramer.encode(message)
        var framer = NewlineFramer()
        let decoded = try framer.append(data)
        XCTAssertEqual(decoded, [message])
    }

    func testCodexMessageOmitsJSONRPCVersion() throws {
        let raw = Data("{\"method\":\"initialized\"}\n".utf8)
        var framer = NewlineFramer()
        let messages = try framer.append(raw)
        XCTAssertEqual(messages.first?.method, "initialized")
        XCTAssertNil(messages.first?.jsonrpc)
    }

    func testSessionUpdateAndPermissionShapes() throws {
        let update = JSONValue.object([
            "sessionId": .string("ses_1"),
            "update": .object([
                "sessionUpdate": .string("agent_message_chunk"),
                "messageId": .string("msg_1"),
                "content": .object(["type": .string("text"), "text": .string("Hi")]),
            ]),
        ])
        let parsed = try XCTUnwrap(ACPMessages.sessionUpdate(from: update))
        XCTAssertEqual(parsed.update, .agentMessageChunk(messageID: "msg_1", text: "Hi"))

        let plan = JSONValue.object([
            "sessionId": .string("ses_1"),
            "update": .object([
                "sessionUpdate": .string("plan"),
                "entries": .array([
                    .object([
                        "content": .string("Read the file"),
                        "priority": .string("high"),
                        "status": .string("pending"),
                    ]),
                ]),
            ]),
        ])
        XCTAssertEqual(
            ACPMessages.sessionUpdate(from: plan)?.update,
            .plan(entries: [ACPPlanEntry(content: "Read the file", priority: "high", status: "pending")])
        )

        let permission = JSONValue.object([
            "sessionId": .string("ses_1"),
            "toolCall": .object(["toolCallId": .string("call_1"), "title": .string("Edit main.swift")]),
            "options": .array([
                .object([
                    "optionId": .string("once"),
                    "kind": .string("allow_once"),
                    "name": .string("Allow once"),
                ]),
            ]),
        ])
        let request = try XCTUnwrap(ACPMessages.permissionRequest(id: .number(7), params: permission))
        XCTAssertEqual(request.options.first?.kind, "allow_once")
        XCTAssertEqual(request.toolTitle, "Edit main.swift")
        XCTAssertEqual(
            ACPMessages.permissionResult(optionID: "once")["outcome"]?["optionId"]?.string,
            "once"
        )
    }

    func testACPInitializeRoundTrip() async throws {
        let transport = MemoryTransport()
        let client = ACPClient(transport: transport)
        await client.start()
        let pending = Task { try await client.initialize(clientName: "Raio", clientVersion: "0.0.1") }
        let sent = await transport.nextSent()
        XCTAssertEqual(sent.method, "initialize")
        XCTAssertEqual(sent.params?["protocolVersion"]?.int, 1)
        XCTAssertEqual(sent.params?["clientCapabilities"]?["fs"]?["readTextFile"]?.bool, true)
        let response = JSONRPCMessage(
            id: sent.id,
            result: .object([
                "protocolVersion": .int(1),
                "agentInfo": .object(["name": .string("opencode"), "version": .string("1.19.6")]),
            ])
        )
        await transport.enqueue(response)
        let result = try await pending.value
        XCTAssertEqual(result.protocolVersion, 1)
        XCTAssertEqual(result.agentInfo?.name, "opencode")
    }

    func testPromptCancelAndModelOption() async throws {
        let transport = MemoryTransport()
        let client = ACPClient(transport: transport)
        await client.start()
        let pending = Task {
            try await client.prompt(sessionID: "ses_1", text: "hello")
        }
        let sent = await transport.nextSent()
        XCTAssertEqual(sent.method, "session/prompt")
        XCTAssertEqual(sent.params?["prompt"]?.array?.first?["text"]?.string, "hello")
        await transport.enqueue(JSONRPCMessage(id: sent.id, result: .object(["stopReason": .string("end_turn")])))
        let result = try await pending.value
        XCTAssertEqual(result.stopReason, "end_turn")

        try await client.cancel(sessionID: "ses_1")
        let cancel = await transport.nextSent()
        XCTAssertNil(cancel.id)
        XCTAssertEqual(cancel.method, "session/cancel")

        let modelTask = Task { try await client.setModel(sessionID: "ses_1", model: "opencode/big-pickle") }
        let modelRequest = await transport.nextSent()
        XCTAssertEqual(modelRequest.method, "session/set_config_option")
        await transport.enqueue(
            JSONRPCMessage(
                id: modelRequest.id,
                result: .object([
                    "configOptions": .array([
                        .object([
                            "id": .string("model"),
                            "currentValue": .string("opencode/big-pickle"),
                            "options": .array([
                                .object(["value": .string("opencode/big-pickle")]),
                                .string("opencode/deepseek-v4.1-flash-free"),
                            ]),
                        ]),
                    ]),
                ])
            )
        )
        let model = try await modelTask.value
        XCTAssertEqual(model.currentModelID, "opencode/big-pickle")
        XCTAssertEqual(model.modelIDs.count, 2)
    }

    func testHTTPRequestAndSSE() throws {
        let secrets = InMemorySecretStore()
        try secrets.save(account: KeychainAccount.groq, secret: "gsk_test")
        let preset = try XCTUnwrap(HTTPPresets.named("groq"))
        let provider = HTTPProvider(preset: preset, secrets: secrets)
        let request = try provider.makeRequest(
            body: ChatCompletionBody(
                model: "llama-3.3-70b-versatile",
                messages: [ChatMessage(role: "user", content: "hi")],
                stream: true
            )
        )
        XCTAssertEqual(request.url?.absoluteString, "https://api.groq.com/openai/v1/chat/completions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer gsk_test")
        let events = HTTPProvider.parseSSE(
            """
            data: {"choices":[{"delta":{"content":"Hello"}}]}
            data: {"choices":[{"delta":{"tool_calls":[{"id":"c1","function":{"name":"pwd","arguments":"{}"}}]}}]}
            data: [DONE]
            """
        )
        XCTAssertEqual(events, [.delta("Hello"), .toolCall(id: "c1", name: "pwd", arguments: "{}"), .done])
        XCTAssertEqual(provider.classify(status: 429, body: "slow"), .rateLimited(body: "slow"))
    }

    func testMissingKeyDoesNotInventAHeader() throws {
        let provider = HTTPProvider(
            preset: try XCTUnwrap(HTTPPresets.named("openrouter")),
            secrets: InMemorySecretStore()
        )
        XCTAssertThrowsError(
            try provider.makeRequest(
                body: ChatCompletionBody(model: "openai/gpt-4o-mini:free", messages: [], stream: true)
            )
        ) { error in
            XCTAssertEqual(error as? HTTPProviderError, .missingKey(account: KeychainAccount.openRouter))
        }
        XCTAssertEqual(HTTPPresets.named("openrouter")?.freeModelSuffix, ":free")
        XCTAssertEqual(
            HTTPPresets.named("opencode")?.chatCompletionsURL.absoluteString,
            "https://opencode.ai/inference/openai/v1/chat/completions"
        )
    }

    func testRegistryFallbackAndMemory() {
        let registry = ModelRegistry.scaffoldDefaults()
        XCTAssertEqual(registry.rememberedOrDefault(projectDirectory: "/repo", defaultID: "opencode/big-pickle"), "opencode/big-pickle")
        registry.remember("opencode/deepseek-v4.1-flash-free", projectDirectory: "/repo")
        XCTAssertEqual(
            registry.rememberedOrDefault(projectDirectory: "/repo", defaultID: "opencode/big-pickle"),
            "opencode/deepseek-v4.1-flash-free"
        )
        XCTAssertEqual(registry.fallback(after: "opencode/big-pickle", status: 429), "opencode/deepseek-v4.1-flash-free")
        XCTAssertNil(registry.fallback(after: "opencode/big-pickle", status: 400))
        XCTAssertEqual(AgentCatalog.builtins.first { $0.id == "codex" }?.protocolKind, .codexAppServer)
        XCTAssertEqual(AgentCatalog.builtins.first { $0.id == "opencode" }?.arguments, ["acp"])
    }

    func testProcessTransportRejectsMissingBinary() async {
        let transport = ProcessTransport(executable: "/no/such/opencode", arguments: ["acp"])
        do {
            try await transport.start()
            XCTFail("expected missing executable")
        } catch let error as ProcessTransportError {
            XCTAssertEqual(error, .executableMissing("/no/such/opencode"))
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }
}
