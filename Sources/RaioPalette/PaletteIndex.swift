import Dispatch
import Foundation
import RaioCore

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

    public func load(cwd: String, actions: [PaletteItem]) -> PaletteSnapshot {
        let root = repositoryRoot(cwd: cwd)
        let names: [String]
        if let root, git == nil {
            names = Self.walk(root: root)
        } else if let root, let output = try? run(["ls-files", "-z", "--cached"], cwd: root) {
            names = output.split(separator: "\0", maxSplits: Self.fileLimit).map(String.init)
        } else {
            names = []
        }
        let files = names.prefix(Self.fileLimit).map { path in
            PaletteItem(id: "file:" + path, title: path, subtitle: "File", kind: .file, payload: path)
        }
        let branches = root.flatMap {
            try? run(["branch", "--format=%(refname:short)"], cwd: $0)
        }?.split(separator: "\n").map { name in
            PaletteItem(id: "branch:" + name, title: String(name), subtitle: "Branch", kind: .branch, payload: String(name))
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
                RaioLog.error("Could not save quick-open directories", category: "palette")
            }
        }
    }

    public func recentDirectories() -> [String] {
        recentLock.withLock {
            let recent: [String] = decode("recent-directories.json") ?? []
            return Array(recent.filter { $0.hasPrefix("/") }.prefix(50))
        }
    }

    public func stagedDiff(cwd: String) throws -> String {
        let privatePaths = [".env", ".env.*", ".zsh_history", ".bash_history", "fish_history"]
        let exclusions = privatePaths.map { ":(top,exclude,glob)**/" + $0 }
        return try run(["diff", "--cached", "--no-color", "--no-ext-diff", "--no-textconv", "--"] + exclusions, cwd: cwd)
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

    private func repositoryRoot(cwd: String) -> String? {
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
        guard let value = try? run(["rev-parse", "--show-toplevel"], cwd: cwd) else { return nil }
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
        let process = Process()
        process.executableURL = git
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true)
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["LC_ALL"] = "C"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let result = GitOutput()
        DispatchQueue.concurrentPerform(iterations: 2) { stream in
            let pipe = stream == 0 ? output : errors
            let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
            result.set(String(decoding: data, as: UTF8.self), error: stream == 1)
        }
        process.waitUntilExit()
        let values = result.values
        guard process.terminationStatus == 0 else { throw PaletteIndexError.gitFailed(values.error) }
        return values.output
    }

    private final class GitOutput: @unchecked Sendable {
        let lock = NSLock()
        private var output = ""
        private var error = ""

        var values: (output: String, error: String) { lock.withLock { (output, error) } }

        func set(_ text: String, error: Bool) {
            lock.withLock {
                if error { self.error = text }
                else { output = text }
            }
        }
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
