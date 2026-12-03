import Foundation
import VultoCore

public struct PaletteSnapshot: Sendable {
    public let repositoryRoot: String?
    public let items: [PaletteItem]
    public let filesWereCapped: Bool

    public init(repositoryRoot: String?, items: [PaletteItem], filesWereCapped: Bool) {
        self.repositoryRoot = repositoryRoot
        self.items = items
        self.filesWereCapped = filesWereCapped
    }
}

public struct PaletteSnippet: Codable, Sendable {
    public let title: String
    public let command: String

    public init(title: String, command: String) {
        self.title = title
        self.command = command
    }
}

public final class PaletteIndex: @unchecked Sendable {
    private let support: URL
    private let git: URL?
    private let recentLock = NSLock()
    public static let fileLimit = 20_000

    public init(support: URL, git: URL? = PaletteIndex.findGit()) {
        self.support = support
        self.git = git
    }

    public static func findGit() -> URL? {
        let search = (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin"
        for folder in search.split(separator: ":") where folder.hasPrefix("/") {
            let candidate = URL(fileURLWithPath: String(folder)).appendingPathComponent("git")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    public func load(cwd: String, actions: [PaletteItem], includeFiles: Bool = true) -> PaletteSnapshot {
        let root = repositoryRoot(cwd: cwd)
        let names: [String]
        if !includeFiles {
            names = []
        } else if let root, git == nil {
            names = Self.walk(root: root)
        } else if let root, let output = try? run(["ls-files", "-z", "--cached"], cwd: root) {
            names = output.split(separator: "\0", maxSplits: Self.fileLimit).map(String.init)
        } else {
            names = []
        }
        let files = names.prefix(Self.fileLimit).map { path in
            PaletteItem(id: "file:" + path, title: path, subtitle: "File", kind: .file, payload: path)
        }
        let branches = root.flatMap { try? localBranches(cwd: $0) }?.map { name in
            PaletteItem(id: "branch:" + name, title: name, subtitle: "Branch", kind: .branch, payload: name)
        } ?? []
        let recent = recentDirectories().map { directory in
            PaletteItem(id: "directory:" + directory, title: directory, subtitle: "Recent directory", kind: .directory, payload: directory)
        }
        let snippets: [PaletteSnippet] = decode("snippets.json") ?? []
        let commands = snippets.enumerated().compactMap { index, snippet -> PaletteItem? in
            guard !snippet.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return PaletteItem(id: "snippet:\(index)", title: snippet.title, subtitle: "Snippet", kind: .command, payload: snippet.command)
        }
        var items = recent
        items.append(contentsOf: files.prefix(50))
        items.append(contentsOf: actions)
        items.append(contentsOf: branches)
        items.append(contentsOf: commands)
        items.append(contentsOf: files.dropFirst(50))
        return PaletteSnapshot(
            repositoryRoot: root,
            items: items,
            filesWereCapped: names.count > Self.fileLimit
        )
    }

    public func localBranches(cwd: String, bounded: Bool = false) throws -> [String] {
        guard let git else { throw POSIXError(.ENOENT) }
        let result = try GitProcess.run(
            git, cwd: cwd, arguments: ["for-each-ref", "--format=%(refname:lstrip=2)", "refs/heads/"],
            limits: bounded ? .init() : nil
        )
        guard result.succeeded else { throw POSIXError(.EIO) }
        return result.output.split(separator: "\n").map(String.init)
    }

    public enum CurrentBranch: Equatable, Sendable {
        case named(String), detached, notRepository, unavailable
    }

    public func currentBranch(cwd: String) -> CurrentBranch {
        guard let git, let result = try? GitProcess.run(
            git, cwd: cwd, arguments: ["symbolic-ref", "--quiet", "--short", "HEAD"], limits: .init(), ignoreRepositoryEnvironment: true
        ) else { return .unavailable }
        if result.exitCode == 1 && result.errors.isEmpty { return .detached }
        if result.errors.hasPrefix("fatal: not a git repository") { return .notRepository }
        guard result.succeeded, result.outputIsUTF8, result.output.hasSuffix("\n") else { return .unavailable }
        let branch = String(result.output.dropLast())
        guard !branch.isEmpty, !branch.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return .unavailable }
        return .named(branch)
    }

    /// Creates a sibling checkout at HEAD without changing the originating shell or index.
    public func createWorktree(cwd: String, branch: String) throws -> String {
        guard let git else { throw WorkspaceError("Git is unavailable.") }
        func command(_ args: [String]) throws -> String {
            let result = try GitProcess.run(git, cwd: cwd, arguments: args, ignoreRepositoryEnvironment: true)
            guard result.succeeded else { throw WorkspaceError(result.errors.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return result.output
        }
        // check-ref-format --branch also accepts checkout shorthand such as @{-1}.
        guard !branch.isEmpty, !branch.hasPrefix("-"), branch != "HEAD",
              !branch.contains("@{") else { throw WorkspaceError("Enter a new Git branch name.") }
        _ = try command(["check-ref-format", "refs/heads/" + branch])
        let root = try command(["rev-parse", "--show-toplevel"])
        let checkout = URL(fileURLWithPath: String(root.dropLast()))
        let suffix = branch.replacingOccurrences(of: "/", with: "-")
        let destination = checkout.deletingLastPathComponent()
            .appendingPathComponent(checkout.lastPathComponent + "-" + suffix)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw WorkspaceError("A directory already exists at " + destination.path)
        }
        _ = try command(["worktree", "add", "-b", branch, "--", destination.path, "HEAD"])
        return destination.path
    }

    private struct WorkspaceError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) {
            errorDescription = message.isEmpty ? "Git rejected this worktree or branch name." : message
        }
    }

    public func recordDirectory(_ directory: String) {
        guard directory.hasPrefix("/") else { return }
        recentLock.withLock {
            var recent: [String] = decode("recent-directories.json") ?? []
            if recent.first == directory { return }
            recent.removeAll { $0 == directory }
            recent.insert(directory, at: 0)
            do {
                try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
                let data = try JSONEncoder().encode(Array(recent.prefix(50)))
                try data.write(to: support.appendingPathComponent("recent-directories.json"), options: .atomic)
            } catch {
                VultoLog.error("Could not save quick-open directories", category: "palette")
            }
        }
    }

    public func recentDirectories() -> [String] {
        recentLock.withLock {
            let recent: [String] = decode("recent-directories.json") ?? []
            return Array(recent.filter { $0.hasPrefix("/") }.prefix(50))
        }
    }

    private static let stagedExclusions = [".env", ".env.*", ".zsh_history", ".bash_history", "fish_history"]
        .map { ":(top,exclude,glob)**/" + $0 }

    public func stagedNames(cwd: String) throws -> [String] {
        let rows = try run(["diff", "--cached", "--name-status", "--no-renames", "-z", "--"] + Self.stagedExclusions, cwd: cwd)
            .split(separator: "\0")
        return zip(rows.indices, rows).compactMap { index, value in
            guard index % 2 == 1 else { return nil }
            return String(value)
        }
    }

    public func stagedDiff(cwd: String) throws -> String {
        try run(["diff", "--cached", "--no-color", "--no-ext-diff", "--no-textconv", "--"] + Self.stagedExclusions, cwd: cwd)
    }

    public func cleanForCheckout(cwd: String) throws {
        let status = try run(["status", "--porcelain"], cwd: cwd)
        if !status.isEmpty { throw PaletteIndexError.dirty(status.trimmingCharacters(in: .newlines)) }
    }

    public static func quote(_ text: String) -> String {
        guard !text.isEmpty else { return "''" }
        let plain = text.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || [45, 46, 47, 95].contains(byte)
        }
        return plain ? text : "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func relativePath(_ path: String, root: String, cwd: String) -> String {
        let target = URL(fileURLWithPath: root).resolvingSymlinksInPath().appendingPathComponent(path).standardizedFileURL.pathComponents
        let base = URL(fileURLWithPath: cwd).resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let common = zip(target, base).prefix { $0 == $1 }.count
        let relative = (Array(repeating: "..", count: base.count - common) + target.dropFirst(common)).joined(separator: "/")
        return relative.hasPrefix("-") ? "./" + relative : relative
    }

    private func decode<Value: Decodable>(_ name: String) -> Value? {
        guard let data = try? Data(contentsOf: support.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    public func repositoryRoot(cwd: String, bounded: Bool = false) -> String? {
        if git == nil {
            var candidate = URL(fileURLWithPath: cwd, isDirectory: true).standardizedFileURL
            while true {
                if FileManager.default.fileExists(atPath: candidate.appendingPathComponent(".git").path) {
                    return candidate.path
                }
                let parent = candidate.deletingLastPathComponent()
                guard parent.path != candidate.path else { return nil }
                candidate = parent
            }
        }
        guard let git, let result = try? GitProcess.run(
            git, cwd: cwd, arguments: ["rev-parse", "--show-toplevel"], limits: bounded ? .init() : nil,
            ignoreRepositoryEnvironment: bounded
        ), result.succeeded else { return nil }
        let value = result.output
        return value.hasSuffix("\n") ? String(value.dropLast()) : value
    }

    private static func walk(root: String) -> [String] {
        let rootURL = URL(fileURLWithPath: root, isDirectory: true)
        let excludes = ignoreRules(at: rootURL.appendingPathComponent(".git/info/exclude"))
        var files: [String] = []
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]

        func visit(_ folder: URL, prefix: String, inherited: [IgnoreRule]) {
            let rules = inherited + ignoreRules(at: folder.appendingPathComponent(".gitignore"), prefix: prefix)
            guard let children = try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: Array(keys)
            ) else { return }
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                if files.count > fileLimit { return }
                let name = child.lastPathComponent
                if name == ".git" { continue }
                let relative = prefix + name
                let values = try? child.resourceValues(forKeys: keys)
                let directory = values?.isDirectory == true && values?.isSymbolicLink != true
                let ignored = rules.last(where: { $0.matches(relative, directory: directory) })?.ignores == true
                if ignored { continue }
                if directory {
                    visit(child, prefix: relative + "/", inherited: rules)
                } else {
                    files.append(relative)
                }
            }
        }

        visit(rootURL, prefix: "", inherited: excludes)
        return files
    }

    private static func ignoreRules(at url: URL, prefix: String = "") -> [IgnoreRule] {
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return contents.split(separator: "\n").compactMap {
            IgnoreRule(line: String($0), prefix: prefix)
        }
    }

    private struct IgnoreRule {
        let matcher: NSRegularExpression
        let directoryOnly: Bool
        let ignores: Bool

        init?(line: String, prefix: String) {
            var pattern = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if pattern.isEmpty || pattern.hasPrefix("#") { return nil }
            ignores = !pattern.hasPrefix("!")
            if !ignores { pattern.removeFirst() }
            directoryOnly = pattern.hasSuffix("/")
            if directoryOnly { pattern.removeLast() }
            let anchored = pattern.contains("/")
            if pattern.hasPrefix("/") { pattern.removeFirst() }
            guard !pattern.isEmpty else { return nil }

            var expression = "^" + NSRegularExpression.escapedPattern(for: prefix)
            if !anchored { expression += "(?:.*/)?" }
            while let character = pattern.first {
                pattern.removeFirst()
                switch character {
                case "\\":
                    if let next = pattern.first {
                        expression += NSRegularExpression.escapedPattern(for: String(next))
                        pattern.removeFirst()
                    }
                case "*" where pattern.hasPrefix("*/"):
                    expression += "(?:.*/)?"
                    pattern.removeFirst(2)
                case "*" where pattern.hasPrefix("*"):
                    expression += ".*"
                    pattern.removeFirst()
                case "*":
                    expression += "[^/]*"
                case "?":
                    expression += "[^/]"
                case "[":
                    if let end = pattern.firstIndex(of: "]"), end != pattern.startIndex {
                        var content = String(pattern[..<end])
                        if content.hasPrefix("!") { content = "^" + content.dropFirst() }
                        expression += "[" + content + "]"
                        pattern.removeSubrange(...end)
                    } else {
                        expression += "\\["
                    }
                default:
                    expression += NSRegularExpression.escapedPattern(for: String(character))
                }
            }
            guard let matcher = try? NSRegularExpression(pattern: expression + "$") else { return nil }
            self.matcher = matcher
        }

        func matches(_ relative: String, directory: Bool) -> Bool {
            guard !directoryOnly || directory else { return false }
            let range = NSRange(relative.startIndex..<relative.endIndex, in: relative)
            return matcher.firstMatch(in: relative, range: range) != nil
        }
    }

    private func run(_ arguments: [String], cwd: String) throws -> String {
        guard let git else { throw PaletteIndexError.gitUnavailable }
        let result = try GitProcess.run(git, cwd: cwd, arguments: arguments)
        guard result.succeeded else { throw PaletteIndexError.gitFailed(result.errors) }
        return result.output
    }
}

public enum PaletteIndexError: LocalizedError, Equatable {
    case gitUnavailable
    case gitFailed(String)
    case dirty(String)

    public var errorDescription: String? {
        switch self {
        case .gitUnavailable: "Git is unavailable."
        case .gitFailed(let message): message.isEmpty ? "Git could not read this repository." : message
        case .dirty(let status): "Commit or stash your changes before switching branches.\n\(status)"
        }
    }
}
