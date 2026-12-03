import CryptoKit
import Foundation
import VultoCore

actor OpenCodeInstaller {
    static let shared = OpenCodeInstaller()
    private var installation: Task<String, any Error>?

    func install(home: URL) async throws -> String {
        if let installation { return try await installation.value }
        let task = Task { try await Self.installPinnedBinary(home: home) }
        installation = task
        defer { installation = nil }
        return try await task.value
    }

    private static func installPinnedBinary(home: URL) async throws -> String {
        let files = FileManager.default
        let agents = VultoPaths.agentsDirectory(home: home)
        let destination = agents.appendingPathComponent("opencode-\(PinnedBinary.openCodeVersion)", isDirectory: true)
        let executable = destination.appendingPathComponent("opencode").path
        if files.isExecutableFile(atPath: executable) { return executable }
        try files.createDirectory(at: agents, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let staging = agents.appendingPathComponent(".install-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: staging) }

        #if arch(x86_64)
        let archiveURL = PinnedBinary.openCodeDarwinIntelURL
        let expectedHash = PinnedBinary.openCodeDarwinIntelSHA256
        #else
        let archiveURL = PinnedBinary.openCodeDarwinArm64URL
        let expectedHash = PinnedBinary.openCodeDarwinArm64SHA256
        #endif
        let (zip, response) = try await URLSession.shared.download(from: archiveURL)
        defer { try? files.removeItem(at: zip) }
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
            throw InstallError.download
        }
        guard try sha256(of: zip) == expectedHash else { throw InstallError.checksum }
        try await extract(zip, to: staging)

        let binary = staging.appendingPathComponent("opencode")
        guard try binary.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw InstallError.archive
        }
        let output = staging.appendingPathComponent("verified", isDirectory: true)
        try files.createDirectory(at: output, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let verified = output.appendingPathComponent("opencode")
        try files.moveItem(at: binary, to: verified)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: verified.path)
        do {
            try files.moveItem(at: output, to: destination)
        } catch {
            if !files.isExecutableFile(atPath: executable) { throw error }
        }
        return executable
    }

    private static func sha256(of file: URL) throws -> String {
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        var hash = SHA256()
        while let chunk = try reader.read(upToCount: 64 * 1024), !chunk.isEmpty {
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func extract(_ archive: URL, to directory: URL) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archive.path, directory.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, any Error>) in
            process.terminationHandler = { process in
                if process.terminationStatus == 0 { completion.resume() }
                else { completion.resume(throwing: InstallError.archive) }
            }
            do { try process.run() }
            catch { completion.resume(throwing: error) }
        }
    }

    private enum InstallError: LocalizedError {
        case download
        case checksum
        case archive

        var errorDescription: String? {
            switch self {
            case .download: "Could not download OpenCode."
            case .checksum: "The OpenCode download failed its checksum."
            case .archive: "Could not unpack the OpenCode download."
            }
        }
    }
}
