import Foundation
import VultoCore
import XCTest
@testable import VultoComplete

final class CompleteTests: XCTestCase {
    func testSubcommandCorrectionKeepsArgumentsAndSkipsAmbiguousInput() {
        let specs = MemoryCompletionSpecStore(specs: [
            CompletionSpec(name: "git", subcommands: [.init(name: "commit"), .init(name: "config"), .init(name: "log"), .init(name: "tag")]),
        ])
        XCTAssertEqual(GhostText.correction(for: "git cnmoit", specs: specs), "git commit")
        XCTAssertEqual(GhostText.correction(for: " git  comimt -m \"first pass\"", specs: specs), " git  commit -m \"first pass\"")
        XCTAssertNil(GhostText.correction(for: "git comm", specs: specs))
        XCTAssertNil(GhostText.correction(for: "git lag", specs: specs))
        XCTAssertNil(GhostText.correction(for: "git cnmoit | cat", specs: specs))
        XCTAssertNil(GhostText.correction(for: "git cnmoit -m 'open", specs: specs))
    }

    func testCorrectionsUseInstalledCommandsNestedSpecsFlagsAndHistory() {
        let specs = MemoryCompletionSpecStore(specs: [
            CompletionSpec(name: "git", subcommands: [.init(name: "commit", children: [.init(name: "--amend")])]),
            CompletionSpec(name: "swift", subcommands: [.init(name: "package", children: [.init(name: "resolve")])]),
        ])
        XCTAssertEqual(GhostText.correction(for: "git cnmonit", specs: specs), "git commit")
        XCTAssertEqual(GhostText.correction(for: "pythno3 script.py", specs: specs, commands: ["python3"]), "python3 script.py")
        XCTAssertEqual(GhostText.correction(for: "swift package resovle", specs: specs), "swift package resolve")
        XCTAssertEqual(GhostText.correction(for: "git commit -m 'two words' --amned", specs: specs), "git commit -m 'two words' --amend")
        XCTAssertEqual(
            GhostText.correction(for: "kubectl geet pods --ouptut=json", specs: specs, history: ["kubectl get pods --output=yaml"]),
            "kubectl get pods --ouptut=json"
        )
        XCTAssertEqual(
            GhostText.correction(for: "kubectl get pods --ouptut=json", specs: specs, history: ["kubectl get pods --output yaml"]),
            "kubectl get pods --output=json"
        )
        XCTAssertNil(GhostText.correction(for: "git commit -- --amned", specs: specs))
        XCTAssertNil(GhostText.correction(for: "git commit documet.txt", specs: specs))
        XCTAssertNil(GhostText.correction(for: "pythno3 | cat", specs: specs, commands: ["python3"]))
        XCTAssertNil(GhostText.correction(for: "gittt", specs: specs, commands: ["git;"]))
    }

    func testNpmRecoveryUsesTheActualFailure() {
        let missing = CommandBlock(command: "npm install", cwd: "/repo", result: .init(exitStatus: 127, output: "zsh: command not found: npm"))
        XCTAssertEqual(GhostText.recoveryAction(after: missing, commands: ["nvm"], hasNodeVersionFile: true), "nvm use")
        XCTAssertEqual(
            GhostText.recoveryAction(after: missing, commands: [], hasNodeVersionFile: false, homebrewNodeDirectory: "/opt/homebrew/bin"),
            "export PATH=\"/opt/homebrew/bin:$PATH\""
        )
        let noProject = CommandBlock(command: "npm install", cwd: "/repo", result: .init(exitStatus: 254, output: "npm ERR! code ENOENT: package.json"))
        XCTAssertEqual(
            GhostText.recoveryAction(after: noProject, commands: ["npm"], hasNodeVersionFile: false),
            "find . -maxdepth 3 -name package.json"
        )
    }

    func testGitRecoveryDistinguishesRepositoryAndPushFailures() {
        let outside = CommandBlock(command: "git status", cwd: "/tmp", result: .init(exitStatus: 128, output: "fatal: not a git repository"))
        let rejected = CommandBlock(command: "git push", cwd: "/repo", result: .init(exitStatus: 1, output: "[rejected] main -> main (non-fast-forward)"))
        XCTAssertEqual(GhostText.recoveryAction(after: outside, commands: ["git"], hasNodeVersionFile: false), "find . -maxdepth 3 -name .git")
        XCTAssertEqual(GhostText.recoveryAction(after: rejected, commands: ["git"], hasNodeVersionFile: false), "git fetch")
    }

    func testStagedCommandOnlyTriggersAfterSuccess() {
        let staged = CommandBlock(command: "git add Readme.md", cwd: "/repo", result: .init(exitStatus: 0, output: ""))
        let failed = CommandBlock(command: "git add unknown", cwd: "/repo", result: .init(exitStatus: 1, output: ""))
        XCTAssertTrue(GhostText.isStagingCommand(staged))
        XCTAssertFalse(GhostText.isStagingCommand(failed))
    }

    func testEmptyPromptSuggestionsUseRepositoryAndSuccessfulCommit() {
        let commit = CommandBlock(command: "git commit -m example", cwd: "/repo", result: .init(exitStatus: 0, output: ""))
        let failed = CommandBlock(command: "git commit", cwd: "/repo", result: .init(exitStatus: 1, output: ""))
        XCTAssertEqual(GhostText.nextCommand(after: nil, inGitRepository: false), "ls")
        XCTAssertEqual(GhostText.nextCommand(after: nil, inGitRepository: true), "git status")
        XCTAssertEqual(GhostText.nextCommand(after: commit, inGitRepository: true), "git push")
        XCTAssertEqual(GhostText.nextCommand(after: failed, inGitRepository: true), "git status")
    }

    func testImmediateActionsRequireAnApplicableCompletedCommand() {
        func action(_ command: String, status: Int = 0, git: Bool = true) -> String? {
            let block = CommandBlock(command: command, cwd: "/repo", result: .init(exitStatus: status, output: ""))
            return GhostText.immediateAction(after: block, inGitRepository: git)
        }
        XCTAssertEqual(action("git add 'changes.md'"), "git diff --cached")
        XCTAssertEqual(action("swift build", git: false), "swift test")
        XCTAssertEqual(action("cargo build", git: false), "cargo test")
        XCTAssertNil(action("git commit --dry-run"))
        XCTAssertNil(action("git add --dry-run changes.md"))
        XCTAssertNil(action("git add changes.md && false"))
        XCTAssertNil(action("cargo build", status: 1))
    }

    @MainActor
    func testHistoricalFollowUpRanksRepeatedSequences() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let history = """
        git add .
        git add .
        git diff --cached
        git add .
        git diff --cached
        git add .
        git status
        """
        try history.write(to: home.appendingPathComponent(".zsh_history"), atomically: true, encoding: .utf8)
        let cache = HistoryCompletionCache(home: home)
        let followUp = await cache.following("git add .", cwd: "/repo")
        XCTAssertEqual(followUp, "git diff --cached")
        let unknownFollowUp = await cache.following("unknown command", cwd: "/repo")
        XCTAssertNil(unknownFollowUp)
    }

    func testZshExtendedHistory() {
        let text = """
        : 1700000000:0;git status
        ls -la
        """
        let commands = HistoryParser.parseZsh(text)
        XCTAssertEqual(commands.map(\.command), ["git status", "ls -la"])
        XCTAssertEqual(commands[0].timestamp, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertNil(commands[1].timestamp)
        XCTAssertEqual(commands[0].source, .zsh)
    }

    func testZshHistoryDecodesEscapedColonAndTrailingBackslash() {
        let commands = HistoryParser.parseZsh("\\:; print unchanged\n: 1700000000:0;print slash\\\\ \nprint next")
        XCTAssertEqual(commands.map(\.command), [":; print unchanged", "print slash\\\\", "print next"])
    }

    func testRecallSnapshotPreservesExactSingleLinesAndKnownMetadata() async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fish = home.appendingPathComponent(".local/share/fish/fish_history")
        try files.createDirectory(at: fish.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? files.removeItem(at: home) }
        let zsh = ": 1700000000:0;print first\\\ncontinuation\n  print zsh  \n"
        let bash = "echo undated\n#1700000000\nprintf 'first\nsecond'\n#1700000001\necho dated\n"
        let fishHistory = "- cmd: printf \\\\n\n  when: 1700000002\n  paths:\n    - /required/file\n- cmd: first\\nsecond\n"
        try Data(zsh.utf8).write(to: home.appendingPathComponent(".zsh_history"))
        try Data(bash.utf8).write(to: home.appendingPathComponent(".bash_history"))
        try Data(fishHistory.utf8).write(to: fish)
        let cache = HistoryCompletionCache(home: home)
        let snapshot = await cache.recallSnapshot()
        let entries = snapshot.flatMap { $0 }
        XCTAssertEqual(entries.map(\.command), ["  print zsh  ", "echo undated", "echo dated", #"printf \n"#])
        XCTAssertNil(entries.first { $0.command == "echo undated" }?.timestamp)
        XCTAssertEqual(entries.first { $0.command == "echo dated" }?.timestamp, Date(timeIntervalSince1970: 1_700_000_001))
        XCTAssertNil(entries.first { $0.source == .fish }?.cwd)
    }

    func testRecallSnapshotBoundsTheHistoryTailAndSkipsPartialRecords() async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: home) }
        let original = home.appendingPathComponent(".zsh_history")
        let tail = "inside-continuation\\\nlast-fragment\n"
        let padding = String(repeating: "x", count: 4 * 1024 * 1024)
        let recent = (0..<2_100).map { "echo fixture\($0)\n" }.joined()
        try Data(("print too-old\\\n" + padding + tail + recent).utf8).write(to: original)
        let cache = HistoryCompletionCache(home: home)
        let snapshot = await cache.recallSnapshot()
        let entries = try XCTUnwrap(snapshot.first)
        XCTAssertEqual(entries.count, 2_000)
        XCTAssertEqual(entries.first?.command, "echo fixture100")
        XCTAssertEqual(entries.last?.command, "echo fixture2099")
    }

    func testBashTimestamps() {
        let text = """
        #1700000000
        git diff
        echo hi
        """
        let commands = HistoryParser.parseBash(text)
        XCTAssertEqual(commands.map(\.command), ["git diff", "echo hi"])
        XCTAssertEqual(commands[0].timestamp, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertNil(commands[1].timestamp)
    }

    func testFishHistory() {
        let text = """
        - cmd: git status
          when: 1700000000
          paths:
            - /tmp/proj
        - cmd: ls
          when: 1700001000
        """
        let commands = HistoryParser.parseFish(text)
        XCTAssertEqual(commands.count, 2)
        XCTAssertEqual(commands[0].cwd, "/tmp/proj")
        XCTAssertEqual(commands[1].command, "ls")
        XCTAssertNil(commands[1].cwd)
    }

    func testRankerPrefersRecentSameDirectory() {
        let now = Date(timeIntervalSince1970: 1_700_086_400)
        let commands = [
            HistoryCommand(
                command: "git status",
                timestamp: now.addingTimeInterval(-60),
                cwd: "/repo",
                source: .fish
            ),
            HistoryCommand(
                command: "make test",
                timestamp: now.addingTimeInterval(-60 * 60 * 24 * 40),
                cwd: "/other",
                source: .fish
            ),
        ]
        let ranked = HistoryRanker().rank(commands: commands, prefix: "", cwd: "/repo", now: now, limit: 5)
        XCTAssertEqual(ranked.first?.command, "git status")
    }

    func testPrefixFilterAndFrequency() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let commands = [
            HistoryCommand(command: "git status", timestamp: now, cwd: nil, source: .zsh),
            HistoryCommand(command: "git status", timestamp: now, cwd: nil, source: .zsh),
            HistoryCommand(command: "git diff", timestamp: now, cwd: nil, source: .zsh),
            HistoryCommand(command: "ls", timestamp: now, cwd: nil, source: .zsh),
        ]
        let ranked = HistoryRanker().rank(commands: commands, prefix: "git", cwd: "/repo", now: now, limit: 5)
        XCTAssertEqual(ranked.map(\.command), ["git status", "git diff"])
    }

    func testSpecSuggestions() {
        let spec = CompletionSpec(
            name: "git",
            subcommands: [
                CompletionNode(name: "status", description: "status"),
                CompletionNode(name: "commit", description: "commit", children: [
                    CompletionNode(name: "--amend", description: "amend"),
                ]),
            ],
            options: [CompletionNode(name: "--help", description: "help")]
        )
        let store = MemoryCompletionSpecStore(specs: [spec])
        let top = CommandLineTokens.suggestions(line: "git ", store: store).map(\.name)
        XCTAssertTrue(top.contains("status"))
        XCTAssertTrue(top.contains("--help"))
        let nested = CommandLineTokens.suggestions(line: "git commit ", store: store).map(\.name)
        XCTAssertEqual(nested, ["--amend"])
        let partial = CommandLineTokens.suggestions(line: "git sta", store: store).map(\.name)
        XCTAssertEqual(partial, ["status"])
    }

    func testQuotedAndPartialShellArguments() {
        XCTAssertEqual(
            CommandLineTokens.tokenize(#"git commit -m "hello world""#),
            ["git", "commit", "-m", "hello world"]
        )
        XCTAssertEqual(CommandLineTokens.tokenize(#"git commit -m "hello world"#), ["git", "commit", "-m", "hello world"])
        XCTAssertEqual(CommandLineTokens.tokenize(#"cd folder\ name"#), ["cd", "folder name"])
        XCTAssertEqual(CommandLineTokens.tokenize(#"echo ''"#), ["echo", ""])
    }

    func testGhostTextPrefersHistoryBeforeStaticOption() {
        let specs = MemoryCompletionSpecStore(specs: [
            CompletionSpec(name: "git", subcommands: [
                CompletionNode(name: "status"),
                CompletionNode(name: "commit", children: [CompletionNode(name: "--message")]),
            ]),
        ])
        let history = [HistoryCommand(command: "git commit --message='hello'", timestamp: nil, cwd: "/repo", source: .zsh)]
        XCTAssertEqual(GhostText.suggest(prefix: "git sta", cwd: "/repo", history: [], specs: specs), "git status")
        XCTAssertEqual(GhostText.suggest(prefix: "git commit --m", cwd: "/repo", history: [], specs: specs), "git commit --message")
        XCTAssertEqual(
            GhostText.suggest(prefix: "git commit --m", cwd: "/repo", history: history, specs: specs),
            "git commit --message='hello'"
        )
        XCTAssertNil(GhostText.suggest(prefix: "git commit; ls", cwd: "/repo", history: [], specs: specs))
    }

    func testDecodesMetafiedZshHistory() {
        var bytes = Data("echo caf".utf8)
        bytes.append(contentsOf: [0xC3, 0x83, UInt8(0xA9) ^ 32, 10])
        XCTAssertEqual(HistoryParser.parseZsh(bytes).map(\.command), ["echo café"])
    }

    func testHistoryCacheRefreshesChangedFiles() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let historyURL = home.appendingPathComponent(".zsh_history")
        let cache = HistoryCompletionCache(home: home)
        let specs = MemoryCompletionSpecStore(specs: [])
        try "git status\n".write(to: historyURL, atomically: true, encoding: .utf8)
        await cache.prepare()
        let first = await cache.suggest(prefix: "git st", cwd: "/repo", specs: specs)
        XCTAssertEqual(first, "git status")
        try "git stash list\n".write(to: historyURL, atomically: true, encoding: .utf8)
        let next = await cache.suggest(prefix: "git st", cwd: "/repo", specs: specs)
        XCTAssertEqual(next, "git stash list")
    }

}

extension CompleteTests {
    func testAutocompleteReplay() {
        let a = "/fixture/a"
        let b = "/fixture/b"
        let unfamiliar = "/fixture/new"
        let filtered = "swift test --filter ParserTests"
        let events: [(pane: Int, cwd: String, command: String, status: Int)] = [
            (0, a, "swift build", 0), (1, b, "swift build", 0),
            (0, a, filtered, 1), (1, b, "swift test", 0),
            (0, a, filtered, 0), (0, a, "swift build", 0), (0, a, filtered, 0),
            (1, b, "git add README.md", 0), (1, b, "git diff --cached", 0),
            (0, a, "swift build", 0), (0, a, filtered, 0),
            (1, b, "git cnmoit", 1), (1, b, "git commit", 0),
            (2, unfamiliar, "missing-tool", 127), (2, unfamiliar, "command -v missing-tool", 1),
        ]
        let specs = MemoryCompletionSpecStore(specs: [
            .init(name: "git", subcommands: [.init(name: "commit"), .init(name: "status")]),
            .init(name: "swift", subcommands: [.init(name: "build"), .init(name: "test")]),
        ])
        func replay(learnsSessions: Bool) -> (correct: Int, eligible: Int) {
            let clock = ContinuousClock()
            var durations: [Duration] = []
            var history: [HistoryCommand] = []
            var observed = ObservedCommands()
            let panes = [UUID(), UUID(), UUID()]
            var lastByPane: [Int: CommandBlock] = [:]
            var shown = 0
            var correct = 0
            var eligible = 0
            var saved = 0
            for (index, event) in events.enumerated() {
                let now = Date(timeIntervalSince1970: Double(index * 60))
                let last = lastByPane[event.pane].flatMap { $0.cwd == event.cwd ? $0 : nil }
                let root = event.cwd != unfamiliar ? event.cwd : nil
                for length in 0..<event.command.count {
                    let prefix = String(event.command.prefix(length))
                    let start = clock.now
                    let candidate: String?
                    if prefix.isEmpty {
                        let learned = last.flatMap {
                            learnsSessions && $0.result?.exitStatus == 0 && !GhostText.isStagingCommand($0)
                                ? observed.following($0.command, cwd: event.cwd) : nil
                        }
                        let successors = zip(history, history.dropFirst()).filter {
                            $0.command == last?.command && $0.command != $1.command
                        }.map { $1 }
                        candidate = last.flatMap { GhostText.missingCommandDiagnostic(after: $0, commands: []) }
                            ?? learned
                            ?? GhostText.immediateAction(after: last, inGitRepository: root != nil)
                            ?? HistoryRanker().rank(commands: successors, prefix: "", cwd: event.cwd, now: now, limit: 1).first?.command
                            ?? GhostText.nextCommand(after: last, inGitRepository: root != nil)
                    } else {
                        let projectMatch = learnsSessions
                            ? observed.typed(prefix: prefix, pane: panes[event.pane], cwd: event.cwd, worktree: root, now: now) : nil
                        candidate = projectMatch ?? GhostText.suggest(prefix: prefix, cwd: event.cwd, history: history, specs: specs, now: now)
                            ?? GhostText.correction(for: prefix, specs: specs)
                    }
                    durations.append(start.duration(to: clock.now))
                    eligible += 1
                    if candidate != nil { shown += 1 }
                    if candidate == event.command {
                        correct += 1
                        saved += event.command.count - length
                    }
                }
                let block = CommandBlock(
                    command: event.command, cwd: event.cwd, startedAt: now, result: .init(exitStatus: event.status, output: "")
                )
                lastByPane[event.pane] = block
                history.append(.init(command: event.command, timestamp: now, cwd: nil, source: .zsh))
                if learnsSessions {
                    observed.record(.init(
                        id: block.id, pane: panes[event.pane], command: event.command, cwd: event.cwd, worktree: root,
                        completedAt: now, exitStatus: event.status, wasInterrupted: false
                    ))
                }
            }
            durations.sort()
            let label = learnsSessions ? "observed" : "baseline"
            let p50 = durations[(eligible - 1) / 2]
            let p95 = durations[(eligible - 1) * 95 / 100]
            print("Autocomplete replay \(label): events=\(events.count) eligible=\(eligible) shown=\(shown) correct=\(correct) potentialCharactersSaved=\(saved) p50=\(p50) p95=\(p95)")
            XCTAssertLessThan(shown, eligible)
            return (correct, eligible)
        }
        let baseline = replay(learnsSessions: false)
        let observed = replay(learnsSessions: true)
        XCTAssertEqual(baseline.eligible, observed.eligible)
        XCTAssertGreaterThan(observed.correct, baseline.correct)
    }
}

extension CompleteTests {
    func testObservedCommandsRankByPaneDirectoryAndWorktree() {
        let pane = UUID()
        let other = UUID()
        let time = Date(timeIntervalSince1970: 0)
        var store = ObservedCommands()
        func record(_ command: String, _ pane: UUID, _ cwd: String, _ root: String, status: Int = 0) {
            store.record(.init(
                id: UUID(), pane: pane, command: command, cwd: cwd, worktree: root,
                completedAt: time, exitStatus: status, wasInterrupted: false
            ))
        }
        record("npm run test", pane, "/a/app", "/a", status: 1)
        record("npm run type", other, "/a/app", "/a")
        record("npm run test:unit", other, "/a/lib", "/a")
        record("npm run test:integration", pane, "/linked/app", "/linked")
        XCTAssertEqual(store.typed(prefix: "npm run t", pane: pane, cwd: "/a/app", worktree: "/a", now: time), "npm run test")
        XCTAssertEqual(store.typed(prefix: "npm run t", pane: other, cwd: "/a/app", worktree: "/a", now: time), "npm run type")
        XCTAssertEqual(store.typed(prefix: "npm run t", pane: pane, cwd: "/a/ui", worktree: "/a", now: time), "npm run type")
        XCTAssertNil(store.typed(prefix: "npm run t", pane: pane, cwd: "/unknown", worktree: nil, now: time))
        XCTAssertEqual(store.typed(prefix: "npm run t", pane: pane, cwd: "/a/app", worktree: "/a", now: time) {
            $0 != "npm run test"
        }, "npm run type")
    }

    func testObservedTransitionsNeedAnUntiedSuccessfulPairInOnePane() {
        let pane = UUID()
        let other = UUID()
        let time = Date(timeIntervalSince1970: 0)
        var store = ObservedCommands(capacity: 16)
        func record(_ command: String, paneID: UUID? = nil, cwd: String = "/a", status: Int? = 0, interrupted: Bool = false) {
            let observation = CommandObservation(
                id: UUID(), pane: paneID ?? pane, command: command, cwd: cwd, worktree: cwd,
                completedAt: time, exitStatus: status, wasInterrupted: interrupted
            )
            store.record(observation)
            store.record(observation)
        }
        let filtered = "swift test --filter ParserTests"
        for _ in 0..<2 {
            record("swift build")
            record("swift test", paneID: other, cwd: "/b")
            record(filtered)
        }
        XCTAssertEqual(store.following("swift build", cwd: "/a"), filtered)
        XCTAssertNil(store.following("swift build", cwd: "/b"))
        record("swift build", status: 1)
        record("swift test")
        record("swift build")
        store.breakAdjacency(in: pane)
        record("swift test")
        record("swift build")
        record("sleep 2", status: 130, interrupted: true)
        record("swift test")
        record("swift build")
        record("sleep 2", status: nil)
        record("swift test")
        XCTAssertEqual(store.following("swift build", cwd: "/a"), filtered)
        for _ in 0..<16 { record("pwd", paneID: other, cwd: "/b") }
        XCTAssertNil(store.following("swift build", cwd: "/a"))
        for command in [filtered, "swift test", filtered, "swift test"] {
            record("swift build")
            record(command)
        }
        XCTAssertNil(store.following("swift build", cwd: "/a"))
    }

    func testDebounceTrialRequiresACompletedShellWord() {
        XCTAssertTrue(CommandLineTokens.endsAtWordBoundary("git "))
        XCTAssertTrue(CommandLineTokens.endsAtWordBoundary("git commit -m 'one word' "))
        XCTAssertFalse(CommandLineTokens.endsAtWordBoundary("git commit -m 'open "))
        XCTAssertFalse(CommandLineTokens.endsAtWordBoundary("cd Some\\ "))
        XCTAssertFalse(CommandLineTokens.endsAtWordBoundary("git status | "))
        XCTAssertFalse(CommandLineTokens.endsAtWordBoundary("  "))
    }

    func testProjectArgumentsEscapeOnlyTheUnwrittenSuffix() {
        let path = ProjectArgument.parse("cd ../Sou")
        XCTAssertEqual(path?.kind, .directory(parent: "../"))
        XCTAssertEqual(path?.completion("cd ../Sou", names: ["Sources $(fixtures)"]), "cd ../Sources\\ \\$\\(fixtures\\)")
        XCTAssertNil(ProjectArgument.parse("cd 'Sou"))
        XCTAssertNil(ProjectArgument.parse("cd Sou\\"))
        XCTAssertNil(ProjectArgument.parse("cd Sou | cat"))
        for manager in ["npm", "pnpm", "yarn", "bun"] {
            let prefix = manager + " run te"
            let script = ProjectArgument.parse(prefix)
            XCTAssertEqual(script?.kind, .script)
            XCTAssertFalse(script?.containsArgument(in: prefix + "st:removed", names: ["test:unit"]) ?? true)
            XCTAssertEqual(script?.completion(prefix, names: ["test:unit"]), manager + " run test:unit")
        }
        XCTAssertEqual(ProjectArgument.parse("git switch fea")?.completion("git switch fea", names: ["feature/topic"]), "git switch feature/topic")
    }
}
