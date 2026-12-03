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
        var commands: [HistoryCommand] = []
        var continued = ""
        for physicalLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if physicalLine.hasSuffix("\\") {
                continued += physicalLine.dropLast() + "\n"
                continue
            }
            var command = continued + physicalLine
            continued = ""
            if command.last == " ", command.reversed().first(where: { $0 != " " }) == "\\" {
                // Zsh adds a space so the last backslash won't be read as a continuation.
                command.removeLast()
            }
            var timestamp: Date?
            if command.hasPrefix("\\:") {
                command.removeFirst()
            } else if command.hasPrefix(": "), let end = command.firstIndex(of: ";") {
                let fields = command[command.index(command.startIndex, offsetBy: 2)..<end].split(separator: ":")
                if fields.count == 2, let stamp = Double(fields[0]), stamp.isFinite, Int(fields[1]) != nil {
                    command = String(command[command.index(after: end)...])
                    if stamp > 0 { timestamp = Date(timeIntervalSince1970: stamp) }
                }
            }
            if !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                commands.append(.init(command: command, timestamp: timestamp, cwd: nil, source: .zsh))
            }
        }
        return commands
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
            if line.hasPrefix("#"), let stamp = Double(line.dropFirst()), stamp.isFinite, stamp > 1_000_000_000 {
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
        parseFish(text, forRecall: false)
    }

    static func parseFish(_ text: String, forRecall: Bool) -> [HistoryCommand] {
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
                let contents = line.dropFirst("- cmd:".count)
                command = decodeFish(contents.dropFirst(contents.first == " " ? 1 : 0))
            } else if line.trimmingCharacters(in: .whitespaces).hasPrefix("when:") {
                let value = line.split(separator: ":", maxSplits: 1).last.map { $0.trimmingCharacters(in: .whitespaces) }
                if let value, let stamp = Double(value), stamp.isFinite {
                    timestamp = Date(timeIntervalSince1970: stamp)
                }
            } else if !forRecall, line.trimmingCharacters(in: .whitespaces).hasPrefix("- "), command != nil, cwd == nil {
                // Older autocomplete callers use required paths as a proximity hint.
                let path = line.trimmingCharacters(in: .whitespaces).dropFirst(2)
                if path.hasPrefix("/") {
                    cwd = String(path)
                }
            }
        }
        flush()
        return commands
    }

    private static func decodeFish(_ contents: Substring) -> String? {
        var output = ""
        var characters = contents.makeIterator()
        while let next = characters.next() {
            if next != "\\" { output.append(next) }
            else if let escaped = characters.next(), escaped == "n" || escaped == "\\" {
                output.append(escaped == "n" ? "\n" : "\\")
            } else {
                return nil
            }
        }
        return output
    }

    static func parseBashForRecall(_ text: String, truncated: Bool) -> [HistoryCommand] {
        var records: [HistoryCommand] = []
        var timestamp: Date?
        var datedLines: [String] = []
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        func flush() {
            if let timestamp, datedLines.count == 1, let command = datedLines.first, !command.hasSuffix("\\") {
                records.append(.init(command: command, timestamp: timestamp, cwd: nil, source: .bash))
            }
            datedLines.removeAll(keepingCapacity: true)
        }
        var continuation = false
        for line in lines.dropLast(text.hasSuffix("\n") ? 1 : 0) {
            if line.hasPrefix("#"), let stamp = Double(line.dropFirst()), stamp.isFinite, stamp > 1_000_000_000 {
                if truncated && timestamp == nil { records.removeAll() }
                flush()
                timestamp = Date(timeIntervalSince1970: stamp)
            } else if timestamp != nil, datedLines.count < 2 {
                datedLines.append(String(line))
            } else if timestamp == nil {
                let continues = line.hasSuffix("\\")
                if !line.isEmpty, !continues, !continuation {
                    records.append(.init(command: String(line), timestamp: nil, cwd: nil, source: .bash))
                }
                continuation = continues
            }
        }
        flush()
        return records
    }

    public static func defaultFiles(home: URL) -> [(source: HistorySource, url: URL)] {
        [
            (.zsh, home.appendingPathComponent(".zsh_history")),
            (.bash, home.appendingPathComponent(".bash_history")),
            (.fish, home.appendingPathComponent(".local/share/fish/fish_history")),
        ]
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
