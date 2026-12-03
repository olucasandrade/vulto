import Foundation
import OSLog
import VultoComplete
import VultoCore
import VultoPalette
import VultoSecrets

@MainActor
final class TerminalAutocomplete {
    enum Source: Equatable {
        case session, project, typed, correction, recovery, workflow, learned, historical, inspection, model

        var pinsEmptyPrompt: Bool {
            switch self {
            case .recovery, .workflow, .learned: true
            default: false
            }
        }
    }

    struct Suggestion: Equatable {
        let command: String
        let prefix: String
        let source: Source

        var replacesInput: Bool { !command.utf8.starts(with: prefix.utf8) }
        var suffix: String {
            replacesInput ? "  →  " + command : String(decoding: command.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
        }
    }

    private static var observed = ObservedCommands()
    private let pane = UUID()
    private var promptDirectory: String?
    private var worktree: String?
    private var worktreeLookup: Task<String?, Never>?
    private var worktreeTask: Task<Void, Never>?
    private var branchLookup: Task<[String]?, Never>?
    private var scriptLookup: Task<[String]?, Never>?
    private var directoryLookup: (parent: String, task: Task<[String]?, Never>)?

    private static let home = FileManager.default.homeDirectoryForCurrentUser
    static let history = HistoryCompletionCache(home: home)
    static var commandObservations: [CommandObservation] { observed.snapshot }
    private let specs = JSONCompletionSpecStore(
        directory: (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("completion-specs")
    )
    private var settings = VultoSettings()
    private var redactor = SecretRedactor()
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
    var traceSpan: (() -> AutocompleteTrace.Span?)?
    var lastCommand: ((String) -> CommandBlock?)?
    var shellCommands = Set<String>()
    var modelSuggestion: ((String, String) async -> String?)?

    func prepare() {
        settings = SettingsStore.load(from: VultoPaths.settingsFile(home: Self.home))
        let history = Self.history
        Task(priority: .utility) { await history.prepare() }
    }

    func update(_ input: String?, cwd: String, ownedSuffix: String?) {
        if let input, input == prefix, cwd == directory { return }
        guard input != nil || prefix != nil || suggestion != nil || worker != nil else { return }
        let previous = suggestion
        cancelWork()
        guard let input, settings.autocompleteEnabled, GhostText.isSafeLine(input) else {
            invalidate()
            return
        }
        if let dismissedPrefix {
            if dismissedPrefix == input { return }
            self.dismissedPrefix = nil
        }
        if let previous, cwd == directory, !previous.replacesInput,
           input.utf8.starts(with: previous.prefix.utf8), input != previous.prefix,
           previous.command.utf8.starts(with: input.utf8) {
            if previous.command == input {
                prefix = input
                suggestion = nil
                return
            }
            let retained = Suggestion(command: previous.command, prefix: input, source: previous.source)
            if retained.suffix == ownedSuffix {
                prefix = input
                suggestion = retained
                return
            }
        }
        suggestion = nil
        prefix = input
        directory = cwd
        let token = revision
        let inputReceived = ContinuousClock.now
        let span = traceSpan?()
        let store = specs
        let history = Self.history
        let last = input.isEmpty ? lastCommand?(cwd) : nil
        let rootLookup = worktreeLookup
        let argument = ProjectArgument.parse(input)
        let argumentLookup = argument.flatMap { lookupArgument($0, cwd: cwd) }
        if let directoryLookup, argument?.kind != .directory(parent: directoryLookup.parent) {
            directoryLookup.task.cancel()
            self.directoryLookup = nil
        }
        func localCandidate(isValid: @escaping @Sendable (String) -> Bool) async -> String? {
            if !input.isEmpty {
                return await history.suggest(prefix: input, cwd: cwd, specs: store, isValid: isValid) { duration in
                    span?.event("history-refresh", duration: duration)
                }
            }
            guard let last, last.result?.exitStatus != nil else { return nil }
            return await history.following(last.command, cwd: cwd)
        }
        let commands = shellCommands
        if let failed = last, failed.result?.isFailure == true {
            let files = FileManager.default
            let manifest = URL(fileURLWithPath: cwd, isDirectory: true).appendingPathComponent(".nvmrc")
            let brewNode = ["/opt/homebrew/bin", "/usr/local/bin"].first {
                files.isExecutableFile(atPath: $0 + "/node") && files.isExecutableFile(atPath: $0 + "/npm")
            }
            let recovery = GhostText.recoveryAction(
                after: failed, commands: commands, hasNodeVersionFile: files.fileExists(atPath: manifest.path),
                homebrewNodeDirectory: brewNode
            )
            if install(recovery, prefix: input, source: .recovery) { return }
        }
        if input.isEmpty, last?.result?.exitStatus == 0, let last {
            // A staged change always offers review before a learned or generated commit.
            if GhostText.isStagingCommand(last), install("git diff --cached", prefix: input, source: .workflow) { return }
            if install(Self.observed.following(last.command, cwd: cwd), prefix: input, source: .learned) { return }
            if install(GhostText.immediateAction(after: last, inGitRepository: worktree != nil), prefix: input, source: .workflow) { return }
        }
        worker = Task { [weak self] in
            if let last, last.result?.isFailure == true {
                let correction = await history.correction(for: last.command, specs: store, commands: commands, afterFailure: true)
                guard let self, !Task.isCancelled, revision == token else { return }
                if install(correction, prefix: input, source: .recovery) { return }
                if let diagnostic = GhostText.missingCommandDiagnostic(after: last, commands: commands),
                   install(diagnostic, prefix: input, source: .recovery) { return }
            }
            let names = await argumentLookup?.value
            guard let self, !Task.isCancelled, revision == token else { return }
            let isValid: @Sendable (String) -> Bool = { candidate in
                guard let names, let argument else { return true }
                return argument.containsArgument(in: candidate, names: names)
            }
            if !input.isEmpty {
                let observed = Self.observed.typed(prefix: input, pane: pane, cwd: cwd, worktree: worktree, isValid: isValid)
                if install(observed, prefix: input, source: .session) { return }
                if let names, let argument, install(argument.completion(input, names: names), prefix: input, source: .project) { return }
            }
            let root = input.isEmpty ? await rootLookup?.value : nil
            guard !Task.isCancelled, revision == token else { return }
            if input.isEmpty, install(GhostText.immediateAction(after: last, inGitRepository: root != nil), prefix: input, source: .workflow) {
                return
            }
            let local = await localCandidate(isValid: isValid)
            guard !Task.isCancelled, revision == token else { return }
            if !input.isEmpty {
                if install(local, prefix: input, source: .typed) { return }
                let correction = await history.correction(for: input, specs: store, commands: commands)
                guard !Task.isCancelled, revision == token else { return }
                if let correction, isValid(correction), install(correction, prefix: input, source: .correction, allowsReplacement: true) { return }
            }
            if input.isEmpty, !install(local, prefix: input, source: .historical) {
                let fallback = GhostText.nextCommand(after: last, inGitRepository: root != nil)
                if fallback != last?.command { install(fallback, prefix: input, source: .inspection) }
            }
            guard suggestion?.source.pinsEmptyPrompt != true,
                  settings.aiAutocompleteEnabled, !AutocompleteTrace.offline, let modelSuggestion else { return }

            if !input.isEmpty {
                let trial = AutocompleteTrace.trial && CommandLineTokens.endsAtWordBoundary(input)
                let delay: Duration = .milliseconds(trial ? 150 : 300)
                span?.event("model-debounce", source: trial ? "boundary-150" : "control-300")
                do { try await ContinuousClock().sleep(until: inputReceived + delay) }
                catch { return }
            }
            guard !Task.isCancelled, revision == token else { return }
            var delivered = false
            span?.event("model-request")
            defer { span?.event(delivered ? "model-candidate" : "model-discarded") }
            let result = await AutocompleteTrace.$modelSpan.withValue(span) { await modelSuggestion(input, cwd) }
            guard !Task.isCancelled, revision == token else { return }
            if !input.isEmpty {
                let latestLocal = await localCandidate(isValid: isValid)
                guard !Task.isCancelled, revision == token else { return }
                if install(latestLocal, prefix: input, source: .typed) { return }
            }
            if let result, isValid(result) { delivered = install(result, prefix: input, source: .model) }
        }
    }

    func promptStarted(cwd: String) {
        dismissedPrefix = nil
        invalidate()
        if promptDirectory != cwd {
            Self.observed.breakAdjacency(in: pane)
            worktree = nil
        }
        promptDirectory = cwd
        worktreeLookup?.cancel()
        worktreeTask?.cancel()
        branchLookup?.cancel()
        scriptLookup?.cancel()
        directoryLookup?.task.cancel()
        directoryLookup = nil

        let lookup = Task.detached(priority: .utility) { Self.worktreeRoot(cwd) }
        worktreeLookup = lookup
        worktreeTask = Task { [weak self] in
            let root = await lookup.value
            guard let self, !Task.isCancelled else { return }
            worktree = root
        }
        let palette = WindowSession.paletteIndex
        branchLookup = Task.detached(priority: .utility) {
            guard let root = await lookup.value, !Task.isCancelled else { return nil }
            return try? palette.localBranches(cwd: root, bounded: true)
        }
        scriptLookup = Task.detached(priority: .utility) { PackageScripts.nearest(to: cwd) }
    }

    private func lookupArgument(_ argument: ProjectArgument, cwd: String) -> Task<[String]?, Never>? {
        guard cwd == promptDirectory else { return nil }
        switch argument.kind {
        case .branch: return branchLookup
        case .script: return scriptLookup
        case .directory(let parent):
            if let directoryLookup, directoryLookup.parent == parent { return directoryLookup.task }
            directoryLookup?.task.cancel()
            let task = Task.detached(priority: .utility) { Self.childDirectories(parent, cwd: cwd) }
            directoryLookup = (parent, task)
            return task
        }
    }

    private nonisolated static func childDirectories(_ parent: String, cwd: String) -> [String]? {
        let base = URL(fileURLWithPath: cwd, isDirectory: true)
        let target: URL
        if parent.hasPrefix("/") || parent.hasPrefix("~/") {
            target = URL(fileURLWithPath: (parent as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            target = base.appendingPathComponent(parent, isDirectory: true)
        }
        let directory = target.standardizedFileURL
        var complete = true
        guard let children = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsSubdirectoryDescendants, .skipsPackageDescendants],
            errorHandler: { _, _ in complete = false; return false }
        ) else { return nil }
        var names: [String] = []
        for (offset, child) in children.enumerated() {
            guard offset < 4_096, !Task.isCancelled, let url = child as? URL else { return nil }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                names.append(url.lastPathComponent)
            } else if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true,
                      (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                names.append(url.lastPathComponent)
            }
        }
        return complete ? names.sorted() : nil
    }

    private nonisolated static func worktreeRoot(_ cwd: String) -> String? {
        var directory = URL(fileURLWithPath: cwd, isDirectory: true).resolvingSymlinksInPath()
        while !Task.isCancelled {
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent(".git").path) { return directory.path }
            let parent = directory.deletingLastPathComponent()
            if directory.path == "/" || parent.path == directory.path { return nil }
            directory = parent
        }
        return nil
    }

    func observe(_ block: CommandBlock, redactor: SecretRedactor) {
        self.redactor = redactor
        let redactedCWD = redactor.redact(block.cwd)
        guard let result = block.result, GhostText.isSafeLine(block.command), !block.command.isEmpty,
              block.command.utf8.count <= 1_024,
              redactedCWD.hasPrefix("/"), GhostText.isSafeLine(redactedCWD),
              !block.command.contains(SecretRedactor.placeholder), !redactedCWD.contains(SecretRedactor.placeholder)
        else {
            Self.observed.breakAdjacency(in: pane)
            return
        }
        let root = worktree.flatMap { root in
            block.cwd == promptDirectory && redactor.redact(root) == root ? root : nil
        }
        Self.observed.record(.init(
            id: block.id, pane: pane, command: block.command, cwd: redactedCWD, worktree: root,
            completedAt: Date(), exitStatus: result.exitStatus, wasInterrupted: result.wasInterrupted
        ))
    }

    func close() {
        worktreeLookup?.cancel()
        worktreeTask?.cancel()
        branchLookup?.cancel()
        scriptLookup?.cancel()
        directoryLookup?.task.cancel()
        directoryLookup = nil
        promptDirectory = nil
        worktree = nil
        Self.observed.breakAdjacency(in: pane)
        invalidate()
    }

    func commandStarted() {
        invalidate()
    }

    func cancelWork() {
        worker?.cancel()
        worker = nil
        revision = UUID()
    }

    func invalidate() {
        cancelWork()
        prefix = nil
        suggestion = nil
    }

    func dismiss() {
        dismissedPrefix = prefix
        invalidate()
    }

    @discardableResult
    private func install(_ command: String?, prefix: String, source: Source, allowsReplacement: Bool = false) -> Bool {
        guard let command, command != prefix, command.utf8.starts(with: prefix.utf8) || allowsReplacement,
              GhostText.isSafeLine(command), redactor.redact(command) == command,
              !command.contains(SecretRedactor.placeholder)
        else { return false }
        suggestion = Suggestion(command: command, prefix: prefix, source: source)
        return true
    }
}


enum AutocompleteTrace {
    struct Span: Sendable {
        let start: ContinuousClock.Instant
        let context: String
        let revision: String

        func event(_ phase: String, source: String = "", duration: Duration? = nil) {
            AutocompleteTrace.record(phase, duration: duration ?? start.duration(to: .now), context: context, source: source, revision: revision)
        }
    }

    @TaskLocal static var modelSpan: Span?

    #if DEBUG
    static let enabled = ProcessInfo.processInfo.environment["VULTO_AUTOCOMPLETE_TRACE"] == "1"
    static let offline = ProcessInfo.processInfo.environment["VULTO_AUTOCOMPLETE_OFFLINE"] == "1"
    static let trial = ProcessInfo.processInfo.environment["VULTO_AUTOCOMPLETE_TRIAL"] == "1"
    #else
    static let enabled = false
    static let offline = false
    static let trial = false
    #endif

    private static let logger = Logger(subsystem: "sh.vulto.app", category: "complete")

    static func record(
        _ phase: String, duration: Duration, context: String, source: String, revision: String
    ) {
        guard enabled else { return }
        let elapsed = duration.components
        let milliseconds = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
        logger.notice("\(context, privacy: .public) \(phase, privacy: .public) revision=\(revision, privacy: .public) source=\(source, privacy: .public) ms=\(milliseconds, privacy: .public)")
    }
}
