#if !RAIO_SKIP_GHOSTTY
import Foundation
import RaioComplete
import RaioCore
import RaioSecrets

@MainActor
final class TerminalAutocomplete {
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static let history = HistoryCompletionCache(home: home)
    private let specs = JSONCompletionSpecStore(
        directory: (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("completion-specs")
    )
    private var settings = RaioSettings()
    private var worker: Task<Void, Never>?
    private var revision = UUID()
    private var prefix: String?
    private var dismissedPrefix: String?
    private(set) var suffix: String?
    var onChange: (() -> Void)?
    var modelSuggestion: ((String, String) async -> String?)?

    func prepare() {
        settings = SettingsStore.load(from: RaioPaths.settingsFile(home: Self.home))
        let history = Self.history
        Task(priority: .utility) { await history.prepare() }
    }

    func update(_ input: String?, cwd: String) {
        if let input, input == prefix { return }
        invalidate()
        guard let input, settings.autocompleteEnabled, GhostText.isSafeLine(input) else { return }
        if let dismissedPrefix {
            if dismissedPrefix == input { return }
            self.dismissedPrefix = nil
        }
        prefix = input
        let token = revision
        let store = specs
        let history = Self.history
        let allowModel = settings.aiAutocompleteEnabled
        worker = Task { [weak self] in
            let start = ContinuousClock.now
            let local = await history.suggest(prefix: input, cwd: cwd, specs: store)
            guard let self, !Task.isCancelled, revision == token else { return }
            install(local, prefix: input)
            RaioLog.debug("Local suggestion completed in \(start.duration(to: .now))", category: "complete")

            guard allowModel, suffix == nil, let modelSuggestion else { return }
            do { try await Task.sleep(for: .milliseconds(300)) }
            catch { return }
            guard revision == token else { return }
            let result = await modelSuggestion(input, cwd)
            guard !Task.isCancelled, revision == token else { return }
            if let result { install(result, prefix: input) }
        }
    }

    func recentCommandsChanged(cwd: String) {
        invalidate()
        update("", cwd: cwd)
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
        if suffix != nil {
            suffix = nil
            onChange?()
        }
    }

    func dismiss() {
        dismissedPrefix = prefix
        invalidate()
    }

    func accept() -> String? {
        guard let suffix else { return nil }
        invalidate()
        return suffix
    }

    private func install(_ suggestion: String?, prefix: String) {
        guard let suggestion, suggestion.hasPrefix(prefix), suggestion.count > prefix.count,
              GhostText.isSafeLine(suggestion), SecretRedactor().redact(suggestion) == suggestion
        else { return }
        suffix = String(suggestion.dropFirst(prefix.count))
        onChange?()
    }
}
#endif
