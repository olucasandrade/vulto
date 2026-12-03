import Foundation
import VultoAgent
import VultoCore
import VultoSecrets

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
        for try await event in provider.complete(body: body, redactor: redactor) {
            try Task.checkCancellation()
            switch event {
            case .delta(let text): onDelta(text)
            default: break
            }
        }
    }

    static func fromFreeOpenCode(
        executable: String, path: String, messages: [ChatMessage], redactor: SecretRedactor
    ) async -> String? {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vulto-predict-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch { return nil }
        defer { try? FileManager.default.removeItem(at: directory) }

        let environment = [
            "PATH": path,
            "HOME": directory.path,
            "XDG_CONFIG_HOME": directory.path,
            "XDG_DATA_HOME": directory.path,
            "XDG_CACHE_HOME": directory.path,
            "XDG_STATE_HOME": directory.path,
            "OPENCODE_DISABLE_PROJECT_CONFIG": "true",
            "OPENCODE_PURE": "true",
            "OPENCODE_PERMISSION": #"{"*":"deny"}"#,
            "OPENCODE_CONFIG_CONTENT": #"{"permission":{"*":"deny"}}"#,
        ]
        let transport = ProcessTransport(
            executable: executable, arguments: ["acp"],
            environment: environment, workingDirectory: directory, inheritEnvironment: false, redactor: redactor
        )
        let client = ACPClient(transport: transport, redactor: redactor)
        let prompt = messages.map(\.content).joined(separator: "\n\n")
        let span = AutocompleteTrace.modelSpan
        let freeStart = ContinuousClock.now
        span?.event("free-start")
        defer { span?.event("free-finished", duration: freeStart.duration(to: .now)) }
        let result = await withTaskCancellationHandler {
            await withTaskGroup(of: String?.self) { group in
                group.addTask {
                    do {
                        try Task.checkCancellation()
                        var phaseStart = ContinuousClock.now
                        try await transport.start()
                        span?.event("free-process-started", duration: phaseStart.duration(to: .now))
                        phaseStart = .now
                        _ = try await client.initialize(clientName: Vulto.displayName, clientVersion: Vulto.version)
                        span?.event("free-initialized", duration: phaseStart.duration(to: .now))
                        phaseStart = .now
                        let session = try await client.newSession(cwd: directory.path)
                        let freeModels = session.modelIDs.filter {
                            $0.hasPrefix("opencode/") && HTTPProvider.isFreeOpenCodeModel($0)
                        }
                        let preferred = ["opencode/jev-1.13-free", "opencode/big-pickle"].first(where: freeModels.contains)
                        guard let model = preferred ?? freeModels.first else { return nil }
                        if session.currentModelID != model {
                            _ = try await client.setModel(sessionID: session.sessionID, model: model, configID: session.modelConfigID ?? "model")
                        }
                        span?.event("free-session-model-selected", duration: phaseStart.duration(to: .now))
                        phaseStart = .now
                        async let reply = collectPrediction(client)
                        _ = try await client.prompt(sessionID: session.sessionID, text: prompt)
                        let prediction = await reply
                        span?.event("free-generated", duration: phaseStart.duration(to: .now))
                        return prediction
                    } catch { return nil }
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(8))
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                await client.stop()
                await transport.stop()
                return first
            }
        } onCancel: {
            Task {
                await client.stop()
                await transport.stop()
            }
        }
        return result
    }

    private nonisolated static func collectPrediction(_ client: ACPClient) async -> String? {
        var reply = ""
        for await event in client.events {
            switch event {
            case .update(_, let notification):
                if case .agentMessageChunk(_, let delta) = notification.update {
                    reply += delta
                    if reply.count > 256 { return nil }
                }
            case .permission(_, let request):
                try? await client.deny(request)
            case .turnEnded(_, let result):
                return result.stopReason == "end_turn" ? reply.trimmingCharacters(in: .newlines) : nil
            case .disconnected:
                return nil
            }
        }
        return nil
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
