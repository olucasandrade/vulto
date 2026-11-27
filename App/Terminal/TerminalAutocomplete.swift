import Foundation
import RaioComplete
import RaioCore
import RaioSecrets

@MainActor
final class TerminalAutocomplete {
    struct Suggestion: Equatable {
        let command: String
        let prefix: String

        var suffix: String { String(command.dropFirst(prefix.count)) }
    }

    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static let history = HistoryCompletionCache(home: home)
    private let specs = JSONCompletionSpecStore(
        directory: (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("completion-specs")
    )
    private var settings = RaioSettings()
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
    var nextCommand: ((String) -> String)?
    var modelSuggestion: ((String, String) async -> String?)?

    func prepare() {
        settings = SettingsStore.load(from: RaioPaths.settingsFile(home: Self.home))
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
        worker = Task { [weak self] in
            let start = ContinuousClock.now
            let local = input.isEmpty ? nil : await history.suggest(prefix: input, cwd: cwd, specs: store)
            guard let self, !Task.isCancelled, revision == token else { return }
            if let local {
                install(local, prefix: input)
                return
            }
            let fallback = input.isEmpty ? nextCommand?(cwd) : nil
            guard settings.aiAutocompleteEnabled, let modelSuggestion else {
                install(fallback, prefix: input)
                return
            }

            do { try await Task.sleep(for: .milliseconds(300)) }
            catch { return }
            guard revision == token else { return }
            let result = await modelSuggestion(input, cwd)
            guard !Task.isCancelled, revision == token else { return }
            let latestLocal = input.isEmpty ? nil : await history.suggest(prefix: input, cwd: cwd, specs: store)
            guard !Task.isCancelled, revision == token else { return }
            install(latestLocal ?? result ?? fallback, prefix: input)
        }
    }

    func commandStarted() {
        dismissedPrefix = nil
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

    func accept(input: String?) -> String? {
        guard let suggestion, suggestion.prefix == input else { return nil }
        invalidate()
        return suggestion.suffix
    }

    private func install(_ command: String?, prefix: String) {
        guard let command, command.hasPrefix(prefix), command.count > prefix.count,
              GhostText.isSafeLine(command), SecretRedactor().redact(command) == command
        else { return }
        suggestion = Suggestion(command: command, prefix: prefix)
    }
}
