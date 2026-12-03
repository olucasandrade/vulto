#if !VULTO_SKIP_GHOSTTY
import Darwin
import Dispatch
import Foundation
import GhosttyKit
import VultoComplete

@MainActor
final class PromptDetector {
    private let directory: URL
    private let source: any DispatchSourceRead
    private let descriptor: Int32
    private let suggestionDescriptor: Int32
    private var promptNumber = ""
    private var edit = 0
    private var sequence = 0
    private var pendingDisplay: (sequence: Int, suffix: String)?
    private var pendingEdit: (id: UUID, revision: PromptRevision, reply: AsyncStream<PromptEditResult>.Continuation)?
    private(set) var promptRevision: PromptRevision?
    private var lastWorkflowEdit: PromptRevision?
    private(set) var hasHeldCommand = false
    private var inputTime: ContinuousClock.Instant?
    private var inputKind = "first-prompt"
    private var promptKind = "first-prompt"
    private var lastDirectory: String?
    private let tracePane = UUID()
    private var acceptedEdit: Int?
    private var displayedEdit: Int?
    private var lastGeneration = 0
    private var activeGeneration: Int?
    private(set) var visibleSuffix: String?
    private let environment: [String: String]
    private var pending = Data()
    private var pendingCommands = Set<String>()
    var onCommands: ((Set<String>) -> Void)?
    private(set) var isAtPrompt = false
    private(set) var input: String?
    private(set) var inputAfterCursor: String?
    var isInputEmpty: Bool { input == "" }
    var autocompleteInput: String? {
        guard pendingEdit == nil else { return nil }
        if let promptRevision, promptRevision == lastWorkflowEdit { return nil }
        return input
    }
    var onPrompt: ((String) -> Void)?
    var onInput: (() -> Void)?
    var onCommand: ((String) -> Void)?
    var onCommandEnd: ((Int?) -> Void)?
    var onActivityRequest: ((UUID, Bool) -> Void)?

    init?() {
        guard let script = Bundle.main.url(forResource: "vulto-zshenv", withExtension: nil) else { return nil }
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("vulto-prompt-\(UUID())", isDirectory: true)
        let fifo = directory.appendingPathComponent("events")
        let suggestionFIFO = directory.appendingPathComponent("suggestions")
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try manager.copyItem(at: script, to: directory.appendingPathComponent(".zshenv"))
            guard mkfifo(fifo.path, 0o600) == 0, mkfifo(suggestionFIFO.path, 0o600) == 0 else { throw POSIXError(.EIO) }
        } catch {
            try? manager.removeItem(at: directory)
            return nil
        }
        let descriptor = open(fifo.path, O_RDWR | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            try? manager.removeItem(at: directory)
            return nil
        }
        let suggestionDescriptor = open(suggestionFIFO.path, O_RDWR | O_NONBLOCK | O_CLOEXEC)
        guard suggestionDescriptor >= 0 else {
            _ = Darwin.close(descriptor)
            try? manager.removeItem(at: directory)
            return nil
        }
        self.suggestionDescriptor = suggestionDescriptor
        self.directory = directory
        self.descriptor = descriptor
        let existing = ProcessInfo.processInfo.environment["ZDOTDIR"]
        var environment = [
            "ZDOTDIR": directory.path,
            "VULTO_PROMPT_FIFO": fifo.path,
            "VULTO_SUGGESTION_FIFO": suggestionFIFO.path,
            "VULTO_ZDOTDIR_WAS_SET": existing == nil ? "0" : "1",
            "VULTO_ORIGINAL_ZDOTDIR": existing ?? "",
        ]
        if let helper = Bundle.main.url(forResource: "vulto-activity", withExtension: "zsh") {
            environment["VULTO_ACTIVITY_BOOTSTRAP"] = helper.path
        }
        self.environment = environment
        source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.drain() }
        }
        source.setCancelHandler {
            _ = Darwin.close(descriptor)
            _ = Darwin.close(suggestionDescriptor)
        }
        source.activate()
    }

    func withEnvironment<Value>(_ body: (UnsafeMutablePointer<ghostty_env_var_s>?, Int) -> Value) -> Value {
        var allocations: [UnsafeMutablePointer<CChar>] = []
        defer { allocations.forEach { free($0) } }
        func duplicate(_ value: String) -> UnsafePointer<CChar>? {
            guard let pointer = strdup(value) else { return nil }
            allocations.append(pointer)
            return UnsafePointer(pointer)
        }
        var pairs = environment.compactMap { name, value -> ghostty_env_var_s? in
            guard let key = duplicate(name), let contents = duplicate(value) else { return nil }
            return ghostty_env_var_s(key: key, value: contents)
        }
        return pairs.withUnsafeMutableBufferPointer { body($0.baseAddress, $0.count) }
    }

    func commandStarted() {
        isAtPrompt = false
        inputMayHaveChanged()
        onInput?()
    }

    func inputMayHaveChanged() {
        promptRevision = nil
        clearCompletionInput()
    }

    private func clearCompletionInput() {
        input = nil
        visibleSuffix = nil
        pendingDisplay = nil
        inputAfterCursor = nil
    }

    func show(_ suggestion: TerminalAutocomplete.Suggestion?) {
        guard !promptNumber.isEmpty else { return }
        pendingDisplay = nil
        guard let suggestion else {
            visibleSuffix = nil
            _ = sendFrame("clear", prefix: "", text: "")
            return
        }
        guard input == suggestion.prefix, visibleSuffix != suggestion.suffix else { return }
        trace("candidate-ready", source: String(describing: suggestion.source))
        let action = suggestion.replacesInput ? "correction" : "show"
        if sendFrame(action, prefix: suggestion.prefix, text: suggestion.suffix) {
            pendingDisplay = (sequence, suggestion.suffix)
            trace("frame-written")
        }
    }

    func acceptSuggestion(word: Bool) -> Bool {
        guard isAtPrompt, let input, let visibleSuffix else { return false }
        return sendFrame(word ? "accept-word" : "accept", prefix: input, text: visibleSuffix)
    }

    func insertCommand(_ command: String) -> Bool {
        guard isAtPrompt, let input else { return false }
        return sendFrame("insert", prefix: input, text: command)
    }

    private func sendFrame(_ action: String, prefix: String, text: String) -> Bool {
        guard GhostText.isSafeLine(prefix), GhostText.isSafeLine(text) else { return false }
        sequence += 1
        let frame = "\(promptNumber)\t\(edit)\t\(sequence)\t\(action)\t\(prefix)\t\(text)\n"
        return writeFrame(frame) == .accepted
    }

    func editPrompt(_ request: PromptEdit, at revision: PromptRevision) async -> PromptEditResult {
        guard !Task.isCancelled, promptRevision == revision, pendingEdit == nil else { return .stale }
        let (action, payload) = request.frame
        let limit = fpathconf(suggestionDescriptor, _PC_PIPE_BUF)
        guard limit > 0 else { return .unavailable }
        guard payload.utf8.count <= limit else { return .oversized }
        guard GhostText.isSafeLine(payload) else { return .invalid }
        let id = UUID()
        // Safe lines already exclude the frame delimiters. Escape the escape marker as well.
        let encoded = payload.replacingOccurrences(of: "%", with: "%25")
        let frame = "\(revision.generation)\t\(revision.edit)\t\(id.uuidString)\tedit-\(action)\t\(encoded)\n"
        let written = writeFrame(frame)
        guard written == .accepted else { return written }
        let (responses, reply) = AsyncStream.makeStream(of: PromptEditResult.self)
        pendingEdit = (id, revision, reply)
        let timeout = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { reply.finish() }
        }
        defer {
            pendingEdit = nil
            timeout.cancel()
            onInput?()
        }
        for await response in responses { return response }
        return Task.isCancelled ? .stale : .timeout
    }

    private func writeFrame(_ frame: String) -> PromptEditResult {
        let limit = fpathconf(suggestionDescriptor, _PC_PIPE_BUF)
        guard limit > 0 else { return .unavailable }
        guard frame.utf8.count <= limit else { return .oversized }
        let written = frame.utf8CString.withUnsafeBufferPointer { bytes in
            Darwin.write(suggestionDescriptor, bytes.baseAddress, bytes.count - 1) == bytes.count - 1
        }
        return written ? .accepted : .unavailable
    }

    var traceSpan: AutocompleteTrace.Span? {
        guard let inputTime else { return nil }
        return .init(start: inputTime, context: inputKind, revision: "\(tracePane.uuidString)/\(promptNumber)/\(edit)")
    }

    private func trace(_ phase: String, source: String = "") {
        traceSpan?.event(phase, source: source)
    }

    func stop() {
        pendingEdit?.reply.yield(.stale)
        pendingEdit?.reply.finish()
        source.cancel()
        try? FileManager.default.removeItem(at: directory)
    }

    private func drain() {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return }
            pending.append(contentsOf: buffer.prefix(count))
            while let end = pending.firstIndex(of: 0) {
                let record = String(decoding: pending.prefix(upTo: end), as: UTF8.self)
                pending.removeSubrange(pending.startIndex...end)
                handle(record)
            }
            if pending.count > 16_384 {
                pending.removeAll()
                commandStarted()
            }
        }
    }

    private func handle(_ record: String) {
        let prompt = "\u{1b}]133;B\u{7}"
        if record == "commands:start" {
            pendingCommands.removeAll(keepingCapacity: true)
        } else if record.hasPrefix("commands:batch:") {
            for name in record.dropFirst("commands:batch:".count).split(separator: " ")
                where name.utf8.count <= 32 && !name.hasPrefix("_") {
                pendingCommands.insert(String(name))
            }
        } else if record == "commands:end" {
            onCommands?(pendingCommands)
        } else if record.hasPrefix("edit-reply:") {
            let fields = record.dropFirst("edit-reply:".count).split(separator: "\t")
            guard fields.count == 5, let pendingEdit, fields[0] == pendingEdit.id.uuidString,
                  fields[1] == pendingEdit.revision.generation, Int(fields[2]) == pendingEdit.revision.edit,
                  let result = PromptEditResult(rawValue: String(fields[3])) else { return }
            if fields[1] == promptNumber {
                hasHeldCommand = fields[4] == "1"
                if result == .accepted { lastWorkflowEdit = promptRevision }
            }
            pendingEdit.reply.yield(result)
            pendingEdit.reply.finish()
        } else if record == "input:end" {
            inputMayHaveChanged()
            onInput?()
        } else if record.hasPrefix("shown:"), isAtPrompt {
            let parts = record.dropFirst("shown:".count).split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false)
            guard parts.count == 4, parts[0] == promptNumber, Int(parts[1]) == edit,
                  let pendingDisplay, Int(parts[2]) == pendingDisplay.sequence,
                  parts[3] == pendingDisplay.suffix, input != nil else { return }
            visibleSuffix = pendingDisplay.suffix
            self.pendingDisplay = nil
            trace(displayedEdit == edit ? "zle-replacement" : "zle-acknowledgement")
            displayedEdit = edit
        } else if record.hasPrefix("accepted:"), isAtPrompt {
            let fields = record.dropFirst("accepted:".count).split(separator: "\t")
            guard fields.count == 3, Int(fields[0]) == edit,
                  fields[1] == "full" || fields[1] == "word", let saved = Int(fields[2]) else { return }
            if AutocompleteTrace.enabled { acceptedEdit = edit }
            trace("accepted", source: "\(fields[1]):\(saved)")
        } else if record.hasPrefix("input:"), isAtPrompt {
            handleInput(record.dropFirst("input:".count))
        } else if record.hasPrefix("\u{1b}]133;C\u{7}") {
            let fields = record.dropFirst("\u{1b}]133;C\u{7}".count)
                .split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard fields.count == 2, let generation = Int(fields[0]), generation > lastGeneration, !fields[1].isEmpty else { return }
            endCommand(status: nil)
            lastGeneration = generation
            activeGeneration = generation
            commandStarted()
            onCommand?(String(fields[1]))
        } else if record.hasPrefix("\u{1b}]133;D;") {
            let fields = record.dropFirst("\u{1b}]133;D;".count).split(separator: "\u{7}", omittingEmptySubsequences: false)
            guard fields.count == 2, let generation = Int(fields[1]), generation == activeGeneration else { return }
            let status = Int(fields[0]).flatMap { (0...255).contains($0) ? $0 : nil }
            endCommand(status: status)
        } else if record.hasPrefix("activity:") {
            let fields = record.split(separator: ":", omittingEmptySubsequences: false)
            guard fields.count == 4, fields[1] == "begin" || fields[1] == "end",
                  let generation = Int(fields[2]), generation == activeGeneration,
                  fields[3].utf8.count == 36, let token = UUID(uuidString: String(fields[3])) else { return }
            onActivityRequest?(token, fields[1] == "begin")
        } else if record.hasPrefix(prompt) {
            let parts = record.dropFirst(prompt.count).split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, !parts[0].isEmpty, parts[1].hasPrefix("/") else { return }
            endCommand(status: nil)
            promptNumber = String(parts[0])
            isAtPrompt = true
            inputMayHaveChanged()
            let cwd = String(parts[1])
            promptKind = lastDirectory.map { $0 == cwd ? "prompt-return" : "directory-change" } ?? "first-prompt"
            lastDirectory = cwd
            acceptedEdit = nil
            displayedEdit = nil
            inputTime = nil
            onPrompt?(cwd)
        }
    }
    private func handleInput(_ record: Substring) {
        let fields = record.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
        guard let header = fields.first else { return }
        let state = header.split(separator: ":")
        guard state.count == 4, let nextEdit = Int(state[1]), nextEdit >= edit else { return }
        let changed = nextEdit != edit
        edit = nextEdit
        promptRevision = state[2] == "1" ? PromptRevision(generation: promptNumber, edit: edit) : nil
        hasHeldCommand = state[3] == "1"

        switch state[0] {
        case "buffer" where fields.count == 3:
            let buffer = String(fields[1])
            let suffix = fields[2].isEmpty ? nil : String(fields[2])
            guard GhostText.isSafeLine(buffer), suffix.map(GhostText.isSafeLine) != false else { return }
            if changed {
                pendingDisplay = nil
                if AutocompleteTrace.enabled {
                    inputKind = buffer.isEmpty ? promptKind : "typed"
                    inputTime = .now
                    trace("input")
                    if suffix != nil {
                        trace("zle-retained")
                        displayedEdit = edit
                    }
                    if let acceptedEdit, edit > acceptedEdit + 1 {
                        trace("post-accept-edit")
                        self.acceptedEdit = nil
                    }
                }
            }
            input = buffer
            visibleSuffix = suffix
            inputAfterCursor = ""
        case "trailing" where fields.count == 2:
            clearCompletionInput()
            inputAfterCursor = String(fields[1])
        default:
            clearCompletionInput()
        }
        onInput?()
    }

    private func endCommand(status: Int?) {
        guard activeGeneration != nil else { return }
        activeGeneration = nil
        onCommandEnd?(status)
    }
}
#endif
