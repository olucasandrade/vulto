import Foundation
import XCTest
@testable import VultoAgent
import VultoCore
@testable import VultoSecrets

final class AgentTests: XCTestCase {
    func testChatContextIncludesRecentRedactedTerminalActivityOnly() {
        let blocks = [
            CommandBlock(command: "npm install", cwd: "/repo", result: .init(exitStatus: 127, output: "missing npm token=secret-value")),
            CommandBlock(command: "printenv", cwd: "/repo", result: .init(exitStatus: 0, output: "UNFILTERED_ENVIRONMENT")),
            CommandBlock(command: "cat ~/.zsh_history", cwd: "/repo", result: .init(exitStatus: 0, output: "FULL_HISTORY")),
            CommandBlock(command: "cat .env", cwd: "/repo", result: .init(exitStatus: 0, output: "RAW_DOTENV")),
            CommandBlock(command: "older", cwd: "/repo", result: .init(exitStatus: 0, output: "OLDER_OUTPUT")),
            CommandBlock(command: "elsewhere", cwd: "/other"),
        ]
        let context = RedactingPrompt.terminalContext(cwd: "/repo", blocks: blocks, redactor: SecretRedactor())
        XCTAssertTrue(context.contains("Working directory: /repo"))
        XCTAssertTrue(context.contains("[exit 127] npm install"))
        XCTAssertTrue(context.contains("missing npm [REDACTED]"))
        for forbidden in ["secret-value", "UNFILTERED_ENVIRONMENT", "FULL_HISTORY", "RAW_DOTENV", "OLDER_OUTPUT", "elsewhere"] {
            XCTAssertFalse(context.contains(forbidden))
        }
    }

    func testReplyCommandsOfferOnlyCompleteActionLines() {
        let markdown = """
        Run `ls -a` to inspect the directory.
        Try the following:
        ```sh
        git status
        npm ci
        ```
        ```console
        $ git status
        On branch main
        $ pwd
        ```
        ```python
        print("sample")
        ```
        ```bash
        export TOKEN=some-secret
        ```
        ```sh
        if true; then
          echo inside the condition
        fi
        ```
        ```sh
        incomplete
        """
        XCTAssertEqual(ReplyCommands.extract(from: markdown), ["ls -a", "git status", "npm ci", "pwd"])
        XCTAssertFalse(ReplyCommands.isInsertable("echo hi\n"))
    }

    func testOpenCodeGoUsageDecodesOnlyReportedValidWindows() throws {
        let response = Data(#"{"usage":{"rolling":{"percent":30},"weekly":{"percent":100},"monthly":{"percent":101}}}"#.utf8)
        let usage = HTTPProvider.decodeOpenCodeGoUsage(try JSONDecoder().decode(JSONValue.self, from: response))
        XCTAssertEqual(usage.map(\.remainingPercent), [70, 0])
        XCTAssertEqual(usage.map(\.durationMinutes), [300, 10_080])
    }

    func testCodexPlanUsageUsesReportedWindowsAndIgnoresUnknownValues() throws {
        let response = Data("""
        {"rateLimits":{"primary":{"usedPercent":99}},
         "rateLimitsByLimitId":{
           "codex":{"limitName":"Codex","planType":"plus",
                    "primary":{"usedPercent":22.5,"windowDurationMins":300},
                    "secondary":{"usedPercent":104,"windowDurationMins":10080}},
           "unknown":{"primary":{"usedPercent":null},"secondary":null}}}
        """.utf8)
        let windows = CodexAppServerClient.decodePlanUsage(try JSONDecoder().decode(JSONValue.self, from: response))
        XCTAssertEqual(windows, [
            .init(id: "codex/primary", name: "Codex", plan: "plus", durationMinutes: 300, remainingPercent: 77.5),
            .init(id: "codex/secondary", name: "Codex", plan: "plus", durationMinutes: 10080, remainingPercent: 0),
        ])
        let legacy = Data(#"{"rateLimits":{"primary":{"usedPercent":-1}},"rateLimitsByLimitId":null}"#.utf8)
        XCTAssertEqual(CodexAppServerClient.decodePlanUsage(try JSONDecoder().decode(JSONValue.self, from: legacy)), [
            .init(id: "codex/primary", name: "Codex", plan: nil, durationMinutes: nil, remainingPercent: 100),
        ])
    }

    func testCommandCompletionUsesBoundedRedactedContext() throws {
        let redactor = SecretRedactor(extraLiterals: ["test-private-value"])
        let commands = [
            CommandBlock(command: "git commit -m 'test-private-value'", cwd: "/repo", result: .init(exitStatus: 0, output: "unshared-output")),
            CommandBlock(command: "wrong-directory", cwd: "/else", result: .init(exitStatus: 1, output: "")),
            CommandBlock(command: "still-running", cwd: "/repo"),
        ] + (1...5).map { (index: Int) in
            CommandBlock(command: "echo command-\(index)", cwd: "/repo", result: .init(exitStatus: index, output: ""))
        }
        let messages = try XCTUnwrap(RedactingPrompt.commandCompletion(prefix: "", cwd: "/repo", blocks: commands, redactor: redactor))
        let context = try XCTUnwrap(messages.last?.content)
        XCTAssertTrue(context.contains("[exit 0] git commit -m '[REDACTED]'"))
        XCTAssertTrue(context.contains("[exit 3] echo command-3"), context)
        for excluded in ["test-private-value", "command-4", "wrong-directory", "still-running", "unshared-output"] {
            XCTAssertFalse(context.contains(excluded))
        }
        let empty = try XCTUnwrap(RedactingPrompt.commandCompletion(
            prefix: "", cwd: "/empty", blocks: commands, redactor: redactor
        ))
        XCTAssertEqual(empty.last?.content, "Directory: /empty\nRecent commands:\n\nCommand prefix: ")
        XCTAssertNil(RedactingPrompt.commandCompletion(prefix: "echo test-private-value", cwd: "/repo", blocks: commands, redactor: redactor))
    }

    func testACPModelCatalogUsesCategoryAndGroupedValues() throws {
        let data = Data("""
        {"sessionId":"custom","configOptions":[{"id":"engine","category":"model","currentValue":"b",
          "options":[{"group":"standard","options":[{"value":"a","name":"Small"},{"value":"b","name":"Large"}]}]}]}
        """.utf8)
        let session = try ACPMessages.newSessionResult(from: JSONDecoder().decode(JSONValue.self, from: data))
        XCTAssertEqual(session.modelConfigID, "engine")
        XCTAssertEqual(session.currentModelID, "b")
        XCTAssertEqual(session.modelIDs, ["a", "b"])
        XCTAssertEqual(session.modelNames["a"], "Small")
    }

    func testModelUsageParsesAndPersistsReportedTokens() throws {
        let events = HTTPProvider.parseSSE("""
        data: {"choices":[],"usage":{"prompt_tokens":17,"completion_tokens":3}}
        data: [DONE]
        """)
        let tokens = ModelTokenUsage(input: 17, output: 3)
        XCTAssertEqual(events, [.usage(tokens), .done])
        let groq = #"data: {"usage":null,"x_groq":{"usage":{"prompt_tokens":17,"completion_tokens":3}}}"#
        XCTAssertEqual(HTTPProvider.parseSSE(groq), [.usage(tokens)])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("usage.json")
        let store = ModelUsageStore(url: url)
        XCTAssertTrue(try store.snapshot().isEmpty)
        try store.record(id: "http/a", name: "Model", tokens: tokens)
        try store.record(id: "http/a", name: "Model")
        try store.record(id: "acp/b", name: "Agent")
        let snapshots = try ModelUsageStore(url: url).snapshot()
        let model = try XCTUnwrap(snapshots.first { $0.id == "http/a" })
        XCTAssertEqual(model.requests, 2)
        XCTAssertEqual(model.requestsWithTokenCounts, 1)
        XCTAssertEqual(model.inputTokens, 17)
        XCTAssertEqual(model.outputTokens, 3)
        XCTAssertEqual(snapshots.count, 2)
        try store.reset()
        XCTAssertTrue(try store.snapshot().isEmpty)
    }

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

    func testCodexUsesExistingAccountAndRequiresApproval() async throws {
        let transport = MemoryTransport()
        let client = CodexAppServerClient(transport: transport)
        let setup = Task { try await client.initialize(clientName: "Vulto", clientVersion: "0") }
        let initialize = await transport.nextSent()
        XCTAssertEqual(initialize.method, "initialize")
        XCTAssertNil(initialize.jsonrpc)
        await transport.enqueue(.init(id: initialize.id, result: .object([:])))
        let initialized = await transport.nextSent()
        XCTAssertEqual(initialized.method, "initialized")
        let account = await transport.nextSent()
        XCTAssertEqual(account.method, "account/read")
        XCTAssertEqual(account.params?["refreshToken"]?.bool, false)
        await transport.enqueue(.init(id: account.id, result: .object([
            "account": .object(["type": .string("chatgpt")]), "requiresOpenaiAuth": .bool(true),
        ])))
        _ = try await setup.value

        let session = Task { try await client.newSession(cwd: "/fixture") }
        let list = await transport.nextSent()
        XCTAssertEqual(list.method, "model/list")
        await transport.enqueue(.init(id: list.id, result: .object(["data": .array([])])))
        let start = await transport.nextSent()
        XCTAssertEqual(start.method, "thread/start")
        XCTAssertEqual(start.params?["sandbox"]?.string, "read-only")
        XCTAssertEqual(start.params?["approvalPolicy"]?.string, "on-request")
        await transport.enqueue(.init(id: start.id, result: .object(["thread": .object(["id": .string("t1")])])))
        _ = try await session.value

        let id = UUID()
        let turn = Task { try await client.prompt(sessionID: "t1", text: "hello", attachments: [], turnID: id) }
        let request = await transport.nextSent()
        XCTAssertEqual(request.method, "turn/start")
        await transport.enqueue(.init(id: request.id, result: .object(["turn": .object(["id": .string("r1")])])))
        _ = try await turn.value
        let approval = JSONRPCID.number(42)
        await transport.enqueue(.init(id: approval, method: "item/commandExecution/requestApproval", params: .object([
            "threadId": .string("t1"), "turnId": .string("r1"), "command": .string("pwd"),
        ])))
        var events = client.events.makeAsyncIterator()
        guard case .permission(let permission) = await events.next() else {
            XCTFail("Expected visible approval")
            await client.stop()
            return
        }
        XCTAssertEqual(permission.id, approval)
        try await client.deny(permission)
        let denied = await transport.nextSent()
        XCTAssertEqual(denied.result?["decision"]?.string, "decline")
        await transport.enqueue(.init(method: "turn/completed", params: .object([
            "threadId": .string("t1"), "turn": .object(["id": .string("r1"), "status": .string("completed")]),
        ])))
        guard case .turnEnded(let completed, let result) = await events.next() else {
            XCTFail("Expected a completed turn")
            await client.stop()
            return
        }
        XCTAssertEqual(completed, id)
        XCTAssertEqual(result.stopReason, "end_turn")
        await client.stop()
    }

    func testClaudePrintRedactsAndStreamsWithoutDuplicateText() async throws {
        let transport = MemoryTransport()
        let client = ClaudePrintClient(transport: transport, redactor: SecretRedactor(extraLiterals: ["fixture-secret"]))
        _ = try await client.initialize(clientName: "Vulto", clientVersion: "0")
        let session = try await client.newSession(cwd: "/fixture")
        let id = UUID()
        _ = try await client.prompt(sessionID: session.sessionID, text: "inspect fixture-secret", attachments: [], turnID: id)
        let request = await transport.nextSent()
        XCTAssertEqual(request.params?["message"]?["content"]?.string, "inspect [REDACTED]")
        await transport.enqueue(.init(params: .object([
            "type": .string("stream_event"), "event": .object(["delta": .object(["text": .string("hello")])]),
        ])))
        await transport.enqueue(.init(params: .object([
            "type": .string("assistant"), "message": .object(["content": .array([.object(["text": .string("hello")])])]),
        ])))
        await transport.enqueue(.init(params: .object(["type": .string("result"), "is_error": .bool(false)])))
        var events = client.events.makeAsyncIterator()
        guard case .update(let updateID, let note) = await events.next() else {
            XCTFail("Expected streamed text")
            await client.stop()
            return
        }
        XCTAssertEqual(updateID, id)
        XCTAssertEqual(note.update, .agentMessageChunk(messageID: nil, text: "hello"))
        guard case .turnEnded(let completed, _) = await events.next() else {
            XCTFail("Expected a completed turn without duplicate chunks")
            await client.stop()
            return
        }
        XCTAssertEqual(completed, id)
        await client.stop()
    }

    func testACPInitializeRoundTrip() async throws {
        let transport = MemoryTransport()
        let client = ACPClient(transport: transport)
        await client.start()
        let pending = Task { try await client.initialize(clientName: "Vulto", clientVersion: "0.0.1") }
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
        await client.stop()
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
        await client.stop()
    }

    func testProcessTransportDeliversShortLineWhileChildIsRunning() async throws {
        let transport = ProcessTransport(
            executable: "/bin/sh",
            arguments: ["-c", #"printf '%s\n' '{"jsonrpc":"2.0","method":"ready"}'; IFS= read -r line"#]
        )
        try await transport.start()
        let timeout = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { await transport.stop() }
        }
        defer { timeout.cancel() }
        let message = try await transport.receiveNext()
        XCTAssertEqual(message.method, "ready")
        await transport.stop()
    }

    func testACPWorkspaceReadsRedactedTextAndRequiresWriteApproval() async throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let source = workspace.appendingPathComponent("source.txt")
        let destination = workspace.appendingPathComponent("output.txt")
        try "first\ntoken=abcdefgh1234\nthird".write(to: source, atomically: true, encoding: .utf8)
        let transport = MemoryTransport()
        let client = ACPClient(transport: transport)
        var events = client.events.makeAsyncIterator()

        let sessionTask = Task { try await client.newSession(cwd: workspace.path) }
        let sessionRequest = await transport.nextSent()
        await transport.enqueue(JSONRPCMessage(id: sessionRequest.id, result: .object(["sessionId": .string("test")])))
        _ = try await sessionTask.value

        await transport.enqueue(JSONRPCMessage(
            id: .number(21), method: "fs/read_text_file",
            params: .object(["sessionId": .string("test"), "path": .string(source.path), "line": .int(2), "limit": .int(1)])
        ))
        let read = await transport.nextSent()
        XCTAssertEqual(read.result?["content"]?.string, "[REDACTED]")

        let turnID = UUID()
        let prompt = Task { try await client.prompt(sessionID: "test", text: "hello", turnID: turnID) }
        let promptRequest = await transport.nextSent()
        await transport.enqueue(JSONRPCMessage(
            id: .number(22), method: "fs/write_text_file",
            params: .object(["sessionId": .string("test"), "path": .string(destination.path), "content": .string("approved")])
        ))
        guard case .permission(let permission) = await events.next() else {
            return XCTFail("Expected a pending file approval")
        }
        XCTAssertEqual(permission.id, .number(22))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        try await client.respond(to: permission, optionID: "once")
        let written = await transport.nextSent()
        XCTAssertEqual(written.result, .object([:]))
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "approved")

        await transport.enqueue(JSONRPCMessage(id: promptRequest.id, result: .object(["stopReason": .string("end_turn")])))
        guard case .turnEnded(let finishedID, _) = await events.next() else {
            return XCTFail("Expected the ordered end of the turn")
        }
        XCTAssertEqual(finishedID, turnID)
        _ = try await prompt.value
        await client.stop()
        await transport.fail(CancellationError())
    }

    func testACPWorkspaceRejectsOutsideAndProtectedFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let workspace = directory.appendingPathComponent("workspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let outside = directory.appendingPathComponent("outside")
        try "outside".write(to: outside, atomically: true, encoding: .utf8)
        let link = workspace.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let scope = ACPWorkspace(cwd: workspace.path)
        XCTAssertThrowsError(try scope.resolve(link.path))
        XCTAssertThrowsError(try scope.resolve(workspace.appendingPathComponent(".env.local").path))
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

    func testCommitPromptRedactsDiffBeforeTruncation() throws {
        let token = "sk-12345678901234567890123456"
        let diff = "+AWS_SECRET_ACCESS_KEY=example-aws-secret-987654321\n+print(\"" + token + "\")\n"
        let full = diff + String(repeating: "x", count: CommitMessage.diffLimit + 1)
        let request = try XCTUnwrap(CommitMessage.make(stagedDiff: full))
        XCTAssertTrue(request.truncated)
        XCTAssertTrue(request.text.contains(SecretRedactor.placeholder))
        XCTAssertTrue(request.text.contains("truncated"))
        XCTAssertFalse(request.text.contains(token))
        XCTAssertFalse(request.text.contains("example-aws-secret-987654321"))
        XCTAssertNil(CommitMessage.make(stagedDiff: "   "))
        XCTAssertEqual(CommitMessage.subject(from: "```\nFix the build\n```"), "Fix the build")
    }

    func testACPWireRedactsAttachedOutput() async throws {
        let transport = MemoryTransport()
        let client = ACPClient(transport: transport, redactor: SecretRedactor(extraLiterals: ["example-exported-value"]))
        let pending = Task {
            try await client.prompt(sessionID: "test", text: "Explain", attachments: ["Output: example-exported-value"])
        }
        let sent = await transport.nextSent()
        XCTAssertEqual(sent.params?["prompt"]?.array?.map { $0["text"]?.string }, ["Explain", "Output: [REDACTED]"])
        await transport.enqueue(JSONRPCMessage(id: sent.id, result: .object(["stopReason": .string("end_turn")])))
        _ = try await pending.value
        await client.stop()
    }

    func testRedactingPromptExtractsSensitiveEnvironmentValues() {
        let body = RedactingPrompt.make(
            text: "some-secret-value stays hidden; ordinary-value stays",
            environment: ["AWS_SECRET_ACCESS_KEY": "some-secret-value", "EDITOR": "ordinary-value"]
        )
        XCTAssertEqual(body.messages.first?.content, "[REDACTED] stays hidden; ordinary-value stays")
        XCTAssertTrue(body.didRedact)
    }

    func testVerifiedProviderRoutesAndHTTPModelGuard() throws {
        let gemini = try XCTUnwrap(HTTPPresets.named("gemini"))
        let deepSeek = try XCTUnwrap(HTTPPresets.named("deepseek"))
        XCTAssertEqual(gemini.chatCompletionsURL.absoluteString, "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")
        XCTAssertEqual(deepSeek.chatCompletionsURL.absoluteString, "https://api.deepseek.com/chat/completions")

        let secrets = InMemorySecretStore()
        let provider = HTTPProvider(preset: gemini, secrets: secrets)
        XCTAssertEqual(provider.classify(status: 401, body: ""), .rejectedKey)
        XCTAssertThrowsError(try provider.makeRequest(body: ChatCompletionBody(
            model: "opencode/big-pickle", messages: [], stream: true
        ))) { XCTAssertEqual($0 as? HTTPProviderError, .freeOpenCodeModel) }
        XCTAssertThrowsError(try provider.makeRequest(body: ChatCompletionBody(
            model: "deepseek-v4.1-flash-free", messages: [], stream: true
        ))) { XCTAssertEqual($0 as? HTTPProviderError, .freeOpenCodeModel) }

        let remote = try XCTUnwrap(URL(string: "http://example.com/v1"))
        let local = try XCTUnwrap(URL(string: "http://127.0.0.1:39999/v1"))
        XCTAssertThrowsError(try HTTPProvider.validateEndpoint(remote))
        XCTAssertNoThrow(try HTTPProvider.validateEndpoint(local))
    }

    func testRequestRedactsKeyFromMessagesAndProtectsAuthorization() throws {
        let store = InMemorySecretStore()
        let key = "synthetic-key-12345"
        try store.save(account: "test", secret: key)
        let preset = HTTPProviderPreset(
            id: "test", displayName: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.com/v1/")),
            keychainAccount: "test", extraHeaders: ["Authorization": "wrong", "User-Agent": "opencode/invalid"]
        )
        let request = try HTTPProvider(preset: preset, secrets: store).makeRequest(body: ChatCompletionBody(
            model: "chat-model", messages: [ChatMessage(role: "user", content: "Please explain " + key)], stream: true
        ))
        let payload = try JSONDecoder().decode(ChatCompletionBody.self, from: XCTUnwrap(request.httpBody))
        XCTAssertEqual(payload.messages.first?.content, "Please explain [REDACTED]")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + key)
        XCTAssertNil(request.value(forHTTPHeaderField: "User-Agent"))
        XCTAssertEqual(request.url?.absoluteString, "https://example.com/v1/chat/completions")
    }

    func testFilePreferencesSurviveReopenAndAreScopedByDirectory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("model-preferences.json")
        let preferences = FileModelPreferenceStore(url: url)
        preferences.setLastModelID("http/provider/one", projectDirectory: "/one")
        preferences.setLastModelID("opencode/big-pickle", projectDirectory: "/two")
        let reopened = FileModelPreferenceStore(url: url)
        XCTAssertEqual(reopened.lastModelID(projectDirectory: "/one"), "http/provider/one")
        XCTAssertEqual(reopened.lastModelID(projectDirectory: "/two"), "opencode/big-pickle")
        XCTAssertNil(reopened.lastModelID(projectDirectory: "/three"))
        try reopened.reset()
        try reopened.reset()
        XCTAssertNil(preferences.lastModelID(projectDirectory: "/one"))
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

    func testProcessTransportDecodesMultilineCommandStatus() async throws {
        let transport = ProcessTransport(
            executable: "/bin/sh", arguments: ["-c", "printf '%s\\n' '{' '  \"isAuthenticated\":true' '}'"],
            wireFormat: .commandJSON
        )
        try await transport.start()
        let response = try await transport.receiveNext()
        XCTAssertEqual(response.result?["isAuthenticated"]?.bool, true)
        await transport.stop()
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
