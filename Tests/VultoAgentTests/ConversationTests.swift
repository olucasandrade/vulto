import Foundation
import VultoAgent
import VultoSecrets
import XCTest

final class ConversationTests: XCTestCase {
    func testACPListsPagesAndReplaysOnlySelectedConversation() async throws {
        let transport = MemoryTransport()
        let client = ACPClient(transport: transport, redactor: SecretRedactor(extraLiterals: ["fixture-private"]))
        let initialization = Task { try await client.initialize(clientName: "Vulto", clientVersion: "0") }
        let initialize = await transport.nextSent()
        await transport.enqueue(.init(id: initialize.id, result: .object([
            "protocolVersion": .int(1),
            "agentCapabilities": .object(["loadSession": .bool(true), "sessionCapabilities": .object(["list": .object([:])])]),
        ])))
        _ = try await initialization.value

        let listing = Task { try await client.listConversations() }
        let first = await transport.nextSent()
        XCTAssertEqual(first.method, "session/list")
        XCTAssertEqual(first.params, .object([:]))
        await transport.enqueue(.init(id: first.id, result: try json("""
        {"sessions":[{"sessionId":"saved","cwd":"/project","title":"Fixture","updatedAt":"2026-12-03T01:23:45.123Z"}],
         "nextCursor":"second"}
        """)))
        let second = await transport.nextSent()
        XCTAssertEqual(second.params?["cursor"]?.string, "second")
        await transport.enqueue(.init(id: second.id, result: try json("""
        {"sessions":[{"sessionId":"other","cwd":"/another"}]}
        """)))
        let conversations = try await listing.value
        XCTAssertEqual(conversations.map(\.id), ["saved", "other"])
        XCTAssertNotNil(conversations.first?.updatedAt)

        let loading = Task { try await client.loadConversation(id: "saved", cwd: "/project") }
        let load = await transport.nextSent()
        XCTAssertEqual(load.method, "session/load")
        XCTAssertEqual(load.params?["cwd"]?.string, "/project")
        for (id, role, text) in [
            ("other", "user_message_chunk", "Different conversation"),
            ("saved", "user_message_chunk", "Hello"),
            ("saved", "agent_message_chunk", "fixture-"),
            ("saved", "agent_message_chunk", "private"),
        ] {
            await transport.enqueue(.init(method: "session/update", params: .object([
                "sessionId": .string(id),
                "update": .object(["sessionUpdate": .string(role), "content": .object(["type": .string("text"), "text": .string(text)])]),
            ])))
        }
        await transport.enqueue(.init(id: load.id, result: .object([:])))
        let (session, transcript) = try await loading.value
        XCTAssertEqual(session.sessionID, "saved")
        XCTAssertEqual(transcript, [.init(role: .user, text: "Hello"), .init(role: .assistant, text: "[REDACTED]")])
        await client.stop()
    }

    func testCodexListsAndResumesSavedThreadWithExistingPermissionPolicy() async throws {
        let transport = MemoryTransport()
        let client = CodexAppServerClient(transport: transport)
        let initialization = Task { try await client.initialize(clientName: "Vulto", clientVersion: "0") }
        let initialize = await transport.nextSent()
        await transport.enqueue(.init(id: initialize.id, result: .object([:])))
        _ = await transport.nextSent()
        let account = await transport.nextSent()
        await transport.enqueue(.init(id: account.id, result: .object([:])))
        _ = try await initialization.value

        let listing = Task { try await client.listConversations() }
        let list = await transport.nextSent()
        XCTAssertEqual(list.method, "thread/list")
        XCTAssertTrue(list.params?["sourceKinds"]?.array?.contains(.string("appServer")) == true)
        await transport.enqueue(.init(id: list.id, result: try json("""
        {"data":[{"id":"saved","cwd":"/project","name":"Fixture","preview":"Hello","updatedAt":1760000000}],
         "nextCursor":null}
        """)))
        let conversations = try await listing.value
        XCTAssertEqual(conversations.first?.preview, "Hello")

        let loading = Task { try await client.loadConversation(id: "saved", cwd: "/project") }
        let models = await transport.nextSent()
        await transport.enqueue(.init(id: models.id, result: .object(["data": .array([])])))
        let resume = await transport.nextSent()
        XCTAssertEqual(resume.method, "thread/resume")
        XCTAssertEqual(resume.params?["threadId"]?.string, "saved")
        XCTAssertEqual(resume.params?["sandbox"]?.string, "read-only")
        XCTAssertEqual(resume.params?["approvalPolicy"]?.string, "on-request")
        await transport.enqueue(.init(id: resume.id, result: try json("""
        {"model":"fixture","thread":{"id":"saved","turns":[{"items":[
          {"type":"userMessage","content":[{"type":"text","text":"Hello"}]},
          {"type":"commandExecution","command":"pwd","aggregatedOutput":"private output"},
          {"type":"agentMessage","text":"Hi"}
        ]}]}}
        """)))
        let (session, transcript) = try await loading.value
        XCTAssertEqual(session.sessionID, "saved")
        XCTAssertEqual(transcript, [.init(role: .user, text: "Hello"), .init(role: .assistant, text: "Hi")])
        await client.stop()
        await transport.fail(CancellationError())
    }

    private func json(_ value: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(value.utf8))
    }
}
