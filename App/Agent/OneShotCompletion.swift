import Foundation
import RaioAgent
import RaioCore
import RaioSecrets

@MainActor
struct OneShotCompletion {
    let registry: ModelRegistry
    let custom: HTTPProviderPreset?
    let secrets: any SecretStore

    func preset(for model: ModelDescriptor) -> HTTPProviderPreset? {
        guard let id = model.presetID else { return nil }
        return id == "custom" ? custom : HTTPPresets.named(id)
    }

    func complete(
        model: ModelDescriptor,
        messages: [ChatMessage],
        onDelta: (String) -> Void
    ) async throws {
        let redactor = Self.redactor(secrets: secrets, customAccount: custom?.keychainAccount)
        do {
            try await stream(model: model, messages: messages, redactor: redactor, onDelta: onDelta)
        } catch let error as HTTPProviderError {
            guard let id = registry.fallback(after: model.id, status: error.statusCode),
                  let fallback = registry.model(id: id), fallback.backend == .http
            else { throw error }
            try await stream(model: fallback, messages: messages, redactor: redactor, onDelta: onDelta)
        }
    }

    private func stream(
        model: ModelDescriptor,
        messages: [ChatMessage],
        redactor: SecretRedactor,
        onDelta: (String) -> Void
    ) async throws {
        guard let preset = preset(for: model) else { throw HTTPProviderError.invalidEndpoint }
        let provider = HTTPProvider(preset: preset, secrets: secrets)
        let body = ChatCompletionBody(model: model.wireModelID, messages: messages, stream: true)
        let trackUsage = AgentSession.usageEnabled
        var usage: ModelTokenUsage?
        defer {
            if trackUsage { AgentSession.recordUsage(model, tokens: usage) }
        }
        for try await event in provider.complete(body: body, redactor: redactor) {
            try Task.checkCancellation()
            switch event {
            case .delta(let text): onDelta(text)
            case .usage(let tokens): usage = tokens
            default: break
            }
        }
    }

    static func redactor(secrets: any SecretStore, customAccount: String? = nil) -> SecretRedactor {
        let accounts = HTTPPresets.all.map(\.keychainAccount) + [customAccount ?? KeychainAccount.custom]
        let literals = accounts.compactMap { try? secrets.load(account: $0) }
        return SecretRedactor(extraLiterals: literals).includingEnvironment()
    }

    static let defaults: [ModelDescriptor] = [
        descriptor("OpenRouter Auto", preset: "openrouter", model: "openrouter/auto", fallback: "openrouter/free"),
        descriptor("OpenRouter Free Router", preset: "openrouter", model: "openrouter/free"),
        descriptor("GPT OSS 20B", preset: "groq", model: "openai/gpt-oss-20b", fallback: "openai/gpt-oss-120b"),
        descriptor("GPT OSS 120B", preset: "groq", model: "openai/gpt-oss-120b"),
        descriptor("Gemini 4 Hydrogen", preset: "gemini", model: "gemini-4-hydrogen"),
        descriptor("DeepSeek Flash", preset: "deepseek", model: "deepseek-flash", fallback: "deepseek-v4-pro"),
        descriptor("DeepSeek V4 Pro", preset: "deepseek", model: "deepseek-v4-pro"),
        descriptor("Kimi K3", preset: "opencode", model: "kimi-k3"),
    ]

    static func descriptor(
        _ name: String, preset: String, model: String, fallback: String? = nil
    ) -> ModelDescriptor {
        let prefix = "http/\(preset)/"
        return ModelDescriptor(
            id: prefix + model, displayName: name, backend: .http, presetID: preset, badge: .key,
            fallbackIDs: fallback.map { [prefix + $0] } ?? [], requestModelID: model
        )
    }

    static func customPreset(baseURL: URL) -> HTTPProviderPreset {
        HTTPProviderPreset(
            id: "custom", displayName: "Custom", baseURL: baseURL,
            keychainAccount: KeychainAccount.customProvider(baseURL.absoluteString)
        )
    }
}
