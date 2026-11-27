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
