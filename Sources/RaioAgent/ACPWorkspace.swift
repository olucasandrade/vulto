#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation
import RaioSecrets

struct ACPWorkspace {
    let root: URL
    private let fileLimit = 512 * 1024

    init(cwd: String) {
        let directory = URL(fileURLWithPath: cwd, isDirectory: true)
        root = Self.existingPath(directory) ?? directory.standardizedFileURL
    }

    func read(path: String, line: Int?, limit: Int?, redactor: SecretRedactor) throws -> String {
        guard line.map({ $0 > 0 }) != false, limit.map({ $0 > 0 }) != false else { throw Access.invalidRange }
        let file = try resolve(path)
        let data = try withParent(of: file) { parent in
            let descriptor = openat(parent, file.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else { throw Access.unreadable }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? handle.close() }
            var metadata = stat()
            guard fstat(descriptor, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
                  metadata.st_size <= fileLimit
            else { throw Access.unreadable }
            let data = try handle.read(upToCount: fileLimit + 1) ?? Data()
            guard data.count <= fileLimit else { throw Access.unreadable }
            return data
        }
        guard let text = String(data: data, encoding: .utf8) else { throw Access.unreadable }
        let redacted = redactor.redact(text)
        guard line != nil || limit != nil else { return redacted }
        let lines = redacted.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.dropFirst((line ?? 1) - 1).prefix(limit ?? lines.count).joined(separator: "\n")
    }

    func resolve(_ path: String) throws -> URL {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw Access.outsideWorkspace }
        let requested = URL(fileURLWithPath: path)
        let file: URL
        if let existing = Self.existingPath(requested) {
            file = existing
        } else if let parent = Self.existingPath(requested.deletingLastPathComponent()) {
            file = parent.appendingPathComponent(requested.lastPathComponent)
        } else {
            throw Access.outsideWorkspace
        }
        let relative = file.pathComponents.dropFirst(root.pathComponents.count)
        guard file.pathComponents.starts(with: root.pathComponents), !relative.isEmpty else {
            throw Access.outsideWorkspace
        }
        guard !(requested.pathComponents + relative).contains(where: { name in
            let lower = name.lowercased()
            return lower == ".env" || lower.hasPrefix(".env.") ||
                [".zsh_history", ".bash_history", "fish_history", ".ssh", ".aws"].contains(lower)
        }) else { throw Access.protectedFile }
        return file
    }

    func write(_ content: String, to file: URL) throws {
        guard content.utf8.count <= fileLimit else { throw Access.unwritable }
        try withParent(of: file) { parent in
            let name = file.lastPathComponent
            var metadata = stat()
            let exists = fstatat(parent, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0
            if exists && metadata.st_mode & S_IFMT != S_IFREG { throw Access.unwritable }
            let temporary = ".raio-write-" + UUID().uuidString
            let descriptor = openat(parent, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw Access.unwritable }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer {
                try? handle.close()
                _ = unlinkat(parent, temporary, 0)
            }
            let mode = exists ? metadata.st_mode & 0o777 : 0o644
            try handle.write(contentsOf: Data(content.utf8))
            guard fchmod(descriptor, mode) == 0, renameat(parent, temporary, parent, name) == 0 else {
                throw Access.unwritable
            }
        }
    }

    private static func existingPath(_ url: URL) -> URL? {
        guard let resolved = realpath(url.path, nil) else { return nil }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved))
    }

    private func withParent<T>(of file: URL, _ body: (Int32) throws -> T) throws -> T {
        // Walk from the filesystem root with no symlink following after path validation.
        var directory = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { throw Access.outsideWorkspace }
        defer { _ = close(directory) }
        for component in file.pathComponents.dropFirst().dropLast() {
            let next = openat(directory, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw Access.outsideWorkspace }
            _ = close(directory)
            directory = next
        }
        return try body(directory)
    }

    enum Access: LocalizedError {
        case invalidRange
        case outsideWorkspace
        case protectedFile
        case unreadable
        case unwritable

        var errorDescription: String? {
            switch self {
            case .invalidRange: "The requested line range is invalid."
            case .outsideWorkspace: "The path is outside the session directory or its parent changed."
            case .protectedFile: "Raio does not share this file with agents."
            case .unreadable: "The file must be readable UTF-8 text and at most 512 KiB."
            case .unwritable: "The file could not be written."
            }
        }
    }
}
