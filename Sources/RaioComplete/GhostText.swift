import Foundation
import RaioCore

public enum GhostText {
    public static func suggest(
        prefix: String,
        cwd: String,
        history: [HistoryCommand],
        specs: any CompletionSpecStore,
        now: Date = Date()
    ) -> String? {
        guard !prefix.trimmingCharacters(in: .whitespaces).isEmpty, isSafeLine(prefix) else { return nil }
        let candidates = history.filter {
            $0.command.count > prefix.count && $0.command.hasPrefix(prefix) && isSafeLine($0.command)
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
    }

    private let files: [(source: HistorySource, url: URL)]
    private var cache: [URL: Entry] = [:]

    public init(home: URL) {
        files = HistoryParser.defaultFiles(home: home)
    }

    public func prepare() { refresh() }

    public func suggest(
        prefix: String, cwd: String, specs: any CompletionSpecStore, now: Date = Date()
    ) -> String? {
        let key = String(prefix.prefix(2))
        guard !key.isEmpty else { return nil }
        refresh()
        let candidates = files.flatMap { cache[$0.url]?.prefixes[key] ?? [] }
        return GhostText.suggest(prefix: prefix, cwd: cwd, history: candidates, specs: specs, now: now)
    }

    public func following(_ command: String, cwd: String, now: Date = Date()) -> String? {
        refresh()
        let candidates = files.flatMap { cache[$0.url]?.successors[command] ?? [] }
        return HistoryRanker().rank(commands: candidates, prefix: "", cwd: cwd, now: now, limit: 1).first?.command
    }

    private func refresh() {
        for file in files {
            let resolved = file.url.resolvingSymlinksInPath()
            let values = try? FileManager.default.attributesOfItem(atPath: resolved.path)
            guard let size = (values?[.size] as? NSNumber)?.intValue else {
                cache[file.url] = nil
                continue
            }
            let date = values?[.modificationDate] as? Date
            let inode = (values?[.systemFileNumber] as? NSNumber)?.uint64Value
            if let old = cache[file.url], old.modification == date, old.size == size, old.inode == inode { continue }
            let commands: [HistoryCommand] = readTail(of: resolved, size: size).map { bytes in
                switch file.source {
                case .zsh: return HistoryParser.parseZsh(bytes)
                case .bash: return HistoryParser.parseBash(String(decoding: bytes, as: UTF8.self))
                case .fish: return HistoryParser.parseFish(String(decoding: bytes, as: UTF8.self))
                }
            } ?? []
            let recent = commands.suffix(40_000)
            var successors: [String: [HistoryCommand]] = [:]
            for (previous, next) in zip(recent, recent.dropFirst()) where previous.command != next.command && GhostText.isSafeLine(next.command) {
                successors[previous.command, default: []].append(next)
            }
            var prefixes: [String: [HistoryCommand]] = [:]
            for command in recent {
                if let initial = command.command.first {
                    prefixes[String(initial), default: []].append(command)
                    if command.command.count >= 2 {
                        prefixes[String(command.command.prefix(2)), default: []].append(command)
                    }
                }
            }
            cache[file.url] = Entry(
                modification: date, size: size, inode: inode, prefixes: prefixes, successors: successors
            )
        }
    }

    private func readTail(of url: URL, size: Int) -> Data? {
        let limit = 4 * 1024 * 1024
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        do {
            if size > limit { try handle.seek(toOffset: UInt64(size - limit)) }
            var data = try handle.read(upToCount: limit) ?? Data()
            if size > limit, let newline = data.firstIndex(of: 10) {
                data.removeSubrange(data.startIndex...newline)
            }
            return data
        } catch {
            return nil
        }
    }
}
