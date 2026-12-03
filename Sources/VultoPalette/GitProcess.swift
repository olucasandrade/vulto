#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation

enum GitProcess {
    struct Result {
        let output: String
        let outputIsUTF8: Bool
        let errors: String
        let exitCode: Int32?
        var succeeded: Bool { exitCode == 0 }
    }

    struct Limits {
        var timeout: Duration = .milliseconds(750)
        var outputBytes = 256 * 1024
    }

    static func run(
        _ executable: URL, cwd: String, arguments: [String], limits: Limits? = nil, ignoreRepositoryEnvironment: Bool = false
    ) throws -> Result {
        let output = Pipe()
        let errors = Pipe()
        #if os(Linux)
        var actions = posix_spawn_file_actions_t()
        #else
        var actions: posix_spawn_file_actions_t?
        #endif
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
        for (pipe, destination) in [(output, STDOUT_FILENO), (errors, STDERR_FILENO)] {
            let writer = pipe.fileHandleForWriting.fileDescriptor
            let reader = pipe.fileHandleForReading.fileDescriptor
            for fd in [writer, reader] {
                guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
            try check(posix_spawn_file_actions_adddup2(&actions, writer, destination))
            try check(posix_spawn_file_actions_addclose(&actions, writer))
            try check(posix_spawn_file_actions_addclose(&actions, reader))
        }

        var environment = ProcessInfo.processInfo.environment
        if ignoreRepositoryEnvironment {
            for name in ["GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_NAMESPACE"] {
                environment.removeValue(forKey: name)
            }
        }
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["LC_ALL"] = "C"
        var argv = ([executable.path, "-C", cwd] + arguments).map { strdup($0) }
        var envp = environment.map { strdup("\($0.key)=\($0.value)") }
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        guard argv.allSatisfy({ $0 != nil }), envp.allSatisfy({ $0 != nil }) else { throw POSIXError(.ENOMEM) }
        argv.append(nil)
        envp.append(nil)

        // The two streams are drained before waiting, without Foundation's run-loop subprocess wait.
        var pid: pid_t = 0
        try check(posix_spawn(&pid, executable.path, &actions, nil, &argv, &envp))
        try? output.fileHandleForWriting.close()
        try? errors.fileHandleForWriting.close()

        let deadline = limits.map { ContinuousClock.now + $0.timeout }
        let data: [Data]
        let status: Int32
        do {
            data = try collect(
                [output.fileHandleForReading.fileDescriptor, errors.fileHandleForReading.fileDescriptor],
                deadline: deadline, outputBytes: limits?.outputBytes
            )
            status = try reap(pid, deadline: deadline)
        } catch {
            _ = kill(pid, limits == nil ? SIGTERM : SIGKILL)
            _ = try? reap(pid)
            throw error
        }
        let decodedOutput = String(data: data[0], encoding: .utf8)
        return Result(
            output: decodedOutput ?? String(decoding: data[0], as: UTF8.self),
            outputIsUTF8: decodedOutput != nil,
            errors: String(decoding: data[1], as: UTF8.self),
            exitCode: status & 0x7f == 0 ? (status >> 8) & 0xff : nil
        )
    }

    private static func collect(
        _ descriptors: [Int32], deadline: ContinuousClock.Instant?, outputBytes: Int?
    ) throws -> [Data] {
        var events = descriptors.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
        var data = descriptors.map { _ in Data() }
        var buffer = [UInt8](repeating: 0, count: 8192)
        while events.contains(where: { $0.fd >= 0 }) {
            try checkDeadline(deadline)
            let ready = poll(&events, nfds_t(events.count), deadline == nil ? -1 : 20)
            if ready < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            for index in events.indices where events[index].fd >= 0 && events[index].revents != 0 {
                let fd = events[index].fd
                let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                if count > 0 {
                    data[index].append(contentsOf: buffer.prefix(count))
                    if let outputBytes, data[index].count > outputBytes { throw POSIXError(.EFBIG) }
                } else if count == 0 {
                    events[index].fd = -1
                } else if errno != EINTR {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }
        return data
    }

    private static func checkDeadline(_ deadline: ContinuousClock.Instant?) throws {
        guard let deadline else { return }
        try Task.checkCancellation()
        if .now >= deadline { throw POSIXError(.ETIMEDOUT) }
    }

    private static func reap(_ pid: pid_t, deadline: ContinuousClock.Instant? = nil) throws -> Int32 {
        var status: Int32 = 0
        while true {
            try checkDeadline(deadline)
            let result = waitpid(pid, &status, deadline == nil ? 0 : WNOHANG)
            if result > 0 { return status }
            if result == 0 {
                usleep(1_000)
            } else if errno != EINTR {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }

    private static func check(_ error: Int32) throws {
        if error != 0 { throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO) }
    }
}
