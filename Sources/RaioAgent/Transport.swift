import Dispatch
import Foundation
import RaioCore

public protocol JSONRPCTransport: Sendable {
    func send(_ message: JSONRPCMessage) async throws
    func receiveNext() async throws -> JSONRPCMessage
}

public struct TransportTimeout: Error, Equatable, Sendable {}

public actor MemoryTransport: JSONRPCTransport {
    private var sentBuffer: [JSONRPCMessage] = []
    private var sentWaiters: [CheckedContinuation<JSONRPCMessage, Never>] = []
    private var inbound: [JSONRPCMessage] = []
    private var receiveWaiters: [CheckedContinuation<JSONRPCMessage, any Error>] = []

    public init() {}

    public func send(_ message: JSONRPCMessage) {
        if sentWaiters.isEmpty {
            sentBuffer.append(message)
        } else {
            sentWaiters.removeFirst().resume(returning: message)
        }
    }

    public func receiveNext() async throws -> JSONRPCMessage {
        if !inbound.isEmpty {
            return inbound.removeFirst()
        }
        return try await withCheckedThrowingContinuation { continuation in
            receiveWaiters.append(continuation)
        }
    }

    public func enqueue(_ message: JSONRPCMessage) {
        if receiveWaiters.isEmpty {
            inbound.append(message)
        } else {
            receiveWaiters.removeFirst().resume(returning: message)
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
        let waiters = receiveWaiters
        receiveWaiters.removeAll()
        for waiter in waiters {
            waiter.resume(throwing: error)
        }
    }
}

public enum ProcessTransportError: Error, Equatable, Sendable {
    case notStarted
    case alreadyStarted
    case executableMissing(String)
    case processExited
}

/// Owns one child process and speaks newline-delimited JSON-RPC on its pipes.
/// stdout is ACP (or Codex app-server). stderr is logged and never parsed as protocol.
public actor ProcessTransport: JSONRPCTransport {
    private let executable: String
    private let arguments: [String]
    private let environment: [String: String]?
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var stderrHandle: FileHandle?
    private var framer = NewlineFramer()
    private var buffered: [JSONRPCMessage] = []
    private var waiters: [CheckedContinuation<JSONRPCMessage, any Error>] = []
    private var readTask: Task<Void, Never>?
    private var terminated = false

    public init(executable: String, arguments: [String], environment: [String: String]? = nil) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
    }

    public func start() throws {
        if process != nil {
            throw ProcessTransportError.alreadyStarted
        }
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw ProcessTransportError.executableMissing(executable)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment {
            var merged = ProcessInfo.processInfo.environment
            for (key, value) in environment {
                merged[key] = value
            }
            process.environment = merged
        }
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        try process.run()
        self.process = process
        stdinHandle = stdinPipe.fileHandleForWriting
        stdoutHandle = stdoutPipe.fileHandleForReading
        stderrHandle = stderrPipe.fileHandleForReading
        readTask = Task {
            await self.readLoop()
        }
    }

    public func send(_ message: JSONRPCMessage) async throws {
        guard let stdinHandle, process?.isRunning == true else {
            throw ProcessTransportError.notStarted
        }
        let data = try NewlineFramer.encode(message)
        try stdinHandle.write(contentsOf: data)
    }

    public func receiveNext() async throws -> JSONRPCMessage {
        if !buffered.isEmpty {
            return buffered.removeFirst()
        }
        if terminated {
            throw ProcessTransportError.processExited
        }
        return try await withCheckedThrowingContinuation { continuation in
            waiters.append(continuation)
        }
    }

    public func stop() {
        readTask?.cancel()
        process?.terminate()
        terminated = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume(throwing: ProcessTransportError.processExited)
        }
    }

    private func readLoop() async {
        guard let stdout = stdoutHandle, let stderr = stderrHandle else {
            finish(ProcessTransportError.notStarted)
            return
        }
        let stderrTask = Task.detached {
            Self.drainStderr(stderr)
        }
        let chunks = AsyncStream<Data> { continuation in
            DispatchQueue(label: "sh.raio.app.process-stdout").async {
                while true {
                    let data = stdout.readData(ofLength: 4096)
                    if data.isEmpty {
                        continuation.finish()
                        return
                    }
                    continuation.yield(data)
                }
            }
        }
        for await data in chunks {
            do {
                let messages = try framer.append(data)
                for message in messages {
                    deliver(message)
                }
            } catch {
                finish(error)
                stderrTask.cancel()
                return
            }
        }
        finish(ProcessTransportError.processExited)
        stderrTask.cancel()
    }

    private func deliver(_ message: JSONRPCMessage) {
        if waiters.isEmpty {
            buffered.append(message)
        } else {
            waiters.removeFirst().resume(returning: message)
        }
    }

    private func finish(_ error: any Error) {
        terminated = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume(throwing: error)
        }
    }

    private static func drainStderr(_ handle: FileHandle) {
        while true {
            let data = handle.readData(ofLength: 4096)
            if data.isEmpty {
                return
            }
            if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                RaioLog.debug(text, category: "agent.stderr")
            }
        }
    }
}
