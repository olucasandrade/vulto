import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RaioCore
import RaioSecrets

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
        var root = baseURL.absoluteString
        if root.hasSuffix("/") {
            root.removeLast()
        }
        return StaticURL.make(root + "/chat/completions")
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
            extraHeaders: ["X-OpenRouter-Title": "Raio"]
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
    case done
}

public enum HTTPProviderError: Error, Equatable, Sendable {
    case missingKey(account: String)
    case status(Int, body: String)
    case rateLimited(body: String)
}

public struct HTTPProvider: Sendable {
    public var preset: HTTPProviderPreset
    public var secrets: any SecretStore

    public init(preset: HTTPProviderPreset, secrets: any SecretStore) {
        self.preset = preset
        self.secrets = secrets
    }

    public func makeRequest(body: ChatCompletionBody) throws -> URLRequest {
        guard let key = try secrets.load(account: preset.keychainAccount), !key.isEmpty else {
            throw HTTPProviderError.missingKey(account: preset.keychainAccount)
        }
        var request = URLRequest(url: preset.chatCompletionsURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        for (header, value) in preset.extraHeaders {
            request.setValue(value, forHTTPHeaderField: header)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        request.httpBody = try encoder.encode(body)
        return request
    }

    public func classify(status: Int, body: String) -> HTTPProviderError {
        if status == 429 {
            return .rateLimited(body: body)
        }
        return .status(status, body: body)
    }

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
