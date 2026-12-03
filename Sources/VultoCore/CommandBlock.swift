import Foundation

public struct CommandBlock: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let command: String
    public let cwd: String
    public let startedAt: Date
    public var result: Result?

    public struct Result: Equatable, Sendable {
        public let exitStatus: Int?
        public let output: String

        public var wasInterrupted: Bool {
            // Shells report these common interruption and termination signals as 128 plus the signal number.
            switch exitStatus {
            case 129, 130, 131, 137, 143: true
            default: false
            }
        }

        public var isFailure: Bool {
            guard let exitStatus else { return false }
            return exitStatus != 0 && !wasInterrupted
        }

        public init(exitStatus: Int?, output: String) {
            self.exitStatus = exitStatus
            self.output = output
        }
    }

    public init(
        id: UUID = UUID(), command: String, cwd: String, startedAt: Date = Date(), result: Result? = nil
    ) {
        self.id = id
        self.command = command
        self.cwd = cwd
        self.startedAt = startedAt
        self.result = result
    }

    public static func output(after before: String, through after: String, command: String) -> String {
        let old = before.split(separator: "\n", omittingEmptySubsequences: false)
        let new = after.split(separator: "\n", omittingEmptySubsequences: false)
        let shared = zip(old, new).prefix { $0 == $1 }.count
        var lines = new.dropFirst(shared)
        if let line = lines.first, !command.isEmpty, line.contains(command.components(separatedBy: .newlines).first ?? command) {
            lines = lines.dropFirst()
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }
}
