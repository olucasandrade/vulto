#if !VULTO_SKIP_GHOSTTY
import Darwin
import Dispatch
import Foundation
import GhosttyKit

@MainActor
final class PromptDetector {
    private let directory: URL
    private let source: any DispatchSourceRead
    private let descriptor: Int32
    private let suggestionDescriptor: Int32
    private var promptNumber = ""
    private(set) var visibleSuffix: String?
    private let environment: [String: String]
    private var pending = Data()
    private var pendingCommands = Set<String>()
    var onCommands: ((Set<String>) -> Void)?
    private(set) var isAtPrompt = false
    private(set) var input: String?
    var isInputEmpty: Bool { input == "" }
    var onPrompt: ((String) -> Void)?
    var onInput: (() -> Void)?
    var onCommand: ((String) -> Void)?
    var onCommandEnd: ((Int) -> Void)?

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
        environment = [
            "ZDOTDIR": directory.path,
            "VULTO_PROMPT_FIFO": fifo.path,
            "VULTO_SUGGESTION_FIFO": suggestionFIFO.path,
            "VULTO_ZDOTDIR_WAS_SET": existing == nil ? "0" : "1",
            "VULTO_ORIGINAL_ZDOTDIR": existing ?? "",
        ]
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
        input = nil
        visibleSuffix = nil
    }

    func show(_ suggestion: TerminalAutocomplete.Suggestion?) {
        guard !promptNumber.isEmpty else { return }
        visibleSuffix = nil
        _ = sendFrame("show", prefix: suggestion?.prefix ?? "", text: suggestion?.suffix ?? "")
    }

    func replaceInput(with suggestion: TerminalAutocomplete.Suggestion) -> Bool {
        sendFrame("replace", prefix: suggestion.prefix, text: suggestion.command)
    }

    func insertCommand(_ command: String) -> Bool {
        guard isAtPrompt, let input else { return false }
        return sendFrame("insert", prefix: input, text: command)
    }

    private func sendFrame(_ action: String, prefix: String, text: String) -> Bool {
        let frame = "\(promptNumber)\t\(action)\t\(prefix)\t\(text)\n"
        let limit = fpathconf(suggestionDescriptor, _PC_PIPE_BUF)
        guard frame.utf8.count <= limit else { return false }
        return frame.utf8CString.withUnsafeBufferPointer { bytes in
            Darwin.write(suggestionDescriptor, bytes.baseAddress, bytes.count - 1) == bytes.count - 1
        }
    }

    func stop() {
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
        } else if record.hasPrefix("shown:"), isAtPrompt {
            let parts = record.dropFirst("shown:".count).split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0] == promptNumber else { return }
            visibleSuffix = parts[1].isEmpty ? nil : String(parts[1])
        } else if record.hasPrefix("input:buffer:") {
            guard isAtPrompt else { return }
            let buffer = String(record.dropFirst("input:buffer:".count))
            if input != buffer { visibleSuffix = nil }
            input = buffer
            onInput?()
        } else if record == "input:hidden" {
            inputMayHaveChanged()
            onInput?()
        } else if record.hasPrefix("\u{1b}]133;C\u{7}") {
            commandStarted()
            let command = String(record.dropFirst("\u{1b}]133;C\u{7}".count))
            if !command.isEmpty { onCommand?(command) }
        } else if record.hasPrefix("\u{1b}]133;D;"), record.hasSuffix("\u{7}") {
            let status = record.dropFirst("\u{1b}]133;D;".count).dropLast()
            if let code = Int(status) { onCommandEnd?(code) }
        } else if record.hasPrefix(prompt) {
            let parts = record.dropFirst(prompt.count).split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, !parts[0].isEmpty, parts[1].hasPrefix("/") else { return }
            promptNumber = String(parts[0])
            isAtPrompt = true
            input = nil
            visibleSuffix = nil
            onPrompt?(String(parts[1]))
        }
    }
}
#endif
