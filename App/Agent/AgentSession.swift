import Foundation
import Observation
import RaioAgent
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
        var reply = ""
        var thoughts = ""
        var tools: [Tool] = []
        var plan: [ACPPlanEntry] = []
        var status: String?
    }

    private(set) var connection = Connection.idle
    private(set) var turns: [Turn] = []
    private(set) var permissions: [ACPPermissionRequest] = []
    private(set) var activeTurn: UUID?
    private(set) var stopping = false
    private(set) var currentModelID: String?
    private(set) var modelIDs: [String] = []
    private(set) var directory: String?
    var maySend: Bool { connection == .ready && activeTurn == nil }

    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var bootstrap: Task<Void, Never>?
    @ObservationIgnored private var events: Task<Void, Never>?
    @ObservationIgnored private var stopTimeout: Task<Void, Never>?
    @ObservationIgnored private var transport: ProcessTransport?
    @ObservationIgnored private var client: ACPClient?
    @ObservationIgnored private var sessionID: String?
    @ObservationIgnored private var replyBuffer = ""
    @ObservationIgnored private var thoughtsBuffer = ""
    @ObservationIgnored private var redactor = SecretRedactor()

    func connect(cwd: String) {
        guard connection == .idle else { return }
        connection = .starting
        directory = cwd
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
        connection = .idle
        directory = nil
    }

    func send(_ draft: String) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard maySend, !text.isEmpty, let client, let sessionID else { return }
        let id = UUID()
        let token = generation
        let prompt = redactor.redact(text)
        activeTurn = id
        replyBuffer = ""
        thoughtsBuffer = ""
        turns.append(Turn(id: id, prompt: prompt))
        Task { [weak self] in
            do {
                _ = try await client.prompt(sessionID: sessionID, text: prompt, turnID: id)
            } catch {
                guard let self, generation == token else { return }
                fail(error)
            }
        }
    }

    func stop() {
        guard let id = activeTurn, !stopping, let client, let sessionID else { return }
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
            let available = OpenCodeLocator.locate(pathHit: pathHit, home: home, fileExists: fileExists)
            let executable: String
            if let available { executable = available.path }
            else { executable = try await OpenCodeInstaller.shared.install(home: home) }
            guard generation == token, !Task.isCancelled else { return }

            let redactor = Self.makeRedactor()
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
            let preferred = "opencode/big-pickle"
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
            currentModelID = selected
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
        finishTurn("Interrupted")
        releaseProcess()
        connection = .failed(message)
    }

    private func releaseProcess() {
        generation = UUID()
        bootstrap?.cancel()
        bootstrap = nil
        events?.cancel()
        events = nil
        let previousClient = client
        let previousTransport = transport
        client = nil
        transport = nil
        sessionID = nil
        currentModelID = nil
        modelIDs = []
        finishTurn(nil)
        Task {
            await previousClient?.stop()
            await previousTransport?.stop()
        }
    }

    private static func makeRedactor() -> SecretRedactor {
        let store = KeychainSecretStore()
        let literals = HTTPPresets.all.compactMap { try? store.load(account: $0.keychainAccount) }
        return SecretRedactor(extraLiterals: literals)
    }

    private enum SessionError: LocalizedError {
        case version(Int)
        case disconnected(String)
        case stopTimeout

        var errorDescription: String? {
            switch self {
            case .version(let version): "OpenCode offered unsupported ACP version \(version)."
            case .disconnected(let message): message
            case .stopTimeout: "OpenCode did not stop. Restart to open a new session."
            }
        }
    }
}
