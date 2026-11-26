import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum HistorySource: String, Codable, Sendable {
    case zsh
    case bash
    case fish
}

public struct HistoryCommand: Equatable, Sendable {
    public var command: String
    public var timestamp: Date?
    public var cwd: String?
    public var source: HistorySource

    public init(command: String, timestamp: Date?, cwd: String?, source: HistorySource) {
        self.command = command
        self.timestamp = timestamp
        self.cwd = cwd
        self.source = source
    }
}

public enum HistoryParser {
    public static func parseZsh(_ text: String) -> [HistoryCommand] {
        parseLineOriented(text, source: .zsh) { line in
            guard line.hasPrefix(": ") else {
                return (nil, line)
            }
            guard let separator = line.firstIndex(of: ";") else {
                return (nil, line)
            }
            let meta = line[line.index(line.startIndex, offsetBy: 2)..<separator]
            let command = String(line[line.index(after: separator)...])
            let stamp = meta.split(separator: ":").first.flatMap { Double($0) }
            let date = stamp.map { Date(timeIntervalSince1970: $0) }
            return (date, command)
        }
    }

    public static func parseZsh(_ bytes: Data) -> [HistoryCommand] {
        if let utf8 = String(data: bytes, encoding: .utf8) { return parseZsh(utf8) }
        // Zsh Meta (0x83) stores the following byte XOR 32.
        var output = Data()
        output.reserveCapacity(bytes.count)
        var meta = false
        for byte in bytes {
            if meta {
                output.append(byte ^ 32)
                meta = false
            } else if byte == 0x83 {
                meta = true
            } else {
                output.append(byte)
            }
        }
        return parseZsh(String(decoding: output, as: UTF8.self))
    }

    public static func parseBash(_ text: String) -> [HistoryCommand] {
        var commands: [HistoryCommand] = []
        var pendingDate: Date?
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(raw)
            if line.hasPrefix("#"), let stamp = Double(line.dropFirst()), stamp > 1_000_000_000 {
                pendingDate = Date(timeIntervalSince1970: stamp)
                continue
            }
            let command = line.trimmingCharacters(in: .whitespaces)
            if command.isEmpty {
                continue
            }
            commands.append(HistoryCommand(command: command, timestamp: pendingDate, cwd: nil, source: .bash))
            pendingDate = nil
        }
        return commands
    }

    public static func parseFish(_ text: String) -> [HistoryCommand] {
        var commands: [HistoryCommand] = []
        var command: String?
        var timestamp: Date?
        var cwd: String?
        func flush() {
            if let command, !command.isEmpty {
                commands.append(HistoryCommand(command: command, timestamp: timestamp, cwd: cwd, source: .fish))
            }
            command = nil
            timestamp = nil
            cwd = nil
        }
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(raw)
            if line.hasPrefix("- cmd:") {
                flush()
                command = String(line.dropFirst("- cmd:".count)).trimmingCharacters(in: .whitespaces)
            } else if line.trimmingCharacters(in: .whitespaces).hasPrefix("when:") {
                let value = line.split(separator: ":", maxSplits: 1).last.map { $0.trimmingCharacters(in: .whitespaces) }
                if let value, let stamp = Double(value) {
                    timestamp = Date(timeIntervalSince1970: stamp)
                }
            } else if line.trimmingCharacters(in: .whitespaces).hasPrefix("- "), command != nil, cwd == nil {
                let path = line.trimmingCharacters(in: .whitespaces).dropFirst(2)
                if path.hasPrefix("/") {
                    cwd = String(path)
                }
            }
        }
        flush()
        return commands
    }

    public static func defaultFiles(home: URL) -> [(source: HistorySource, url: URL)] {
        [
            (.zsh, home.appendingPathComponent(".zsh_history")),
            (.bash, home.appendingPathComponent(".bash_history")),
            (.fish, home.appendingPathComponent(".local/share/fish/fish_history")),
        ]
    }

    private static func parseLineOriented(
        _ text: String,
        source: HistorySource,
        split: (String) -> (Date?, String)
    ) -> [HistoryCommand] {
        var commands: [HistoryCommand] = []
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(raw)
            if line.isEmpty {
                continue
            }
            let (date, command) = split(line)
            let trimmed = command.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                continue
            }
            commands.append(HistoryCommand(command: trimmed, timestamp: date, cwd: nil, source: source))
        }
        return commands
    }
}

public struct RankedCommand: Equatable, Sendable {
    public var command: String
    public var score: Double

    public init(command: String, score: Double) {
        self.command = command
        self.score = score
    }
}

public struct HistoryRanker: Sendable {
    public var frequencyWeight: Double
    public var recencyWeight: Double
    public var cwdWeight: Double
    public var prefixWeight: Double
    public var halfLifeHours: Double
    /// Entries with no timestamp are treated as this many hours old.
    public var unknownAgeHours: Double

    public init(
        frequencyWeight: Double = 1,
        recencyWeight: Double = 1.2,
        cwdWeight: Double = 2,
        prefixWeight: Double = 3,
        halfLifeHours: Double = 24 * 14,
        unknownAgeHours: Double = 24 * 30
    ) {
        self.frequencyWeight = frequencyWeight
        self.recencyWeight = recencyWeight
        self.cwdWeight = cwdWeight
        self.prefixWeight = prefixWeight
        self.halfLifeHours = halfLifeHours
        self.unknownAgeHours = unknownAgeHours
    }

    /// Groups identical command strings.
    /// `score = frequencyWeight * ln(1 + count) + recencyWeight * exp(-ageHours / halfLife) + cwdBonus + prefixBonus`.
    /// A non-empty prefix filters to commands that have that prefix. The prefix bonus is
    /// `prefixWeight * (prefixLength / commandLength)`, so a tighter completion ranks higher.
    /// cwd bonus applies when any sample of the command was recorded in `cwd`.
    public func rank(
        commands: [HistoryCommand],
        prefix: String,
        cwd: String,
        now: Date,
        limit: Int
    ) -> [RankedCommand] {
        struct Bucket {
            var count = 0
            var latest: Date?
            var cwdHit = false
        }
        var buckets: [String: Bucket] = [:]
        for entry in commands {
            let command = entry.command.trimmingCharacters(in: .whitespacesAndNewlines)
            if command.isEmpty {
                continue
            }
            if !prefix.isEmpty, !command.hasPrefix(prefix) {
                continue
            }
            var bucket = buckets[command] ?? Bucket()
            bucket.count += 1
            if let timestamp = entry.timestamp {
                if let latest = bucket.latest {
                    if timestamp > latest {
                        bucket.latest = timestamp
                    }
                } else {
                    bucket.latest = timestamp
                }
            }
            if let entryCWD = entry.cwd, entryCWD == cwd {
                bucket.cwdHit = true
            }
            buckets[command] = bucket
        }
        var ranked: [RankedCommand] = []
        ranked.reserveCapacity(buckets.count)
        for (command, bucket) in buckets {
            let ageHours: Double
            if let latest = bucket.latest {
                ageHours = max(0, now.timeIntervalSince(latest) / 3600)
            } else {
                ageHours = unknownAgeHours
            }
            let frequency = frequencyWeight * log(1 + Double(bucket.count))
            let recency = recencyWeight * exp(-ageHours / halfLifeHours)
            let cwdBonus = bucket.cwdHit ? cwdWeight : 0
            let prefixBonus: Double
            if prefix.isEmpty {
                prefixBonus = 0
            } else {
                prefixBonus = prefixWeight * (Double(prefix.count) / Double(max(command.count, 1)))
            }
            ranked.append(
                RankedCommand(
                    command: command,
                    score: frequency + recency + cwdBonus + prefixBonus
                )
            )
        }
        ranked.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.command < rhs.command
        }
        if ranked.count > limit {
            return Array(ranked.prefix(limit))
        }
        return ranked
    }
}
