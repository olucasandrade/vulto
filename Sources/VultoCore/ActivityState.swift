import Foundation

public struct ActivityState: Sendable {
    public enum Source: Hashable, Sendable { case terminal, terminalAgent, chat }
    public enum Attention: Hashable, Sendable { case approval, reply }

    public enum TerminalAgent: String, Sendable {
        case claude = "Claude Code"
        case codex = "Codex"
        case opencode = "OpenCode"
        case gemini = "Gemini CLI"
        case aider = "Aider"
        case goose = "Goose"
        case qwen = "Qwen Code"
        case kimi = "Kimi Code"

        public init?(command: String) {
            var words = command.split(maxSplits: 3, whereSeparator: \.isWhitespace)
            if let first = words.first, ["command", "vulto_with_activity"].contains(first) {
                words.removeFirst()
            }
            guard let executable = words.first?.split(separator: "/").last else { return nil }
            switch executable {
            case "claude": self = .claude
            case "codex": self = .codex
            case "opencode": self = .opencode
            case "gemini": self = .gemini
            case "aider": self = .aider
            case "goose": self = .goose
            case "qwen": self = .qwen
            case "kimi", "kimi-code": self = .kimi
            default: return nil
            }
        }
    }

    public struct ID: Hashable, Sendable {
        public let pane: UUID
        public let source: Source
        public let run: UUID

        public init(pane: UUID, source: Source, run: UUID) {
            self.pane = pane
            self.source = source
            self.run = run
        }
    }

    public enum Outcome: Hashable, Sendable {
        case success, failure(exitStatus: Int?), interrupted, unknown

        public init(shellStatus: Int?) {
            guard let shellStatus else { self = .unknown; return }
            if CommandBlock.Result(exitStatus: shellStatus, output: "").wasInterrupted { self = .interrupted }
            else if shellStatus == 0 { self = .success }
            else { self = .failure(exitStatus: shellStatus) }
        }
    }

    public enum Status: Hashable, Sendable {
        case running, waiting(Attention), possiblePrompt, ended(Outcome)

        fileprivate var priority: Int {
            switch self {
            case .waiting: 0
            case .ended(.failure): 1
            case .possiblePrompt: 2
            case .ended: 3
            case .running: 4
            }
        }
    }

    public struct Item: Identifiable, Hashable, Sendable {
        public let id: ID
        public let status: Status
        public let started: Duration
        public let terminalAgent: TerminalAgent?
        fileprivate let event: Duration
        fileprivate let rank: Int

        public func elapsed(at now: Duration) -> Duration {
            if case .ended = status { return max(.zero, event - started) }
            return max(.zero, now - started)
        }
    }

    public enum Event: Sendable {
        case start(ID, terminalAgent: TerminalAgent? = nil)
        case request(ID, token: String, Attention)
        case resolve(ID, token: String)
        case possiblePrompt(ID, Bool)
        case finish(ID, Outcome, chatOutOfView: Bool = false)
        case acknowledge(ID)
        case remove(ID)
        case removePane(UUID)
        case enabled(Bool)
    }

    private struct Request: Sendable {
        let kind: Attention
        let since: Duration
        let rank: Int
    }

    private struct Run: Sendable {
        let started: Duration
        let terminalAgent: TerminalAgent?
        let revealAt: Duration
        var event: Duration
        var rank: Int
        var requests: [String: Request] = [:]
        var possiblePrompt = false
        var appeared = false
        var outcome: Outcome?
        var expires: Duration?

        var oldest: Request? { requests.values.min { $0.rank < $1.rank } }
    }

    public private(set) var isEnabled: Bool
    private var runs: [ID: Run] = [:]
    private var sequence = 0
    private static let delay = Duration.seconds(2)

    public init(enabled: Bool = true) { isEnabled = enabled }

    public mutating func apply(_ event: Event, at now: Duration) {
        advance(to: now)
        sequence += 1
        switch event {
        case .start(let id, let terminalAgent):
            guard runs[id] == nil else { return }
            runs = runs.filter { $0.key.pane != id.pane || $0.key.source != id.source || $0.value.outcome != nil }
            let revealAt: Duration = switch id.source {
            case .chat, .terminalAgent: now
            case .terminal: now + Self.delay
            }
            update(id, Run(started: now, terminalAgent: terminalAgent, revealAt: revealAt, event: now, rank: sequence), at: now)
        case .remove(let id):
            runs.removeValue(forKey: id)
        case .removePane(let pane):
            runs = runs.filter { $0.key.pane != pane }
        case .enabled(let value):
            guard isEnabled != value else { return }
            isEnabled = value
            runs = runs.filter { $0.value.outcome == nil }
            for id in Array(runs.keys) { runs[id]?.appeared = false }
        case .acknowledge(let id):
            if runs[id]?.outcome != nil { runs.removeValue(forKey: id) }
        case .request(let id, let token, let kind):
            guard var run = live(id), run.requests[token] == nil else { return }
            run.requests[token] = Request(kind: kind, since: now, rank: sequence)
            update(id, run, at: now)
        case .resolve(let id, let token):
            guard var run = live(id), run.requests.removeValue(forKey: token) != nil else { return }
            update(id, run, at: now)
        case .possiblePrompt(let id, let value):
            guard var run = live(id), run.possiblePrompt != value else { return }
            run.possiblePrompt = value
            update(id, run, at: now)
        case .finish(let id, let outcome, let chatOutOfView):
            guard var run = live(id) else { return }
            let reportChatReply = id.source == .chat && chatOutOfView
            let duration: Duration? = switch outcome {
            case .failure: .seconds(8)
            case .success where run.appeared || reportChatReply: .seconds(4)
            case .interrupted where run.appeared: .seconds(4)
            default: nil
            }
            guard isEnabled, let duration else { runs.removeValue(forKey: id); return }
            run.outcome = outcome
            run.expires = now + duration
            run.requests.removeAll()
            update(id, run, at: now)
        }
    }

    public mutating func advance(to now: Duration) {
        runs = runs.filter { $0.value.expires.map { now < $0 } ?? true }
        guard isEnabled else { return }
        for id in Array(runs.keys) {
            guard var run = live(id), visibleStatus(of: run, at: now) != nil else { continue }
            run.appeared = true
            runs[id] = run
        }
    }

    public func hasRequest(_ id: ID, token: String) -> Bool {
        live(id)?.requests[token] != nil
    }

    public func items(at now: Duration) -> [Item] {
        guard isEnabled else { return [] }
        let agentPanes = Set(runs.compactMap { id, run in
            id.source == .terminalAgent && (run.expires.map { now < $0 } ?? true) ? id.pane : nil
        })
        return runs.compactMap { id, run -> Item? in
            guard let status = visibleStatus(of: run, at: now),
                  run.expires.map({ now < $0 }) ?? true else { return nil }
            if id.source == .terminal, status == .running, agentPanes.contains(id.pane) { return nil }
            let oldest = run.oldest
            return Item(
                id: id, status: status, started: run.started, terminalAgent: run.terminalAgent,
                event: oldest?.since ?? run.event, rank: oldest?.rank ?? run.rank
            )
        }.sorted { left, right in
            if left.status.priority != right.status.priority { return left.status.priority < right.status.priority }
            if left.status.priority == 0 { return (left.event, left.rank) < (right.event, right.rank) }
            return (left.event, left.rank) > (right.event, right.rank)
        }
    }

    public func nextUpdate(after now: Duration) -> Duration? {
        guard isEnabled else { return nil }
        return runs.values.compactMap { run in
            if let expiry = run.expires { return expiry }
            guard run.revealAt > now, run.requests.isEmpty, !run.possiblePrompt else { return nil }
            return run.revealAt
        }.min()
    }

    private func live(_ id: ID) -> Run? {
        guard let run = runs[id], run.outcome == nil else { return nil }
        return run
    }

    private mutating func update(_ id: ID, _ value: Run, at now: Duration) {
        var run = value
        run.event = now
        run.rank = sequence
        if isEnabled, visibleStatus(of: run, at: now) != nil { run.appeared = true }
        runs[id] = run
    }

    private func visibleStatus(of run: Run, at now: Duration) -> Status? {
        if let outcome = run.outcome { return .ended(outcome) }
        if let request = run.oldest { return .waiting(request.kind) }
        if run.possiblePrompt { return .possiblePrompt }
        return now >= run.revealAt ? .running : nil
    }
}
