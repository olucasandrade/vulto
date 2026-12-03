import Foundation

public enum PackageScripts {
    public enum Manager: String, CaseIterable, Sendable {
        case npm, pnpm, yarn, bun

        fileprivate var lockfiles: [String] {
            switch self {
            case .npm: ["package-lock.json", "npm-shrinkwrap.json"]
            case .pnpm: ["pnpm-lock.yaml"]
            case .yarn: ["yarn.lock"]
            case .bun: ["bun.lock", "bun.lockb"]
            }
        }
    }

    public enum Failure: Error, Equatable, Sendable {
        case notFound, unreadable, oversized, malformed, unsupportedManager, cancelled
    }

    public struct Project: Equatable, Sendable {
        public let directory: String
        public let scripts: [String]
        public let managers: [Manager]

        public init(directory: String, scripts: [String], managers: [Manager]) {
            self.directory = directory
            self.scripts = scripts
            self.managers = managers
        }
    }

    private struct Manifest {
        let scripts: [String]
        let manager: Result<Manager, Failure>?
    }

    public static func nearest(to cwd: String) -> [String]? {
        do {
            return try nearestManifest(in: directories(from: cwd, through: nil)).manifest.scripts
        } catch Failure.notFound {
            return []
        } catch {
            return nil
        }
    }

    public static func discover(from cwd: String, worktree: String?) -> Result<Project, Failure> {
        let directories = directories(from: cwd, through: worktree)
        do {
            let (offset, manifest) = try nearestManifest(in: directories)
            let package = directories[offset].path
            guard !manifest.scripts.isEmpty else {
                return .success(.init(directory: package, scripts: [], managers: []))
            }

            var manager = try manifest.manager?.get()
            if manager == nil, worktree != nil {
                for directory in directories.dropFirst(offset + 1) {
                    if Task.isCancelled { throw Failure.cancelled }
                    if let declared = try read(in: directory)?.manager {
                        manager = try declared.get()
                        break
                    }
                }
            }
            let managers = manager.map { [$0] } ?? lockfileManagers(in: directories.dropFirst(offset))
            return .success(.init(directory: package, scripts: manifest.scripts, managers: managers))
        } catch let failure as Failure {
            return .failure(failure)
        } catch {
            return .failure(.unreadable)
        }
    }

    private static func directories(from cwd: String, through worktree: String?) -> [URL] {
        var directory = URL(fileURLWithPath: cwd, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        let root = worktree.map { URL(fileURLWithPath: $0, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL }
        var ancestors: [URL] = []
        while !Task.isCancelled {
            ancestors.append(directory)
            let parent = directory.deletingLastPathComponent()
            if directory.path == root?.path || directory.path == "/" || directory.path == parent.path { break }
            directory = parent
        }
        return ancestors
    }

    private static func nearestManifest(in directories: [URL]) throws -> (offset: Int, manifest: Manifest) {
        for (offset, directory) in directories.enumerated() {
            if Task.isCancelled { throw Failure.cancelled }
            if let manifest = try read(in: directory) { return (offset, manifest) }
        }
        if Task.isCancelled { throw Failure.cancelled }
        throw Failure.notFound
    }

    private static func read(in directory: URL) throws -> Manifest? {
        let file = directory.appendingPathComponent("package.json").resolvingSymlinksInPath()
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            return nil
        } catch {
            throw Failure.unreadable
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let handle = try? FileHandle(forReadingFrom: file) else { throw Failure.unreadable }
        defer { try? handle.close() }
        let limit = 1_048_576
        guard let data = try? handle.read(upToCount: limit + 1) else { throw Failure.unreadable }
        guard data.count <= limit else { throw Failure.oversized }
        guard let document = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Failure.malformed
        }
        let names = (document["scripts"] as? [String: Any] ?? [:]).compactMap { name, body in
            body is String && !name.isEmpty && !name.hasPrefix("-")
                && !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) ? name : nil
        }
        let manager: Result<Manager, Failure>? = document["packageManager"].map { value in
            guard let field = value as? String,
                  let name = field.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).first,
                  let manager = Manager(rawValue: String(name)), !field.hasSuffix("@")
            else { return .failure(.unsupportedManager) }
            return .success(manager)
        }
        return Manifest(scripts: names.sorted(), manager: manager)
    }

    private static func lockfileManagers(in directories: ArraySlice<URL>) -> [Manager] {
        for directory in directories {
            let matches = Manager.allCases.filter { manager in
                manager.lockfiles.contains { FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path) }
            }
            if !matches.isEmpty { return matches }
        }
        return [.npm]
    }
}
