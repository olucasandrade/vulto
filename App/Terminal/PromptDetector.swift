#if !RAIO_SKIP_GHOSTTY
import Darwin
import Dispatch
import Foundation
import GhosttyKit

@MainActor
final class PromptDetector {
    private let directory: URL
    private let source: any DispatchSourceRead
    private let descriptor: Int32
    private let environment: [String: String]
    private var pending = Data()
    private(set) var isAtPrompt = false
    private(set) var isInputEmpty = false
    var onPrompt: ((String) -> Void)?
    var onInput: ((String?) -> Void)?
    var onCommand: ((String) -> Void)?
    var onCommandEnd: ((Int) -> Void)?

    init?() {
        guard let script = Bundle.main.url(forResource: "raio-zshenv", withExtension: nil) else { return nil }
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("raio-prompt-\(UUID())", isDirectory: true)
        let fifo = directory.appendingPathComponent("events")
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try manager.copyItem(at: script, to: directory.appendingPathComponent(".zshenv"))
            guard mkfifo(fifo.path, 0o600) == 0 else { throw POSIXError(.EIO) }
        } catch {
            try? manager.removeItem(at: directory)
            return nil
        }
        let descriptor = open(fifo.path, O_RDWR | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            try? manager.removeItem(at: directory)
            return nil
        }
        self.directory = directory
        self.descriptor = descriptor
        let existing = ProcessInfo.processInfo.environment["ZDOTDIR"]
        environment = [
            "ZDOTDIR": directory.path,
            "RAIO_PROMPT_FIFO": fifo.path,
            "RAIO_ZDOTDIR_WAS_SET": existing == nil ? "0" : "1",
            "RAIO_ORIGINAL_ZDOTDIR": existing ?? "",
        ]
        source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.drain() }
        }
        source.setCancelHandler { _ = Darwin.close(descriptor) }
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
        isInputEmpty = false
        onInput?(nil)
    }

    func inputMayHaveChanged() { isInputEmpty = false }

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
                isAtPrompt = false
            }
        }
    }

    private func handle(_ record: String) {
        let prompt = "\u{1b}]133;B\u{7}"
        if record.hasPrefix("input:buffer:") {
            guard isAtPrompt else { return }
            let buffer = String(record.dropFirst("input:buffer:".count))
            isInputEmpty = buffer.isEmpty
            onInput?(buffer)
        } else if record == "input:hidden" {
            isInputEmpty = false
            onInput?(nil)
        } else if record.hasPrefix("\u{1b}]133;C\u{7}") {
            commandStarted()
            let command = String(record.dropFirst("\u{1b}]133;C\u{7}".count))
            if !command.isEmpty { onCommand?(command) }
        } else if record.hasPrefix("\u{1b}]133;D;"), record.hasSuffix("\u{7}") {
            let status = record.dropFirst("\u{1b}]133;D;".count).dropLast()
            if let code = Int(status) { onCommandEnd?(code) }
        } else if record.hasPrefix(prompt) {
            let cwd = String(record.dropFirst(prompt.count))
            guard cwd.hasPrefix("/") else { return }
            isAtPrompt = true
            isInputEmpty = true
            onPrompt?(cwd)
        }
    }
}
#endif
