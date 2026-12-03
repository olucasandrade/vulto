import Foundation

public struct FuzzyMatch: Equatable, Sendable {
    public var score: Int
    public var ranges: [Range<Int>]

    public init(score: Int, ranges: [Range<Int>]) {
        self.score = score
        self.ranges = ranges
    }
}

public enum FuzzyMatcher {
    /// Subsequence match. `nil` means the query is not a subsequence.
    /// An empty query matches everything with score 0.
    ///
    /// Score (higher is better):
    /// - +1 for each matched character
    /// - +8 when the match continues the previous character
    /// - +6 when the match is at the start or a boundary (`/`, `-`, `_`, `.`, space, or camelCase)
    /// - +1 when the candidate character has the same case as the query
    /// - minus `gap / 8` where gap is unmatched characters inside the match span
    public static func score(query: String, candidate: String) -> FuzzyMatch? {
        if query.isEmpty {
            return FuzzyMatch(score: 0, ranges: [])
        }
        if query.utf8.allSatisfy({ $0 < 128 }), candidate.utf8.allSatisfy({ $0 < 128 }) {
            return scoreASCII(query: Array(query.utf8), candidate: candidate)
        }
        let queryChars = Array(query)
        let candidateChars = Array(candidate)
        let queryFolded = Array(query.lowercased())
        let candidateFolded = Array(candidate.lowercased())
        let aligned = queryFolded.count == queryChars.count && candidateFolded.count == candidateChars.count
        var queryIndex = 0
        var candidateIndex = 0
        var previousMatch = -2
        var total = 0
        var firstMatch = 0
        var lastMatch = 0
        var ranges: [Range<Int>] = []
        var runStart: Int?

        while candidateIndex < candidateChars.count && queryIndex < queryChars.count {
            let matches = if aligned {
                candidateFolded[candidateIndex] == queryFolded[queryIndex]
            } else {
                candidateChars[candidateIndex].lowercased() == queryChars[queryIndex].lowercased()
            }
            if matches {
                var point = 1
                if previousMatch == candidateIndex - 1 {
                    point += 8
                }
                if isBoundary(candidateChars, index: candidateIndex) {
                    point += 6
                }
                if queryChars[queryIndex] == candidateChars[candidateIndex] {
                    point += 1
                }
                total += point
                if queryIndex == 0 {
                    firstMatch = candidateIndex
                }
                lastMatch = candidateIndex
                if previousMatch == candidateIndex - 1, let start = runStart {
                    ranges.removeLast()
                    ranges.append(start..<(candidateIndex + 1))
                } else {
                    runStart = candidateIndex
                    ranges.append(candidateIndex..<(candidateIndex + 1))
                }
                previousMatch = candidateIndex
                queryIndex += 1
            } else if previousMatch != candidateIndex - 1 {
                runStart = nil
            }
            candidateIndex += 1
        }
        guard queryIndex == queryChars.count else {
            return nil
        }
        let span = lastMatch - firstMatch + 1
        let gap = max(0, span - queryChars.count)
        total -= gap / 8
        return FuzzyMatch(score: total, ranges: ranges)
    }

    private static func scoreASCII(query: [UInt8], candidate: String) -> FuzzyMatch? {
        var queryIndex = 0
        var score = 0
        var first = 0
        var last = -2
        var previous: UInt8 = 0
        var ranges: [Range<Int>] = []

        for (index, byte) in candidate.utf8.enumerated() {
            let sought = query[queryIndex]
            if asciiLower(byte) == asciiLower(sought) {
                let adjacent = last == index - 1
                let boundary = index == 0 || previous == 47 || previous == 45 || previous == 95 ||
                    previous == 46 || previous == 32 || ((97...122).contains(previous) && (65...90).contains(byte))
                score += 1 + (adjacent ? 8 : 0) + (boundary ? 6 : 0) + (byte == sought ? 1 : 0)
                if adjacent, let range = ranges.last {
                    ranges[ranges.count - 1] = range.lowerBound..<(index + 1)
                } else {
                    ranges.append(index..<(index + 1))
                }
                if queryIndex == 0 { first = index }
                last = index
                queryIndex += 1
                if queryIndex == query.count {
                    let gap = last - first + 1 - query.count
                    return FuzzyMatch(score: score - gap / 8, ranges: ranges)
                }
            }
            previous = byte
        }
        return nil
    }

    private static func asciiLower(_ byte: UInt8) -> UInt8 {
        (65...90).contains(byte) ? byte + 32 : byte
    }

    public static func rank(query: String, candidates: [String], limit: Int) -> [(candidate: String, match: FuzzyMatch)] {
        var ranked: [(candidate: String, match: FuzzyMatch)] = []
        ranked.reserveCapacity(candidates.count)
        for (index, candidate) in candidates.enumerated() {
            if index % 256 == 0, Task.isCancelled { return [] }
            if let match = score(query: query, candidate: candidate) {
                ranked.append((candidate, match))
            }
        }
        ranked.sort { lhs, rhs in
            if lhs.match.score != rhs.match.score {
                return lhs.match.score > rhs.match.score
            }
            return lhs.candidate < rhs.candidate
        }
        if limit >= 0, ranked.count > limit {
            return Array(ranked.prefix(limit))
        }
        return ranked
    }

    private static func isBoundary(_ chars: [Character], index: Int) -> Bool {
        if index == 0 {
            return true
        }
        let previous = chars[index - 1]
        let current = chars[index]
        if previous == "/" || previous == "-" || previous == "_" || previous == "." || previous == " " {
            return true
        }
        return previous.isLowercase && current.isUppercase
    }
}

public enum PaletteKind: String, Codable, Sendable {
    case file
    case directory
    case branch
    case command
    case action
}

public struct PaletteItem: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var subtitle: String
    public var kind: PaletteKind
    public var payload: String

    public init(id: String, title: String, subtitle: String, kind: PaletteKind, payload: String) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.kind = kind
        self.payload = payload
    }
}

public struct PaletteSearch {
    public var limit: Int

    public init(limit: Int = 50) {
        self.limit = limit
    }

    public func search(query: String, items: [PaletteItem]) -> [PaletteItem] {
        guard limit != 0 else { return [] }
        if query.isEmpty {
            var seen = Set<String>()
            let ordered = items.filter { seen.insert($0.id).inserted }
            return limit < 0 ? ordered : Array(ordered.prefix(limit))
        }
        let ranked = FuzzyMatcher.rank(query: query, candidates: items.map(\.title), limit: items.count)
        var byTitle: [String: [PaletteItem]] = [:]
        for item in items {
            byTitle[item.title, default: []].append(item)
        }
        var results: [PaletteItem] = []
        var seen: Set<String> = []
        for entry in ranked {
            for item in byTitle[entry.candidate, default: []] where !seen.contains(item.id) {
                seen.insert(item.id)
                results.append(item)
                if results.count == limit {
                    return results
                }
            }
        }
        return results
    }
}

public enum PaletteHistory {
    public struct Entry: Sendable {
        public let command: String
        public let cwd: String?
        public let worktree: String?
        public let timestamp: Date?
        public let exitStatus: Int?
        public let fileOrder: Int

        public init(
            command: String, cwd: String?, worktree: String?, timestamp: Date?, exitStatus: Int?, fileOrder: Int = 0
        ) {
            self.command = command
            self.cwd = cwd
            self.worktree = worktree
            self.timestamp = timestamp
            self.exitStatus = exitStatus
            self.fileOrder = fileOrder
        }
    }

    public static func search(_ entries: [Entry], query: String, cwd: String, worktree: String?) -> [Entry] {
        let query = query.lowercased()
        var matches: [(entry: Entry, relevance: Int, locality: Int, score: Int, order: Int)] = []
        for (order, entry) in entries.enumerated() {
            if order % 128 == 0, Task.isCancelled { return [] }
            guard let fuzzy = FuzzyMatcher.score(query: query, candidate: entry.command) else { continue }
            let folded = entry.command.lowercased()
            let relevance = query.isEmpty ? 0 : folded == query ? 2 : folded.hasPrefix(query) ? 1 : 0
            let locality = entry.cwd == cwd ? 2 : worktree != nil && entry.worktree == worktree ? 1 : 0
            matches.append((entry, relevance, locality, fuzzy.score, order))
        }
        matches.sort { lhs, rhs in
            let left = (lhs.relevance, lhs.locality, lhs.score, lhs.entry.timestamp ?? .distantPast, lhs.entry.fileOrder)
            let right = (rhs.relevance, rhs.locality, rhs.score, rhs.entry.timestamp ?? .distantPast, rhs.entry.fileOrder)
            if left != right { return left > right }
            if lhs.entry.command != rhs.entry.command { return lhs.entry.command < rhs.entry.command }
            return lhs.order < rhs.order
        }
        var seen = Set<String>()
        var results: [Entry] = []
        for match in matches where seen.insert(match.entry.command).inserted {
            results.append(match.entry)
            if results.count == 100 { break }
        }
        return results
    }
}
