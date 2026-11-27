import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import VultoCore
import VultoSecrets

public struct HTTPProviderPreset: Equatable, Sendable, Identifiable {
    public var id: String
    public var displayName: String
    public var baseURL: URL
    public var keychainAccount: String
    /// When set, model ids with this suffix are badged Free. OpenRouter uses `:free`.
    public var freeModelSuffix: String?
    public var extraHeaders: [String: String]

    public init(
        id: String,
        displayName: String,
        baseURL: URL,
        keychainAccount: String,
        freeModelSuffix: String? = nil,
        extraHeaders: [String: String] = [:]
    ) {
        self.id = id
        self.displayName = displayName
        self.baseURL = baseURL
        self.keychainAccount = keychainAccount
        self.freeModelSuffix = freeModelSuffix
        self.extraHeaders = extraHeaders
    }

    public var chatCompletionsURL: URL {
        baseURL.appendingPathComponent("chat").appendingPathComponent("completions")
    }
}

public enum HTTPPresets {
    /// Base URLs checked against provider docs on 2026-11-26.
    /// OpenCode's URL is the paid/Go OpenAI-compatible endpoint. Free Zen models
    /// are not called through this preset.
    public static let all: [HTTPProviderPreset] = [
        HTTPProviderPreset(
            id: "openrouter",
            displayName: "OpenRouter",
            baseURL: StaticURL.make("https://openrouter.ai/api/v1"),
            keychainAccount: KeychainAccount.openRouter,
            freeModelSuffix: ":free",
            extraHeaders: ["X-OpenRouter-Title": "Vulto"]
        ),
        HTTPProviderPreset(
            id: "groq",
            displayName: "Groq",
            baseURL: StaticURL.make("https://api.groq.com/openai/v1"),
            keychainAccount: KeychainAccount.groq
        ),
        HTTPProviderPreset(
            id: "gemini",
            displayName: "Gemini API",
            baseURL: StaticURL.make("https://generativelanguage.googleapis.com/v1beta/openai"),
            keychainAccount: KeychainAccount.gemini
        ),
        HTTPProviderPreset(
            id: "deepseek",
            displayName: "DeepSeek",
            baseURL: StaticURL.make("https://api.deepseek.com"),
            keychainAccount: KeychainAccount.deepSeek
        ),
        HTTPProviderPreset(
            id: "opencode",
            displayName: "OpenCode paid",
            baseURL: StaticURL.make("https://opencode.ai/inference/openai/v1"),
            keychainAccount: KeychainAccount.openCode
        ),
    ]

    public static func named(_ id: String) -> HTTPProviderPreset? {
        all.first { $0.id == id }
    }
}

public struct ChatMessage: Codable, Equatable, Sendable {
    public var role: String
    public var content: String

    public init(role: String, content: String) {
        self.role = role
        self.content = content
    }
}

public struct ChatCompletionBody: Codable, Equatable, Sendable {
    public var model: String
    public var messages: [ChatMessage]
    public var stream: Bool
    public var temperature: Double?

    public init(model: String, messages: [ChatMessage], stream: Bool, temperature: Double? = nil) {
        self.model = model
        self.messages = messages
        self.stream = stream
        self.temperature = temperature
    }
}

public enum HTTPChatEvent: Equatable, Sendable {
    case delta(String)
    case toolCall(id: String, name: String, arguments: String)
    case usage(ModelTokenUsage)
    case done
}

public enum HTTPProviderError: LocalizedError, Equatable, Sendable {
    case missingKey(account: String)
    case rejectedKey
    case invalidEndpoint
    case freeOpenCodeModel
    case invalidStream
    case status(Int, body: String)
    case rateLimited(body: String)

    public var errorDescription: String? {
        switch self {
        case .missingKey: "Add an API key for this provider."
        case .rejectedKey: "The provider rejected the API key."
        case .invalidEndpoint: "Use an HTTPS base URL or a local HTTP endpoint."
        case .freeOpenCodeModel: "Choose this free model under OpenCode."
        case .invalidStream: "The endpoint did not return a chat completion."
        case .status(let code, _): "The provider returned HTTP \(code)."
        case .rateLimited: "The provider is rate limited. Try again shortly."
        }
    }

    public var statusCode: Int? {
        switch self {
        case .rejectedKey: 401
        case .rateLimited: 429
        case .status(let code, _): code
        default: nil
        }
    }
}

public struct HTTPProvider: Sendable {
    public var preset: HTTPProviderPreset
    public var secrets: any SecretStore

    public init(preset: HTTPProviderPreset, secrets: any SecretStore) {
        self.preset = preset
        self.secrets = secrets
    }

    public func makeRequest(
        body: ChatCompletionBody,
        redactor: SecretRedactor = SecretRedactor()
    ) throws -> URLRequest {
        try Self.validateEndpoint(preset.baseURL)
        let model = body.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if Self.isFreeOpenCodeModel(model) {
            throw HTTPProviderError.freeOpenCodeModel
        }
        guard let key = try secrets.load(account: preset.keychainAccount), !key.isEmpty else {
            throw HTTPProviderError.missingKey(account: preset.keychainAccount)
        }
        var request = URLRequest(url: preset.chatCompletionsURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        for (header, value) in preset.extraHeaders {
            let name = header.lowercased()
            if ["authorization", "host", "content-type"].contains(name) { continue }
            if name == "user-agent", value.lowercased().contains("opencode/") { continue }
            request.setValue(value, forHTTPHeaderField: header)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var safeBody = body
        let secrets = SecretRedactor(extraLiterals: redactor.extraLiterals + [key])
        safeBody.messages = RedactingPrompt.make(messages: body.messages, redactor: secrets).messages
        request.httpBody = try encoder.encode(safeBody)
        return request
    }

    public func classify(status: Int, body: String) -> HTTPProviderError {
        if status == 401 { return .rejectedKey }
        if status == 429 {
            return .rateLimited(body: body)
        }
        return .status(status, body: body)
    }

    public static func validateEndpoint(_ url: URL) throws {
        guard let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)),
              !(host == "opencode.ai" && url.path.lowercased().hasPrefix("/zen"))
        else { throw HTTPProviderError.invalidEndpoint }
    }

    public static func isFreeOpenCodeModel(_ id: String) -> Bool {
        let normalized = id.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let name = normalized.split(separator: "/").last
        return name == "big-pickle" || name?.hasSuffix("-free") == true
    }

    static func decodeOpenCodeGoUsage(_ response: JSONValue) -> [ProviderPlanUsage] {
        let windows: [(key: String, label: String, minutes: Int?)] = [
            ("rolling", "OpenCode Go", 300), ("weekly", "OpenCode Go", 10_080),
            ("monthly", "OpenCode Go · Monthly", nil),
        ]
        return windows.compactMap { window in
            guard let used = response["usage"]?[window.key]?["percent"]?.int, (0...100).contains(used) else { return nil }
            return ProviderPlanUsage(
                id: "opencode-go/" + window.key, name: window.label, plan: nil,
                durationMinutes: window.minutes, remainingPercent: Double(100 - used)
            )
        }
    }

    #if os(macOS)
    public func openCodeGoUsage(session: URLSession = .shared) async throws -> [ProviderPlanUsage] {
        guard preset.id == "opencode", preset.keychainAccount == KeychainAccount.openCode,
              let key = try secrets.load(account: KeychainAccount.openCode), !key.isEmpty
        else { return [] }
        var request = URLRequest(url: StaticURL.make("https://opencode.ai/inference/go/v1/usage"))
        request.timeoutInterval = 5
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        let (body, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return [] }
        return Self.decodeOpenCodeGoUsage(try JSONDecoder().decode(JSONValue.self, from: body))
    }
    #endif

    #if os(macOS)
    public func complete(
        body: ChatCompletionBody,
        session: URLSession = .shared,
        redactor: SecretRedactor = SecretRedactor()
    ) -> AsyncThrowingStream<HTTPChatEvent, any Error> {
        AsyncThrowingStream { continuation in
            let worker = Task {
                do {
                    var payload = body
                    payload.stream = true
                    let request = try makeRequest(body: payload, redactor: redactor)
                    let (bytes, response) = try await session.bytes(for: request, delegate: RejectRedirects())
                    guard let response = response as? HTTPURLResponse else { throw HTTPProviderError.invalidStream }
                    guard (200..<300).contains(response.statusCode) else {
                        // The response body may echo credentials or the prompt.
                        throw classify(status: response.statusCode, body: "")
                    }
                    var received = false
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        for event in Self.parseSSE(line) {
                            continuation.yield(event)
                            if event == .done {
                                continuation.finish()
                                return
                            }
                            received = true
                        }
                    }
                    guard received else { throw HTTPProviderError.invalidStream }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in worker.cancel() }
        }
    }
    #endif

    /// Parses an OpenAI-style server-sent event stream. Incomplete chunks are ignored.
    public static func parseSSE(_ text: String) -> [HTTPChatEvent] {
        var events: [HTTPChatEvent] = []
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" {
                events.append(.done)
                continue
            }
            guard let data = payload.data(using: .utf8),
                  let json = try? JSONDecoder().decode(JSONValue.self, from: data)
            else {
                continue
            }
            let usage = json["usage"]?.object ?? json["x_groq"]?["usage"]?.object
            if let input = usage?["prompt_tokens"]?.int, let output = usage?["completion_tokens"]?.int,
               input >= 0, output >= 0 {
                events.append(.usage(ModelTokenUsage(input: input, output: output)))
            }
            let choices = json["choices"]?.array ?? []
            for choice in choices {
                if let content = choice["delta"]?["content"]?.string, !content.isEmpty {
                    events.append(.delta(content))
                }
                let tools = choice["delta"]?["tool_calls"]?.array ?? []
                for tool in tools {
                    let function = tool["function"]
                    events.append(
                        .toolCall(
                            id: tool["id"]?.string ?? "",
                            name: function?["name"]?.string ?? "",
                            arguments: function?["arguments"]?.string ?? ""
                        )
                    )
                }
            }
        }
        return events
    }
}

#if os(macOS)
private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
#endif
