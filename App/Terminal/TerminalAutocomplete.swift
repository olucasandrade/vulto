import Foundation
import VultoComplete
import VultoCore
import VultoSecrets

@MainActor
final class TerminalAutocomplete {
    struct Suggestion: Equatable {
        let command: String
        let prefix: String

        var replacesInput: Bool { !command.hasPrefix(prefix) }
        var suffix: String { replacesInput ? "  →  " + command : String(command.dropFirst(prefix.count)) }
    }

    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static let history = HistoryCompletionCache(home: home)
    private let specs = JSONCompletionSpecStore(
        directory: (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("completion-specs")
    )
    private var settings = VultoSettings()
    private var worker: Task<Void, Never>?
    private var revision = UUID()
    private var prefix: String?
    private var directory: String?
    private var dismissedPrefix: String?
    private(set) var suggestion: Suggestion? {
        didSet {
            if oldValue != suggestion { onChange?(suggestion) }
        }
    }
    var onChange: ((Suggestion?) -> Void)?
    var nextCommandContext: ((String) -> (last: CommandBlock?, inGitRepository: Bool))?
    var shellCommands = Set<String>()
    var modelSuggestion: ((String, String) async -> String?)?

    func prepare() {
        settings = SettingsStore.load(from: VultoPaths.settingsFile(home: Self.home))
        let history = Self.history
        Task(priority: .utility) { await history.prepare() }
    }

    func update(_ input: String?, cwd: String) {
        if let input, input == prefix, cwd == directory { return }
        invalidate()
        guard let input, settings.autocompleteEnabled, GhostText.isSafeLine(input) else { return }
        if let dismissedPrefix {
            if dismissedPrefix == input { return }
            self.dismissedPrefix = nil
        }
        prefix = input
        directory = cwd
        let token = revision
        let store = specs
        let history = Self.history
        let context = input.isEmpty ? nextCommandContext?(cwd) : nil
        func localCandidate() async -> String? {
            if !input.isEmpty { return await history.suggest(prefix: input, cwd: cwd, specs: store) }
            guard let last = context?.last, last.result?.exitStatus != nil else { return nil }
            return await history.following(last.command, cwd: cwd)
        }
        if let context {
            install(GhostText.immediateAction(after: context.last, inGitRepository: context.inGitRepository), prefix: input)
        }
        let commands = shellCommands
        if let failed = context?.last, let status = failed.result?.exitStatus, status != 0 {
            let files = FileManager.default
            let manifest = URL(fileURLWithPath: cwd, isDirectory: true).appendingPathComponent(".nvmrc")
            let brewNode = ["/opt/homebrew/bin", "/usr/local/bin"].first {
                files.isExecutableFile(atPath: $0 + "/node") && files.isExecutableFile(atPath: $0 + "/npm")
            }
            let recovery = GhostText.recoveryAction(
                after: failed, commands: commands, hasNodeVersionFile: files.fileExists(atPath: manifest.path),
                homebrewNodeDirectory: brewNode
            )
            if install(recovery, prefix: input) { return }
        }
        worker = Task { [weak self] in
            if let last = context?.last, let status = last.result?.exitStatus, status != 0 {
                let correction = await history.correction(for: last.command, specs: store, commands: commands, afterFailure: true)
                guard let self, !Task.isCancelled, revision == token else { return }
                if install(correction, prefix: input) { return }
                if let diagnostic = GhostText.missingCommandDiagnostic(after: last, commands: commands),
                   install(diagnostic, prefix: input) { return }
            }
            let local = await localCandidate()
            guard let self, !Task.isCancelled, revision == token else { return }
            if !input.isEmpty {
                if install(local, prefix: input) { return }
                let correction = await history.correction(for: input, specs: store, commands: commands)
                guard !Task.isCancelled, revision == token else { return }
                if install(correction, prefix: input, allowsReplacement: true) { return }
            }
            if input.isEmpty, suggestion == nil, !install(local, prefix: input), let context {
                let fallback = GhostText.nextCommand(after: context.last, inGitRepository: context.inGitRepository)
                if fallback != context.last?.command { install(fallback, prefix: input) }
            }
            guard settings.aiAutocompleteEnabled, let modelSuggestion else { return }

            if !input.isEmpty {
                do { try await Task.sleep(for: .milliseconds(300)) }
                catch { return }
            }
            guard !Task.isCancelled, revision == token else { return }
            let result = await modelSuggestion(input, cwd)
            guard !Task.isCancelled, revision == token else { return }
            if !input.isEmpty {
                let latestLocal = await localCandidate()
                guard !Task.isCancelled, revision == token else { return }
                if install(latestLocal, prefix: input) { return }
            }
            install(result, prefix: input)
        }
    }

    func promptStarted() {
        dismissedPrefix = nil
        invalidate()
    }

    func commandStarted() {
        invalidate()
    }

    func invalidate() {
        worker?.cancel()
        worker = nil
        revision = UUID()
        prefix = nil
        suggestion = nil
    }

    func dismiss() {
        dismissedPrefix = prefix
        invalidate()
    }

    func matchingSuggestion(input: String?, visibleSuffix: String?) -> Suggestion? {
        guard let suggestion, suggestion.prefix == input, suggestion.suffix == visibleSuffix else { return nil }
        return suggestion
    }

    @discardableResult
    private func install(_ command: String?, prefix: String, allowsReplacement: Bool = false) -> Bool {
        guard let command, command != prefix, command.hasPrefix(prefix) || allowsReplacement,
              GhostText.isSafeLine(command), SecretRedactor().redact(command) == command
        else { return false }
        suggestion = Suggestion(command: command, prefix: prefix)
        return true
    }
}
