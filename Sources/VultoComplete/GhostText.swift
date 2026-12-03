import Foundation
import VultoCore

public enum GhostText {
    public static func suggest(
        prefix: String,
        cwd: String,
        history: [HistoryCommand],
        specs: any CompletionSpecStore,
        now: Date = Date(),
        isValid: (String) -> Bool = { _ in true }
    ) -> String? {
        guard !prefix.trimmingCharacters(in: .whitespaces).isEmpty, isSafeLine(prefix) else { return nil }
        let candidates = history.filter {
            $0.command.utf8.count > prefix.utf8.count && $0.command.utf8.starts(with: prefix.utf8)
                && isSafeLine($0.command) && isValid($0.command)
        }
        if let best = HistoryRanker().rank(commands: candidates, prefix: prefix, cwd: cwd, now: now, limit: 1).first {
            return best.command
        }
        let current = CommandLineTokens.scan(prefix).partial
        for item in CommandLineTokens.suggestions(line: prefix, store: specs) where item.insert.hasPrefix(current) {
            let suffix = item.insert.dropFirst(current.count)
            if !suffix.isEmpty && isSafeLine(String(suffix)) { return prefix + suffix }
        }
        return nil
    }

    public static func correction(
        for input: String, specs: any CompletionSpecStore, commands: Set<String> = [], history: [String] = []
    ) -> String? {
        guard isSafeLine(input), input.utf8.count <= 1_024 else { return nil }
        let scanned = CommandLineTokens.scan(input)
        guard !scanned.hasOperators, !scanned.unclosedQuote, let command = scanned.tokens.first,
              let commandRange = scanned.ranges.first, input[commandRange] == command
        else { return nil }

        let spec = specs.spec(named: command)
        let examples = history.prefix(200)
            .filter { $0.utf8.count <= 1_024 && isSafeLine($0) }
            .map(CommandLineTokens.scan)
            .filter { !$0.hasOperators && !$0.unclosedQuote && $0.tokens.first == command }
        if spec == nil, examples.isEmpty, !commands.contains(command) {
            return closest(to: command, in: commands).map {
                input.replacingCharacters(in: commandRange, with: $0)
            }
        }

        var nodes = spec?.subcommands ?? []
        var options = Set(spec?.options.map(\.name) ?? [])
        for index in scanned.tokens.indices.dropFirst() {
            let token = scanned.tokens[index]
            let range = scanned.ranges[index]
            guard input[range] == token else {
                nodes = []
                continue
            }
            if token == "--" { break }
            if token.hasPrefix("-") {
                let flag = token.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)[0]
                if flag.hasPrefix("--") {
                    let observed = examples.flatMap { $0.tokens.prefix { $0 != "--" } }
                        .filter { $0.hasPrefix("--") }
                        .map { String($0.prefix { $0 != "=" }) }
                    if let corrected = closest(to: String(flag), in: options.union(observed)) {
                        let end = input.index(range.lowerBound, offsetBy: flag.count)
                        return input.replacingCharacters(in: range.lowerBound ..< end, with: corrected)
                    }
                }
                nodes = []
                continue
            }
            if let node = nodes.first(where: { $0.name == token }) {
                options.formUnion(node.children.filter { $0.name.hasPrefix("--") }.map(\.name))
                nodes = node.children.filter { !$0.name.hasPrefix("-") }
                continue
            }
            let observed = index == 1 && spec == nil
                ? examples.compactMap { $0.tokens.dropFirst().first }.filter { !$0.hasPrefix("-") }
                : []
            let candidates = Set(nodes.map(\.name)).union(observed)
            if let corrected = closest(to: token, in: candidates, extended: !nodes.isEmpty) {
                return input.replacingCharacters(in: range, with: corrected)
            }
            nodes = []
        }
        return nil
    }

    private static func closest(to typo: String, in candidates: Set<String>, extended: Bool = false) -> String? {
        guard (3 ... 32).contains(typo.count), isCommandToken(typo),
              !candidates.contains(where: { $0.hasPrefix(typo) })
        else { return nil }

        let typoCharacters = Array(typo)
        let limit = extended && typo.count >= 7 ? 3 : typo.count >= 5 ? 2 : 1
        var best: String?
        var bestDistance = limit + 1
        for name in candidates where abs(name.count - typo.count) <= limit && isCommandToken(name) {
            let distance = editDistance(typoCharacters, Array(name))
            guard distance <= limit, distance < 3 || name.first == typo.first else { continue }
            if distance < bestDistance {
                bestDistance = distance
                best = name
            } else if distance == bestDistance {
                best = nil
            }
        }
        return best
    }

    private static func isCommandToken(_ token: String) -> Bool {
        !token.isEmpty && token.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "_-.".contains($0)) }
    }

    private static func editDistance(_ input: [Character], _ target: [Character]) -> Int {
        var previous = Array(0 ... target.count)
        var beforePrevious = previous
        for (row, character) in input.enumerated() {
            var current = [row + 1]
            for (column, expected) in target.enumerated() {
                let cost = character == expected ? 0 : 1
                var distance = min(previous[column + 1] + 1, current[column] + 1, previous[column] + cost)
                if row > 0, column > 0, character == target[column - 1], input[row - 1] == expected {
                    distance = min(distance, beforePrevious[column - 1] + 1)
                }
                current.append(distance)
            }
            beforePrevious = previous
            previous = current
        }
        return previous[target.count]
    }

    public static func isStagingCommand(_ block: CommandBlock?) -> Bool {
        guard let command = successfulCommand(block) else { return false }
        let stage = command.prefix(2)
        return (stage.elementsEqual(["git", "add"]) || stage.elementsEqual(["git", "stage"]))
            && !command.contains("--dry-run") && !command.contains("-n")
            && !command.contains("--help") && !command.contains("-h")
    }

    public static func immediateAction(after last: CommandBlock?, inGitRepository: Bool) -> String? {
        guard let command = successfulCommand(last) else { return nil }
        let invocation = Array(command.prefix(2))
        if inGitRepository {
            if isStagingCommand(last) { return "git diff --cached" }
            if invocation == ["git", "commit"],
               command.dropFirst(2).allSatisfy({ !["--dry-run", "--help", "-h"].contains($0) }) {
                return "git push"
            }
        }
        switch command {
        case ["swift", "build"]: return "swift test"
        case ["cargo", "build"]: return "cargo test"
        default: return nil
        }
    }

    public static func recoveryAction(
        after block: CommandBlock, commands: Set<String>, hasNodeVersionFile: Bool, homebrewNodeDirectory: String? = nil
    ) -> String? {
        guard let result = block.result, result.isFailure, let status = result.exitStatus,
              isSafeLine(block.command)
        else { return nil }
        let line = CommandLineTokens.scan(block.command)
        guard !line.hasOperators, !line.unclosedQuote,
              let command = line.tokens.first, isCommandToken(command), !command.hasPrefix("-")
        else { return nil }

        let output = result.output.lowercased()
        if status == 127 {
            if ["node", "npm", "npx"].contains(command) {
                if commands.contains("nvm") { return hasNodeVersionFile ? "nvm use" : "nvm install --lts" }
                if let directory = homebrewNodeDirectory, ["/opt/homebrew/bin", "/usr/local/bin"].contains(directory) {
                    return "export PATH=\"\(directory):$PATH\""
                }
                if commands.contains("brew") { return "brew install node" }
                return "command -v node npm"
            }
            return nil
        }
        if command == "npm" || command == "npx" {
            if output.contains("enoent"), output.contains("package.json") {
                return "find . -maxdepth 3 -name package.json"
            }
            if output.contains("eresolve") { return "npm ls" }
            if output.contains("eacces"), output.contains("permission denied") { return "npm config get prefix" }
        }
        if command == "git" {
            if output.contains("not a git repository") { return "find . -maxdepth 3 -name .git" }
            if output.contains("non-fast-forward") { return "git fetch" }
            if output.contains("nothing to commit") { return "git status --short" }
        }
        return nil
    }

    public static func missingCommandDiagnostic(after block: CommandBlock, commands: Set<String>) -> String? {
        let line = CommandLineTokens.scan(block.command)
        guard block.result?.exitStatus == 127, !line.hasOperators, !line.unclosedQuote,
              let command = line.tokens.first, isCommandToken(command), !command.hasPrefix("-"),
              !commands.contains(command)
        else { return nil }
        return "command -v " + command
    }

    public static func nextCommand(after last: CommandBlock?, inGitRepository: Bool) -> String {
        immediateAction(after: last, inGitRepository: inGitRepository) ?? (inGitRepository ? "git status" : "ls")
    }

    private static func successfulCommand(_ block: CommandBlock?) -> [String]? {
        guard let block, block.result?.exitStatus == 0, isSafeLine(block.command) else { return nil }
        let line = CommandLineTokens.scan(block.command)
        return line.hasOperators || line.unclosedQuote ? nil : line.tokens
    }

    public static func isSafeLine(_ value: String) -> Bool {
        !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }
    }
}

public actor HistoryCompletionCache {
    private struct Entry {
        let modification: Date?
        let size: Int
        let inode: UInt64?
        let prefixes: [String: [HistoryCommand]]
        let successors: [String: [HistoryCommand]]
        let byCommand: [String: [String]]
        let recall: [HistoryCommand]
    }

    private let files: [(source: HistorySource, url: URL)]
    private var cache: [URL: Entry] = [:]

    public init(home: URL) {
        files = HistoryParser.defaultFiles(home: home)
    }

    public func prepare() { refresh() }

    public func recallSnapshot() -> [[HistoryCommand]] {
        refresh()
        return files.compactMap { cache[$0.url]?.recall }
    }

    public func suggest(
        prefix: String, cwd: String, specs: any CompletionSpecStore, now: Date = Date(),
        isValid: @Sendable (String) -> Bool = { _ in true },
        didRefresh: (@Sendable (Duration) -> Void)? = nil
    ) -> String? {
        let key = String(prefix.prefix(2))
        guard !key.isEmpty else { return nil }
        let start = ContinuousClock.now
        if refresh() { didRefresh?(start.duration(to: .now)) }
        let candidates = files.flatMap { cache[$0.url]?.prefixes[key] ?? [] }
        return GhostText.suggest(prefix: prefix, cwd: cwd, history: candidates, specs: specs, now: now, isValid: isValid)
    }

    public func correction(
        for input: String, specs: any CompletionSpecStore, commands: Set<String>, afterFailure: Bool = false
    ) -> String? {
        refresh()
        guard let executable = input.split(maxSplits: 1, whereSeparator: \.isWhitespace).first else { return nil }
        let entries = files.compactMap { cache[$0.url] }
        var names = entries.reduce(into: commands) { $0.formUnion($1.byCommand.keys) }
        var examples = entries.flatMap { $0.byCommand[String(executable)]?.suffix(65) ?? [] }
        if afterFailure {
            examples.removeAll { $0 == input }
            if examples.isEmpty && !commands.contains(String(executable)) { names.remove(String(executable)) }
        }
        return GhostText.correction(for: input, specs: specs, commands: names, history: examples)
    }

    public func following(_ command: String, cwd: String, now: Date = Date()) -> String? {
        refresh()
        let candidates = files.flatMap { cache[$0.url]?.successors[command] ?? [] }
        return HistoryRanker().rank(commands: candidates, prefix: "", cwd: cwd, now: now, limit: 1).first?.command
    }

    @discardableResult
    private func refresh() -> Bool {
        var changed = false
        for file in files {
            if Task.isCancelled { break }
            let resolved = file.url.resolvingSymlinksInPath()
            let values = try? FileManager.default.attributesOfItem(atPath: resolved.path)
            guard values?[.type] as? FileAttributeType == .typeRegular,
                  let size = (values?[.size] as? NSNumber)?.intValue else {
                if cache.removeValue(forKey: file.url) != nil { changed = true }
                continue
            }
            let date = values?[.modificationDate] as? Date
            let inode = (values?[.systemFileNumber] as? NSNumber)?.uint64Value
            if let old = cache[file.url], old.modification == date, old.size == size, old.inode == inode { continue }
            changed = true
            let tail = readTail(of: resolved, size: size, source: file.source)
            let commands: [HistoryCommand] = tail.map { bytes in
                switch file.source {
                case .zsh: return HistoryParser.parseZsh(bytes)
                case .bash: return HistoryParser.parseBash(String(decoding: bytes, as: UTF8.self))
                case .fish: return HistoryParser.parseFish(String(decoding: bytes, as: UTF8.self))
                }
            } ?? []
            let recall: [HistoryCommand] = switch file.source {
            case .zsh: commands
            case .bash: tail.map {
                HistoryParser.parseBashForRecall(String(decoding: $0, as: UTF8.self), truncated: size > Self.tailLimit)
            } ?? []
            case .fish: tail.map { HistoryParser.parseFish(String(decoding: $0, as: UTF8.self), forRecall: true) } ?? []
            }
            let recent = commands.suffix(40_000)
            var successors: [String: [HistoryCommand]] = [:]
            for (previous, next) in zip(recent, recent.dropFirst()) where previous.command != next.command && GhostText.isSafeLine(next.command) {
                successors[previous.command, default: []].append(next)
            }
            var prefixes: [String: [HistoryCommand]] = [:]
            var byCommand: [String: [String]] = [:]
            for command in recent {
                if let executable = command.command.split(maxSplits: 1, whereSeparator: \.isWhitespace).first {
                    byCommand[String(executable), default: []].append(command.command)
                }
                if let initial = command.command.first {
                    prefixes[String(initial), default: []].append(command)
                    if command.command.count >= 2 {
                        prefixes[String(command.command.prefix(2)), default: []].append(command)
                    }
                }
            }
            cache[file.url] = Entry(
                modification: date, size: size, inode: inode, prefixes: prefixes, successors: successors, byCommand: byCommand,
                recall: Array(recall.lazy.filter { GhostText.isSafeLine($0.command) }.suffix(2_000))
            )
        }
        return changed
    }

    private static let tailLimit = 4 * 1024 * 1024

    private func readTail(of url: URL, size: Int, source: HistorySource) -> Data? {
        let limit = Self.tailLimit
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        do {
            if size > limit { try handle.seek(toOffset: UInt64(size - limit)) }
            var data = try handle.read(upToCount: limit) ?? Data()
            if size > limit {
                // The first physical line may belong to a record that began before the tail.
                repeat {
                    guard let newline = data.firstIndex(of: 10) else { return nil }
                    let continued = source != .fish && data[..<newline].last == 92
                    data.removeSubrange(data.startIndex...newline)
                    if !continued { break }
                } while !data.isEmpty
            }
            return data
        } catch {
            return nil
        }
    }
}
