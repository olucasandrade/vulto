import Foundation
import Testing
@testable import VultoCore

@Test func activityCorrelatesConcurrentRunsAndRequests() {
    let pane = UUID()
    let terminal = ActivityState.ID(pane: pane, source: .terminal, run: UUID())
    let other = ActivityState.ID(pane: UUID(), source: .terminal, run: UUID())
    let chat = ActivityState.ID(pane: pane, source: .chat, run: UUID())
    var state = ActivityState()
    state.apply(.start(terminal, terminalAgent: .claude), at: .zero)
    state.apply(.start(other), at: .zero)
    state.apply(.start(chat), at: .seconds(1))
    #expect(state.items(at: .seconds(1)).map(\.id) == [chat])
    #expect(state.items(at: .seconds(1)).first?.status == .running)
    #expect(state.nextUpdate(after: .seconds(1)) == .seconds(2))

    state.apply(.request(chat, token: "one", .approval), at: .seconds(1))
    state.apply(.request(other, token: "script", .reply), at: .seconds(1))
    state.apply(.request(chat, token: "two", .approval), at: .seconds(1))
    #expect(state.items(at: .seconds(1)).map(\.id) == [chat, other])
    state.apply(.acknowledge(chat), at: .seconds(1))
    state.apply(.request(chat, token: "one", .reply), at: .seconds(1))
    #expect(state.items(at: .seconds(1)).first?.status == .waiting(.approval))
    state.apply(.resolve(chat, token: "one"), at: .seconds(2))
    state.apply(.finish(terminal, .failure(exitStatus: 9)), at: .seconds(2))
    #expect(state.items(at: .seconds(2)).map(\.id) == [other, chat, terminal])
    #expect(state.items(at: .seconds(2)).last?.terminalAgent == .claude)
    state.apply(.resolve(chat, token: "one"), at: .seconds(2))
    #expect(state.hasRequest(chat, token: "two"))

    state.apply(.finish(terminal, .success), at: .seconds(3))
    #expect(state.items(at: .seconds(3)).last?.status == .ended(.failure(exitStatus: 9)))
    state.apply(.finish(chat, .success), at: .seconds(3))
    #expect(!state.hasRequest(chat, token: "two"))
    state.apply(.removePane(pane), at: .seconds(4))
    state.apply(.finish(chat, .failure(exitStatus: nil)), at: .seconds(4))
    #expect(state.items(at: .seconds(4)).map(\.id) == [other])
    state.apply(.removePane(other.pane), at: .seconds(4))
    #expect(state.items(at: .seconds(4)).isEmpty)
    #expect(state.nextUpdate(after: .seconds(4)) == nil)
}

@Test func activityUsesVisibilityAndExpiryWindows() {
    let terminal = ActivityState.ID(pane: UUID(), source: .terminal, run: UUID())
    let chat = ActivityState.ID(pane: UUID(), source: .chat, run: UUID())
    var state = ActivityState()
    state.apply(.start(terminal), at: .zero)
    state.apply(.finish(terminal, .success), at: .seconds(1))
    #expect(state.items(at: .seconds(1)).isEmpty)
    state.apply(.start(chat), at: .seconds(1))
    state.apply(.finish(chat, .success, chatOutOfView: true), at: .seconds(2))
    #expect(state.items(at: .seconds(2)).first?.status == .ended(.success))
    #expect(state.items(at: .seconds(4)).first?.elapsed(at: .seconds(4)) == .seconds(1))
    #expect(state.nextUpdate(after: .seconds(2)) == .seconds(6))
    state.advance(to: .seconds(6))
    #expect(state.items(at: .seconds(6)).isEmpty)

    state.apply(.start(terminal), at: .seconds(7))
    state.apply(.finish(terminal, .init(shellStatus: 1)), at: .seconds(7))
    #expect(state.items(at: .seconds(7)).first?.status == .ended(.failure(exitStatus: 1)))
    #expect(state.nextUpdate(after: .seconds(7)) == .seconds(15))
    state.advance(to: .seconds(15))
    state.apply(.start(terminal), at: .seconds(16))
    state.apply(.request(terminal, token: "prompt", .reply), at: .seconds(17))
    state.apply(.finish(terminal, .init(shellStatus: 130)), at: .seconds(18))
    #expect(state.items(at: .seconds(18)).first?.status == .ended(.interrupted))
    state.apply(.acknowledge(terminal), at: .seconds(18))
    #expect(state.items(at: .seconds(18)).isEmpty)
}

@Test func activityShowsSubmittedChatWorkImmediatelyAlongsideForegroundShellCommands() {
    let terminal = ActivityState.ID(pane: UUID(), source: .terminal, run: UUID())
    let chat = ActivityState.ID(pane: terminal.pane, source: .chat, run: UUID())
    var state = ActivityState()

    state.apply(.start(terminal), at: .zero)
    state.apply(.start(chat), at: .zero)
    #expect(state.items(at: .zero).map(\.id) == [chat])
    #expect(state.items(at: .seconds(2)).map(\.id) == [chat, terminal])
    state.apply(.request(chat, token: "approval", .approval), at: .seconds(3))
    #expect(state.items(at: .seconds(3)).map(\.status) == [.waiting(.approval), .running])
    state.apply(.resolve(chat, token: "approval"), at: .seconds(4))
    #expect(state.items(at: .seconds(4)).map(\.status) == [.running, .running])
    state.apply(.finish(chat, .success), at: .seconds(5))
    #expect(state.items(at: .seconds(9)).map(\.id) == [terminal])
}

@Test func commandActivityShowsAnyForegroundShellCommandAfterTheDelay() {
    let terminal = ActivityState.ID(pane: UUID(), source: .terminal, run: UUID())
    var state = ActivityState()

    state.apply(.start(terminal), at: .zero)
    #expect(state.items(at: .seconds(1)).isEmpty)
    #expect(state.nextUpdate(after: .seconds(1)) == .seconds(2))
    #expect(state.items(at: .seconds(3)).map(\.status) == [.running])
    state.apply(.finish(terminal, .success), at: .seconds(3))
    #expect(state.items(at: .seconds(3)).map(\.status) == [.ended(.success)])
}

@Test func activityDropsStaleCallbacksAndReenablesOnlyLiveWork() {
    let previous = ActivityState.ID(pane: UUID(), source: .chat, run: UUID())
    let current = ActivityState.ID(pane: previous.pane, source: .chat, run: UUID())
    let terminal = ActivityState.ID(pane: UUID(), source: .terminal, run: UUID())
    var state = ActivityState()
    state.apply(.start(previous), at: .zero)
    state.apply(.start(current), at: .seconds(1))
    state.apply(.request(previous, token: "stale", .approval), at: .seconds(1))
    state.apply(.finish(previous, .failure(exitStatus: nil)), at: .seconds(1))
    #expect(state.items(at: .seconds(1)).map(\.id) == [current])

    state.apply(.start(terminal), at: .seconds(1))
    state.apply(.request(terminal, token: "first", .reply), at: .seconds(1))
    state.apply(.resolve(terminal, token: "first"), at: .seconds(2))
    state.apply(.request(terminal, token: "second", .reply), at: .seconds(2))
    state.apply(.resolve(terminal, token: "first"), at: .seconds(2))
    #expect(state.items(at: .seconds(2)).first?.status == .waiting(.reply))

    state.apply(.enabled(false), at: .seconds(2))
    state.apply(.finish(terminal, .success), at: .seconds(3))
    state.apply(.request(current, token: "live", .approval), at: .seconds(3))
    #expect(state.items(at: .seconds(3)).isEmpty)
    #expect(state.nextUpdate(after: .seconds(3)) == nil)
    state.apply(.enabled(true), at: .seconds(4))
    #expect(state.items(at: .seconds(4)).map(\.id) == [current])
    state.apply(.finish(current, .unknown), at: .seconds(5))
    #expect(state.items(at: .seconds(5)).isEmpty)
}

@Test func commandActivitySettingsKeepOlderFilesAndExplicitOptOut() throws {
    let old = try JSONDecoder().decode(VultoSettings.self, from: Data(#"{"autocompleteEnabled":false}"#.utf8))
    #expect(old.showCommandActivity)
    #expect(!old.autocompleteEnabled)
    let stored = try JSONEncoder().encode(VultoSettings(showCommandActivity: false))
    let decoded = try JSONDecoder().decode(VultoSettings.self, from: stored)
    #expect(!decoded.showCommandActivity)
}

@Test func terminalAgentLabelsUseRecognizedExecutables() {
    #expect(ActivityState.TerminalAgent(command: "claude --continue") == .claude)
    #expect(ActivityState.TerminalAgent(command: "/opt/homebrew/bin/codex") == .codex)
    #expect(ActivityState.TerminalAgent(command: "/Users/test/.kimi-code/bin/kimi") == .kimi)
    #expect(ActivityState.TerminalAgent(command: "kimi-code") == .kimi)
    #expect(ActivityState.TerminalAgent(command: "vulto_with_activity opencode") == .opencode)
    #expect(ActivityState.TerminalAgent(command: "echo claude") == nil)
    #expect(ActivityState.TerminalAgent(command: "claude-backup") == nil)
}

@Test func kimiTerminalReportsWorkAndAttentionBeforeTheProcessExits() {
    let pane = UUID()
    var terminal = TerminalAgentActivity()
    var state = ActivityState()

    func post(_ signal: TerminalAgentActivity.Signal, at time: Duration) {
        for event in terminal.receive(signal, pane: pane, agent: .kimi) { state.apply(event, at: time) }
    }

    let shell = ActivityState.ID(pane: pane, source: .terminal, run: UUID())
    state.apply(.start(shell, terminalAgent: .kimi), at: .zero)
    post(.clearProgress, at: .zero)
    #expect(state.items(at: .zero).isEmpty)
    post(.working, at: .seconds(1))
    let first = state.items(at: .seconds(1)).first
    #expect(first?.status == .running)
    #expect(first?.id.source == .terminalAgent)
    post(.attention(.approval), at: .seconds(2))
    post(.clearProgress, at: .seconds(2))
    #expect(state.items(at: .seconds(2)).map(\.status) == [.waiting(.approval)])
    post(.working, at: .seconds(3))
    #expect(state.items(at: .seconds(3)).map(\.status) == [.running])
    #expect(state.items(at: .seconds(3)).first?.id == first?.id)
    post(.clearProgress, at: .seconds(4))
    #expect(state.items(at: .seconds(4)).map(\.id) == [shell])
    post(.working, at: .seconds(5))
    #expect(state.items(at: .seconds(5)).first?.id != first?.id)
    for event in terminal.close() { state.apply(event, at: .seconds(6)) }
    #expect(state.items(at: .seconds(6)).map(\.id) == [shell])
}

@Test func kimiTerminalNotificationsTakeOnlyKnownSignalPrefixes() {
    typealias Signal = TerminalAgentActivity.Signal
    #expect(Signal(kimiNotification: "Kimi Code approval required: Bash") == .attention(.approval))
    #expect(Signal(kimiNotification: "Kimi Code needs your answer: example") == .attention(.reply))
    #expect(Signal(kimiNotification: "Kimi Code task complete") == .replyReady)
    #expect(Signal(kimiNotification: "Kimi Code approval required later") == nil)
}
