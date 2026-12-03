import Foundation
import VultoCore

public struct CommandObservation: Sendable {
    public let id: UUID
    public let pane: UUID
    public let command: String
    public let cwd: String
    public let worktree: String?
    public let completedAt: Date
    public let exitStatus: Int?
    public let wasInterrupted: Bool

    public init(
        id: UUID, pane: UUID, command: String, cwd: String, worktree: String?,
        completedAt: Date, exitStatus: Int?, wasInterrupted: Bool
    ) {
        self.id = id
        self.pane = pane
        self.command = command
        self.cwd = cwd
        self.worktree = worktree
        self.completedAt = completedAt
        self.exitStatus = exitStatus
        self.wasInterrupted = wasInterrupted
    }
}

public struct ObservedCommands: Sendable {
    private struct Entry: Sendable {
        let observation: CommandObservation
        let predecessor: UUID?
    }

    private let capacity: Int
    private var entries: [Entry] = []
    private var retained: Set<UUID> = []
    private var lastByPane: [UUID: CommandObservation] = [:]

    public init(capacity: Int = 1_000) {
        self.capacity = max(1, capacity)
    }

    public mutating func record(_ observation: CommandObservation) {
        guard !retained.contains(observation.id), !observation.command.isEmpty,
              observation.cwd.hasPrefix("/"), GhostText.isSafeLine(observation.cwd),
              GhostText.isSafeLine(observation.command) else { return }
        let previous = lastByPane.removeValue(forKey: observation.pane)
        let predecessor = previous.flatMap {
            $0.cwd == observation.cwd && $0.exitStatus == 0 && observation.exitStatus == 0
                && !observation.wasInterrupted ? $0.id : nil
        }
        entries.append(Entry(observation: observation, predecessor: predecessor))
        retained.insert(observation.id)
        if observation.exitStatus != nil, !observation.wasInterrupted {
            lastByPane[observation.pane] = observation
        }
        if entries.count > capacity {
            let oldest = entries.removeFirst().observation
            retained.remove(oldest.id)
            if lastByPane[oldest.pane]?.id == oldest.id { breakAdjacency(in: oldest.pane) }
        }
    }

    public mutating func breakAdjacency(in pane: UUID) {
        lastByPane.removeValue(forKey: pane)
    }

    public var snapshot: [CommandObservation] { entries.map(\.observation) }

    public func typed(
        prefix: String, pane: UUID, cwd: String, worktree: String?, now: Date = Date(),
        isValid: (String) -> Bool = { _ in true }
    ) -> String? {
        guard !prefix.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        var tiers = Array(repeating: [HistoryCommand](), count: 3)
        var order = Array(repeating: [String: Int](), count: tiers.count)
        for (index, entry) in entries.enumerated() {
            let item = entry.observation
            guard item.command.utf8.starts(with: prefix.utf8), item.command != prefix else { continue }
            let tier: Int
            if item.cwd == cwd { tier = item.pane == pane ? 0 : 1 }
            else if let worktree, item.worktree == worktree { tier = 2 }
            else { continue }
            tiers[tier].append(.init(command: item.command, timestamp: item.completedAt, cwd: item.cwd, source: .zsh))
            order[tier][item.command.trimmingCharacters(in: .whitespacesAndNewlines)] = index
        }
        for (tier, commands) in tiers.enumerated() where !commands.isEmpty {
            let ranked = HistoryRanker().rank(commands: commands, prefix: prefix, cwd: cwd, now: now, limit: commands.count)
            let best = ranked.filter { $0.command != prefix && isValid($0.command) }.max {
                if $0.score != $1.score { return $0.score < $1.score }
                return order[tier][$0.command, default: -1] < order[tier][$1.command, default: -1]
            }
            if let best { return best.command }
        }
        return nil
    }

    public func following(_ command: String, cwd: String) -> String? {
        let matching = Set(entries.lazy.map(\.observation).filter {
            $0.cwd == cwd && $0.command == command && $0.exitStatus == 0
        }.map(\.id))
        var support: [String: Int] = [:]
        for entry in entries {
            guard let predecessor = entry.predecessor, matching.contains(predecessor) else { continue }
            support[entry.observation.command, default: 0] += 1
        }
        guard let winner = support.max(by: { $0.value < $1.value }), winner.value >= 2,
              support.allSatisfy({ $0.key == winner.key || $0.value < winner.value })
        else { return nil }
        return winner.key
    }
}
