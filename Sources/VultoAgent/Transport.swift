#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Dispatch
import Foundation
import VultoCore
import VultoSecrets

public protocol JSONRPCTransport: Sendable {
    func send(_ message: JSONRPCMessage) async throws
    func receiveNext() async throws -> JSONRPCMessage
}

public struct TransportTimeout: Error, Equatable, Sendable {}

public actor MemoryTransport: JSONRPCTransport {
    private var sentBuffer: [JSONRPCMessage] = []
    private var sentWaiters: [CheckedContinuation<JSONRPCMessage, Never>] = []
    private var inbound: [JSONRPCMessage] = []
    private struct Receiver {
        let id: UUID
        let continuation: CheckedContinuation<JSONRPCMessage, any Error>
    }

    private var receiveWaiters: [Receiver] = []
    private var failure: (any Error)?

    public init() {}

    public func send(_ message: JSONRPCMessage) {
        if sentWaiters.isEmpty {
            sentBuffer.append(message)
        } else {
            sentWaiters.removeFirst().resume(returning: message)
        }
    }

    public func receiveNext() async throws -> JSONRPCMessage {
        try Task.checkCancellation()
        if !inbound.isEmpty { return inbound.removeFirst() }
        if let failure { throw failure }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                receiveWaiters.append(Receiver(id: id, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancelReceive(id) }
        }
    }

    private func cancelReceive(_ id: UUID) {
        guard let index = receiveWaiters.firstIndex(where: { $0.id == id }) else { return }
        receiveWaiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    public func enqueue(_ message: JSONRPCMessage) {
        if receiveWaiters.isEmpty {
            inbound.append(message)
        } else {
            receiveWaiters.removeFirst().continuation.resume(returning: message)
        }
    }

    public func nextSent() async -> JSONRPCMessage {
        if !sentBuffer.isEmpty {
            return sentBuffer.removeFirst()
        }
        return await withCheckedContinuation { continuation in
            sentWaiters.append(continuation)
        }
    }

    public func fail(_ error: any Error) {
        failure = error
        let waiters = receiveWaiters
        receiveWaiters.removeAll()
        for waiter in waiters {
            waiter.continuation.resume(throwing: error)
        }
    }
}

public enum ProcessTransportError: LocalizedError, Equatable, Sendable {
    case notStarted
    case alreadyStarted
    case executableMissing(String)
    case processExited

    public var errorDescription: String? {
        switch self {
        case .notStarted: "The agent process is not running."
        case .alreadyStarted: "The agent process is already running."
        case .executableMissing(let path): "Could not run the agent at \(path)."
        case .processExited: "The agent process exited."
        }
    }
}

/// Owns one child process and its newline-delimited JSON-RPC stream.
public actor ProcessTransport: JSONRPCTransport {
    public enum WireFormat: Sendable { case jsonRPC, claudeEvents, commandJSON }

    private let wireFormat: WireFormat
    private let executable: String
    private let arguments: [String]
    private let environment: [String: String]?
    private let workingDirectory: URL?
    private let inheritEnvironment: Bool
    private let redactor: SecretRedactor
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var readTask: Task<Void, Never>?
    private var stderrTask: Task<Void, Never>?
    private var framer = NewlineFramer()
    private var buffered: [JSONRPCMessage] = []
    private var waiters: [CheckedContinuation<JSONRPCMessage, any Error>] = []
    private var terminalError: (any Error)?

    public init(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        workingDirectory: URL? = nil,
        inheritEnvironment: Bool = true,
        redactor: SecretRedactor = SecretRedactor(),
        wireFormat: WireFormat = .jsonRPC
    ) {
        self.wireFormat = wireFormat
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.inheritEnvironment = inheritEnvironment
        self.redactor = redactor.includingEnvironment()
    }

    public func start() throws {
        guard process == nil, terminalError == nil else { throw ProcessTransportError.alreadyStarted }
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw ProcessTransportError.executableMissing(executable)
        }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: executable)
        child.arguments = arguments
        child.currentDirectoryURL = workingDirectory
        if environment != nil || !inheritEnvironment {
            let inherited = inheritEnvironment ? ProcessInfo.processInfo.environment : [:]
            child.environment = inherited.merging(environment ?? [:]) { _, override in override }
        }
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        child.standardInput = stdinPipe
        child.standardOutput = stdoutPipe
        child.standardError = stderrPipe
        try child.run()
        process = child
        stdinHandle = stdinPipe.fileHandleForWriting
        let stdout = Self.chunks(from: stdoutPipe.fileHandleForReading, label: "agent.stdout")
        let stderr = Self.chunks(from: stderrPipe.fileHandleForReading, label: "agent.stderr")
        readTask = Task { await readOutput(stdout) }
        stderrTask = Task { await readErrors(stderr) }
    }

    public func send(_ message: JSONRPCMessage) async throws {
        if let terminalError { throw terminalError }
        guard let stdinHandle, process?.isRunning == true else { throw ProcessTransportError.notStarted }
        if wireFormat == .claudeEvents {
            var line = try JSONEncoder().encode(message.params ?? .null)
            line.append(10)
            try stdinHandle.write(contentsOf: line)
        } else {
            try stdinHandle.write(contentsOf: NewlineFramer.encode(message))
        }
    }

    public func receiveNext() async throws -> JSONRPCMessage {
        if !buffered.isEmpty { return buffered.removeFirst() }
        if let terminalError { throw terminalError }
        return try await withCheckedThrowingContinuation { waiters.append($0) }
    }

    public func stop() {
        finish(ProcessTransportError.processExited)
        readTask?.cancel()
        stderrTask?.cancel()
    }

    private func readOutput(_ chunks: AsyncThrowingStream<Data, any Error>) async {
        do {
            if wireFormat == .commandJSON {
                var output = Data()
                for try await part in chunks {
                    guard output.count + part.count <= 32_768 else {
                        throw ACPDecodeError.malformed("Agent status returned too much data.")
                    }
                    output.append(part)
                }
                let status = try JSONDecoder().decode(JSONValue.self, from: output)
                deliver(JSONRPCMessage(jsonrpc: nil, result: status))
                finish(ProcessTransportError.processExited)
                return
            }
            for try await data in chunks {
                let format = wireFormat
                for message in try framer.append(data, decode: { payload in
                    if format == .claudeEvents {
                        return JSONRPCMessage(jsonrpc: nil, params: try JSONDecoder().decode(JSONValue.self, from: payload))
                    }
                    return try JSONDecoder().decode(JSONRPCMessage.self, from: payload)
                }) {
                    deliver(message)
                }
            }
            finish(ProcessTransportError.processExited)
        } catch {
            finish(error)
        }
    }

    private func deliver(_ message: JSONRPCMessage) {
        if waiters.isEmpty { buffered.append(message) }
        else { waiters.removeFirst().resume(returning: message) }
    }

    private func readErrors(_ chunks: AsyncThrowingStream<Data, any Error>) async {
        // Drain stderr separately. Log complete lines so a secret split across pipe reads is still redacted.
        var line = Data()
        var overflow = false
        do {
            for try await chunk in chunks {
                for byte in chunk {
                    if byte == 10 {
                        if !overflow { logErrorLine(line) }
                        line.removeAll(keepingCapacity: true)
                        overflow = false
                    } else if line.count < 16_384 {
                        line.append(byte)
                    } else {
                        overflow = true
                    }
                }
            }
        } catch {
            VultoLog.debug("Could not read agent stderr", category: "agent")
        }
        if !overflow { logErrorLine(line) }
    }

    private func logErrorLine(_ line: Data) {
        if let text = String(data: line, encoding: .utf8), !text.isEmpty {
            VultoLog.debug(redactor.redact(text), category: "agent.stderr")
        }
    }

    private func finish(_ error: any Error) {
        guard terminalError == nil else { return }
        terminalError = error
        try? stdinHandle?.close()
        stdinHandle = nil
        if process?.isRunning == true { process?.terminate() }
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume(throwing: error) }
    }

    private static func chunks(
        from handle: FileHandle,
        label: String
    ) -> AsyncThrowingStream<Data, any Error> {
        AsyncThrowingStream { continuation in
            DispatchQueue(label: "sh.vulto.app." + label).async {
                defer { try? handle.close() }
                var buffer = [UInt8](repeating: 0, count: 4096)
                // The Foundation read APIs can wait to fill a buffer even when a whole RPC line is available.
                while true {
                    let count = buffer.withUnsafeMutableBytes {
                        read(handle.fileDescriptor, $0.baseAddress, $0.count)
                    }
                    if count > 0 {
                        if case .terminated = continuation.yield(Data(buffer.prefix(count))) { return }
                    } else if count == 0 {
                        continuation.finish()
                        return
                    } else if errno != EINTR {
                        let error = POSIXErrorCode(rawValue: errno) ?? .EIO
                        continuation.finish(throwing: POSIXError(error))
                        return
                    }
                }
            }
        }
    }
}
