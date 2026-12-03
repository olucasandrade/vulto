import Foundation

/// Translates reports from a single foreground terminal agent.
public struct TerminalAgentActivity {
    public enum Signal: Equatable, Sendable {
        case working
        case attention(ActivityState.Attention)
        case clearProgress
        case replyReady
        case failed

        public init?(kimiNotification text: String) {
            for (title, signal) in [
                ("Kimi Code approval required", Self.attention(.approval)),
                ("Kimi Code needs your answer", Self.attention(.reply)),
                ("Kimi Code task complete", Self.replyReady),
            ] where text == title || text.hasPrefix(title + ": ") {
                self = signal
                return
            }
            return nil
        }
    }

    private var run: ActivityState.ID?
    private var attention: ActivityState.Attention?
    private static let token = "terminal-agent"

    public init() {}

    public mutating func receive(_ signal: Signal, pane: UUID, agent: ActivityState.TerminalAgent) -> [ActivityState.Event] {
        switch signal {
        case .working:
            if let run {
                guard attention != nil else { return [] }
                attention = nil
                return [.resolve(run, token: Self.token)]
            }
            return [.start(start(pane: pane), terminalAgent: agent)]
        case .attention(let kind):
            guard attention != kind else { return [] }
            var events: [ActivityState.Event] = []
            let active: ActivityState.ID
            if let run {
                active = run
                if attention != nil { events.append(.resolve(run, token: Self.token)) }
            } else {
                active = start(pane: pane)
                events.append(.start(active, terminalAgent: agent))
            }
            attention = kind
            events.append(.request(active, token: Self.token, kind))
            return events
        case .clearProgress:
            // Kimi can clear its progress bar while its approval or question UI is open.
            return attention == nil ? close() : []
        case .replyReady, .failed:
            guard let run else { return [] }
            reset()
            let outcome: ActivityState.Outcome = signal == .replyReady ? .success : .failure(exitStatus: nil)
            return [.finish(run, outcome)]
        }
    }

    public mutating func close() -> [ActivityState.Event] {
        guard let run else { return [] }
        reset()
        return [.remove(run)]
    }

    private mutating func start(pane: UUID) -> ActivityState.ID {
        let id = ActivityState.ID(pane: pane, source: .terminalAgent, run: UUID())
        run = id
        return id
    }

    private mutating func reset() {
        run = nil
        attention = nil
    }
}
