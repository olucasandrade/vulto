import Foundation
import XCTest
@testable import RaioComplete

final class CompleteTests: XCTestCase {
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
}
