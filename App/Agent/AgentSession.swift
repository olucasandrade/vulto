import Foundation
import Observation
import RaioAgent
import RaioComplete
import RaioCore
import RaioSecrets

@MainActor
@Observable
final class AgentSession {
    enum Connection: Equatable {
        case idle
        case starting
        case ready
        case failed(String)
    }

    struct Tool: Identifiable {
        let id: String
        var title: String
        var status: String?
    }

    struct Turn: Identifiable {
        let id: UUID
        let prompt: String
        var attachmentCount = 0
        var reply = ""
        var thoughts = ""
        var tools: [Tool] = []
        var plan: [ACPPlanEntry] = []
        var status: String?
    }

    struct Attachment: Identifiable {
        let id = UUID()
        let title: String
        let text: String
    }

    private(set) var attachments: [Attachment] = []
    private(set) var connection = Connection.idle
    private(set) var turns: [Turn] = []
    private(set) var permissions: [ACPPermissionRequest] = []
    private(set) var activeTurn: UUID?
    private(set) var stopping = false
    private(set) var selectedModelID: String?
    private(set) var changingModel = false
    private(set) var missingKey = false
    private(set) var modelError: String?
    private(set) var customBaseURL: URL?
    private(set) var customModelID: String?
    private var currentACPModelID: String?
    private var modelIDs: [String] = []
    private(set) var directory: String?
    var selectedModel: ModelDescriptor? { selectedModelID.flatMap(registry.model(id:)) }
    var isHTTP: Bool { selectedModel?.backend == .http }
    var maySend: Bool {
        guard activeTurn == nil, !changingModel else { return false }
        if isHTTP { return !missingKey }
        return connection == .ready
    }

    var registry: ModelRegistry {
        let free = modelIDs.filter { $0.hasPrefix("opencode/") && HTTPProvider.isFreeOpenCodeModel($0) }
        var models = free.map { id in
            let name = id == "opencode/big-pickle" ? "Big Pickle" : id
            return ModelDescriptor(id: id, displayName: name, backend: .acp, agentID: "opencode", badge: .free)
        }
        if let currentACPModelID, !free.contains(currentACPModelID) {
            models.append(ModelDescriptor(
                id: currentACPModelID, displayName: currentACPModelID, backend: .acp, agentID: "opencode", badge: .plan
            ))
        }
        models += OneShotCompletion.defaults
        if let customModelID {
            models.append(OneShotCompletion.descriptor(customModelID, preset: "custom", model: customModelID))
        }
        return ModelRegistry(models: models, preferences: Self.preferences)
    }

    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static let settingsURL = RaioPaths.settingsFile(home: home)
    static let preferences = FileModelPreferenceStore(url: RaioPaths.modelPreferencesFile(home: home))
    private let secrets = KeychainSecretStore()

    private var oneShot: OneShotCompletion {
        OneShotCompletion(registry: registry, custom: customBaseURL.map(OneShotCompletion.customPreset(baseURL:)), secrets: secrets)
    }

    var selectedPreset: HTTPProviderPreset? {
        selectedModel.flatMap(oneShot.preset(for:))
    }

    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var bootstrap: Task<Void, Never>?
    @ObservationIgnored private var httpTurn: Task<Void, Never>?
    @ObservationIgnored private var events: Task<Void, Never>?
    @ObservationIgnored private var stopTimeout: Task<Void, Never>?
    @ObservationIgnored private var transport: ProcessTransport?
    @ObservationIgnored private var client: ACPClient?
    @ObservationIgnored private var sessionID: String?
    @ObservationIgnored private var draftReply: (id: UUID, continuation: CheckedContinuation<String, any Error>)?
    @ObservationIgnored private var replyBuffer = ""
    @ObservationIgnored private var thoughtsBuffer = ""
    @ObservationIgnored private var redactor = SecretRedactor()

    func connect(cwd: String) {
        guard connection == .idle else { return }
        connection = .starting
        directory = cwd
        let settings = SettingsStore.load(from: Self.settingsURL)
        customBaseURL = settings.customHTTPBaseURL
        customModelID = settings.customHTTPModel
        selectedModelID = Self.preferences.lastModelID(projectDirectory: cwd)
        refreshKey()
        let token = generation
        bootstrap = Task { [weak self] in await self?.start(cwd: cwd, generation: token) }
    }

    func restart(cwd: String) {
        disconnect()
        connect(cwd: cwd)
    }

    func disconnect() {
        releaseProcess()
        turns = []
        selectedModelID = nil
        connection = .idle
        directory = nil
    }

    @discardableResult
    func send(_ draft: String, display: String? = nil, includeAttachments: Bool = true) -> UUID? {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard maySend, !text.isEmpty else { return nil }
        let id = UUID()
        let token = generation
        redactor = promptRedactor()
        let context = includeAttachments ? attachments.map(\.text) : []
        let body = RedactingPrompt.make(text: text, attachments: context, redactor: redactor)
        guard let prompt = body.messages.first?.content else { return nil }
        let outgoingContext = body.messages.dropFirst().map(\.content)
        if includeAttachments { attachments = [] }
        if body.didRedact || body.messages.contains(where: { $0.content.contains(SecretRedactor.placeholder) }) {
            RaioLog.debug("Prepared model prompt with [REDACTED] replacements", category: "agent")
        }
        activeTurn = id
        replyBuffer = ""
        thoughtsBuffer = ""
        turns.append(Turn(id: id, prompt: display ?? prompt, attachmentCount: outgoingContext.count))
        if let model = selectedModel, model.backend == .http {
            sendHTTP(model, messages: body.messages, generation: token)
            return id
        }
        guard let client, let sessionID else {
            finishTurn("OpenCode is unavailable.")
            return nil
        }
        Task { [weak self] in
            do {
                _ = try await client.prompt(sessionID: sessionID, text: prompt, attachments: outgoingContext, turnID: id)
            } catch {
                guard let self, generation == token else { return }
                fail(error)
            }
        }
        return id
    }

    func promptRedactor() -> SecretRedactor {
        OneShotCompletion.redactor(secrets: secrets, customAccount: oneShot.custom?.keychainAccount)
    }

    func attachOutput(_ output: String, command: String) {
        let redactor = promptRedactor()
        let title = String(redactor.redact(command).prefix(80))
        let text = redactor.redact(output)
        attachments.append(Attachment(title: title, text: "Terminal output for \(title):\n\(text)"))
    }

    func removeAttachment(_ id: UUID) {
        attachments.removeAll { $0.id == id }
    }

    func commitReply(for prompt: String, cwd: String) async throws -> String {
        if connection == .idle { connect(cwd: cwd) }
        for _ in 0..<60 {
            if isHTTP || connection == .ready { break }
            if case .failed(let message) = connection { throw SessionError.disconnected(message) }
            try await Task.sleep(for: .milliseconds(250))
        }
        try Task.checkCancellation()
        if isHTTP, let preset = selectedPreset, missingKey {
            throw HTTPProviderError.missingKey(account: preset.keychainAccount)
        }
        if !isHTTP, selectedModel?.badge != .free {
            throw SessionError.commitModelRequired
        }
        guard let id = send(prompt, display: "Draft a commit message from the staged diff", includeAttachments: false) else {
            throw SessionError.busy
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { draftReply = (id, $0) }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, activeTurn == id else { return }
                stop()
            }
        }
    }

    func stop() {
        guard let id = activeTurn, !stopping else { return }
        if let httpTurn {
            httpTurn.cancel()
            self.httpTurn = nil
            finishTurn("Stopped")
            return
        }
        guard let client, let sessionID else { return }
        stopping = true
        permissions = []
        let token = generation
        Task { [weak self] in
            do {
                try await client.cancel(sessionID: sessionID)
            } catch {
                guard let self, generation == token, activeTurn == id else { return }
                fail(error)
            }
        }
        stopTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self, generation == token, activeTurn == id else { return }
            fail(SessionError.stopTimeout)
        }
    }

    func suggestCommand(prefix: String, cwd: String) async -> String? {
        let redactor = OneShotCompletion.redactor(secrets: secrets, customAccount: oneShot.custom?.keychainAccount)
        guard prefix == redactor.redact(prefix) else {
            RaioLog.debug("Skipped model suggestion after redaction", category: "complete")
            return nil
        }
        let smallModels = OneShotCompletion.defaults.filter {
            ["openai/gpt-oss-20b", "gemini-4-hydrogen", "openrouter/free"].contains($0.wireModelID)
        }
        let choices = [selectedModel].compactMap { $0 }.filter { $0.backend == .http } + smallModels
        var selected: (ModelDescriptor, HTTPProviderPreset)?
        for choice in choices {
            guard let preset = oneShot.preset(for: choice),
                  let key = try? secrets.load(account: preset.keychainAccount), !key.isEmpty
            else { continue }
            selected = (choice, preset)
            break
        }
        guard let (model, preset) = selected else { return nil }
        let provider = HTTPProvider(preset: preset, secrets: secrets)
        let request = ChatCompletionBody(
            model: model.wireModelID,
            messages: [
                ChatMessage(role: "system", content: "Finish the zsh command. Return the entire command on one line."),
                ChatMessage(role: "user", content: "Directory: \(redactor.redact(cwd))\nCommand prefix: \(prefix)"),
            ],
            stream: true, temperature: 0
        )
        let suggestion = await withTaskGroup(of: String?.self) { group in
            group.addTask {
                var text = ""
                do {
                    for try await event in provider.complete(body: request, redactor: redactor) {
                        if case .delta(let delta) = event { text.append(delta) }
                        if text.count > 256 { return nil }
                    }
                } catch { return nil }
                return text.trimmingCharacters(in: .newlines)
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(2))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let suggestion, GhostText.isSafeLine(suggestion), suggestion.hasPrefix(prefix),
              suggestion == redactor.redact(suggestion)
        else { return nil }
        return suggestion
    }

    func selectModel(_ model: ModelDescriptor) {
        guard activeTurn == nil, !changingModel else { return }
        modelError = nil
        if model.backend == .http {
            updateSelection(model.id)
            return
        }
        guard model.backend == .acp, let client, let sessionID else { return }
        if model.id == currentACPModelID {
            updateSelection(model.id)
            return
        }
        changingModel = true
        let token = generation
        Task { [weak self] in
            do {
                let result = try await client.setModel(sessionID: sessionID, model: model.wireModelID)
                guard let self, generation == token else { return }
                let selected = result.currentModelID ?? model.id
                currentACPModelID = selected
                if !result.modelIDs.isEmpty { modelIDs = result.modelIDs }
                updateSelection(selected)
                changingModel = false
            } catch {
                guard let self, generation == token else { return }
                changingModel = false
                modelError = redactor.redact(error.localizedDescription)
            }
        }
    }

    func saveKey(_ draft: String, for account: String) throws {
        let key = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        try secrets.save(account: account, secret: key)
        refreshKey()
    }

    func configureCustom(base: String, model: String) throws {
        guard let url = URL(string: base.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw HTTPProviderError.invalidEndpoint
        }
        try HTTPProvider.validateEndpoint(url)
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { throw SessionError.modelRequired }
        guard !HTTPProvider.isFreeOpenCodeModel(model) else { throw HTTPProviderError.freeOpenCodeModel }
        var settings = SettingsStore.load(from: Self.settingsURL)
        settings.customHTTPBaseURL = url
        settings.customHTTPModel = model
        try SettingsStore.save(settings, to: Self.settingsURL)
        customBaseURL = url
        customModelID = model
        selectModel(OneShotCompletion.descriptor(model, preset: "custom", model: model))
    }

    private func updateSelection(_ id: String) {
        selectedModelID = id
        if let directory { registry.remember(id, projectDirectory: directory) }
        refreshKey()
    }

    private func refreshKey() {
        guard let account = selectedPreset?.keychainAccount else {
            missingKey = false
            return
        }
        missingKey = (try? secrets.load(account: account))?.isEmpty != false
    }

    private func sendHTTP(_ model: ModelDescriptor, messages: [ChatMessage], generation token: UUID) {
        let service = oneShot
        let turn = activeTurn
        httpTurn = Task { [weak self] in
            guard let self else { return }
            do {
                try await service.complete(model: model, messages: messages) { delta in
                    guard generation == token, activeTurn == turn, let index = turns.indices.last else { return }
                    replyBuffer.append(delta)
                    turns[index].reply = redactor.redact(replyBuffer)
                }
                guard generation == token, activeTurn == turn else { return }
                finishTurn(nil)
            } catch {
                guard generation == token, activeTurn == turn else { return }
                if case HTTPProviderError.missingKey = error { missingKey = true }
                finishTurn(redactor.redact(error.localizedDescription))
            }
            httpTurn = nil
        }
    }

    func approve(_ request: ACPPermissionRequest) {
        guard let option = Self.approvalOption(for: request) else { return }
        respond(to: request, with: option.optionID)
    }

    func permissionTitle(_ request: ACPPermissionRequest) -> String {
        redactor.redact(request.toolTitle ?? "OpenCode wants to use a tool.")
    }

    func permissionCommand(_ request: ACPPermissionRequest) -> String? {
        request.command.map { redactor.redact($0) }
    }

    func deny(_ request: ACPPermissionRequest) { respond(to: request, with: nil) }

    static func approvalOption(for request: ACPPermissionRequest) -> ACPPermissionOption? {
        request.options.first { $0.optionID == "once" && $0.kind == "allow_once" }
            ?? request.options.first { $0.kind == "allow_once" }
    }

    private func start(cwd: String, generation token: UUID) async {
        do {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let inherited = ProcessInfo.processInfo.environment
            var environment = inherited.filter { name, _ in
                ["HOME", "USER", "LOGNAME", "PATH", "TMPDIR", "LANG", "LC_ALL", "SHELL"].contains(name)
            }
            let path = environment["PATH", default: "/usr/bin:/bin"] + ":/opt/homebrew/bin:/usr/local/bin"
            environment["PATH"] = path
            let support = RaioPaths.applicationSupport(home: home)
            let config = support.appendingPathComponent("opencode-config", isDirectory: true)
            try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            environment["XDG_CONFIG_HOME"] = config.path
            environment["XDG_DATA_HOME"] = support.appendingPathComponent("opencode-data", isDirectory: true).path
            environment["OPENCODE_DISABLE_PROJECT_CONFIG"] = "true"
            environment["OPENCODE_PERMISSION"] = #"{"*":"ask","bash":"ask","edit":"ask","read":{"*":"ask","*.env":"deny","*.env.*":"deny","*.zsh_history":"deny","*.bash_history":"deny","*fish_history":"deny"}}"#

            let fileExists: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
            let pathHit = path.split(separator: ":").first { directory in
                directory.hasPrefix("/") && fileExists(String(directory) + "/opencode")
            }.map { String($0) + "/opencode" }
            let configured = SettingsStore.load(from: Self.settingsURL).openCodeExecutable
            let executable: String
            if let configured, !configured.isEmpty {
                let override = (configured as NSString).expandingTildeInPath
                guard override.hasPrefix("/"), fileExists(override) else {
                    throw ProcessTransportError.executableMissing(override)
                }
                executable = override
            } else if let available = OpenCodeLocator.locate(pathHit: pathHit, home: home, fileExists: fileExists) {
                executable = available.path
            } else {
                executable = try await OpenCodeInstaller.shared.install(home: home)
            }
            guard generation == token, !Task.isCancelled else { return }

            let redactor = OneShotCompletion.redactor(secrets: secrets, customAccount: oneShot.custom?.keychainAccount)
            self.redactor = redactor
            let process = ProcessTransport(
                executable: executable, arguments: ["acp", "--pure", "--cwd", cwd], environment: environment,
                workingDirectory: URL(fileURLWithPath: cwd, isDirectory: true),
                inheritEnvironment: false, redactor: redactor
            )
            let client = ACPClient(transport: process, redactor: redactor)
            transport = process
            self.client = client
            try await process.start()
            guard generation == token, !Task.isCancelled else {
                await process.stop()
                return
            }
            events = Task { [weak self] in
                for await event in client.events {
                    guard let self, generation == token else { break }
                    handle(event)
                }
            }
            let initialized = try await client.initialize(clientName: Raio.displayName, clientVersion: Raio.version)
            guard initialized.protocolVersion == 1 else { throw SessionError.version(initialized.protocolVersion) }
            let session = try await client.newSession(cwd: cwd)
            let remembered = selectedModelID.flatMap { session.modelIDs.contains($0) ? $0 : nil }
            let preferred = remembered ?? "opencode/big-pickle"
            var selected = session.currentModelID
            var availableModels = session.modelIDs
            if session.modelIDs.contains(preferred), selected != preferred {
                let result = try await client.setModel(sessionID: session.sessionID, model: preferred)
                selected = result.currentModelID ?? preferred
                if !result.modelIDs.isEmpty { availableModels = result.modelIDs }
            }
            guard generation == token, !Task.isCancelled else { return }
            sessionID = session.sessionID
            modelIDs = availableModels
            currentACPModelID = selected
            if !isHTTP { selectedModelID = selected }
            refreshKey()
            connection = .ready
        } catch {
            guard generation == token, !Task.isCancelled else { return }
            fail(error)
        }
    }

    private func handle(_ event: ACPEvent) {
        switch event {
        case .update(let id, let notification):
            guard id == activeTurn, !stopping, let index = turns.indices.last else { return }
            switch notification.update {
            case .agentMessageChunk(_, let text):
                replyBuffer.append(text)
                turns[index].reply = redactor.redact(replyBuffer)
            case .agentThoughtChunk(_, let text):
                thoughtsBuffer.append(text)
                turns[index].thoughts = redactor.redact(thoughtsBuffer)
            case .toolCall(let id, let title, let status):
                if let tool = turns[index].tools.firstIndex(where: { $0.id == id }) {
                    turns[index].tools[tool].title = redactor.redact(title)
                    turns[index].tools[tool].status = status.map { redactor.redact($0) }
                } else {
                    turns[index].tools.append(Tool(id: id, title: redactor.redact(title), status: status.map { redactor.redact($0) }))
                }
            case .toolCallUpdate(let id, let status):
                if let tool = turns[index].tools.firstIndex(where: { $0.id == id }) {
                    turns[index].tools[tool].status = status.map { redactor.redact($0) }
                }
            case .plan(let entries):
                turns[index].plan = entries.map {
                    ACPPlanEntry(content: redactor.redact($0.content), priority: $0.priority, status: redactor.redact($0.status))
                }
            case .userMessageChunk, .other:
                break
            }
        case .permission(let request):
            if !stopping, activeTurn != nil { permissions.append(request) }
        case .turnEnded(let id, let result):
            guard id == activeTurn else { return }
            let status: String? = switch result.stopReason {
            case "end_turn": nil
            case "cancelled": "Stopped"
            case "max_tokens": "Reply limit reached. Send a follow-up to continue."
            case "max_turn_requests": "The agent reached its tool limit."
            case "refusal": "The agent declined this request."
            default: nil
            }
            finishTurn(status)
        case .disconnected(let message):
            fail(SessionError.disconnected(message))
        }
    }

    private func respond(to request: ACPPermissionRequest, with option: String?) {
        guard permissions.contains(request), !stopping, let client else { return }
        permissions.removeAll { $0.id == request.id }
        let token = generation
        Task { [weak self] in
            do {
                if let option { try await client.respond(to: request, optionID: option) }
                else { try await client.deny(request) }
            } catch {
                guard let self, generation == token else { return }
                fail(error)
            }
        }
    }

    private func finishTurn(_ status: String?) {
        if activeTurn != nil, let index = turns.indices.last { turns[index].status = status }
        if let pending = draftReply, pending.id == activeTurn {
            draftReply = nil
            if let status { pending.continuation.resume(throwing: SessionError.disconnected(status)) }
            else { pending.continuation.resume(returning: turns.last?.reply ?? "") }
        }
        activeTurn = nil
        replyBuffer = ""
        thoughtsBuffer = ""
        stopping = false
        permissions = []
        stopTimeout?.cancel()
        stopTimeout = nil
    }

    private func fail(_ error: any Error) {
        let message = redactor.redact(error.localizedDescription)
        if isHTTP {
            releaseACP()
        } else {
            finishTurn("Interrupted")
            releaseProcess()
        }
        connection = .failed(message)
    }

    private func releaseProcess() {
        generation = UUID()
        httpTurn?.cancel()
        httpTurn = nil
        releaseACP()
        finishTurn("Interrupted")
    }

    private func releaseACP() {
        bootstrap?.cancel()
        bootstrap = nil
        events?.cancel()
        events = nil
        let previousClient = client
        let previousTransport = transport
        client = nil
        transport = nil
        sessionID = nil
        currentACPModelID = nil
        modelIDs = []
        changingModel = false
        Task {
            await previousClient?.stop()
            await previousTransport?.stop()
        }
    }

    private enum SessionError: LocalizedError {
        case version(Int)
        case disconnected(String)
        case stopTimeout
        case modelRequired
        case commitModelRequired
        case busy

        var errorDescription: String? {
            switch self {
            case .version(let version): "OpenCode offered unsupported ACP version \(version)."
            case .disconnected(let message): message
            case .modelRequired: "Enter the provider’s model ID."
            case .commitModelRequired: "Choose a free OpenCode model or an HTTP model in the Agent panel."
            case .busy: "Wait for the current agent turn to finish and try again."
            case .stopTimeout: "OpenCode did not stop. Restart to open a new session."
            }
        }
    }
}
