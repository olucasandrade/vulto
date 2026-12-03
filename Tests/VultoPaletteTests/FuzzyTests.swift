import XCTest
@testable import VultoPalette

final class FuzzyTests: XCTestCase {
    func testHistoryRanksAndGroupsByTheBestOccurrence() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let entries: [PaletteHistory.Entry] = [
            .init(command: "auth", cwd: nil, worktree: nil, timestamp: nil, exitStatus: nil),
            .init(command: "auth login", cwd: "/other", worktree: "/other", timestamp: now, exitStatus: 0),
            .init(command: "auth login", cwd: "/repo/app", worktree: "/repo", timestamp: now.addingTimeInterval(-1), exitStatus: 3),
            .init(command: "git auth", cwd: "/repo/lib", worktree: "/repo", timestamp: now, exitStatus: 0),
            .init(command: "cat authors", cwd: nil, worktree: nil, timestamp: nil, exitStatus: nil, fileOrder: -2),
            .init(command: "cat authorz", cwd: nil, worktree: nil, timestamp: nil, exitStatus: nil, fileOrder: -1),
            .init(command: "ls", cwd: "/repo/app", worktree: "/repo", timestamp: now, exitStatus: 0),
        ]
        let matches = PaletteHistory.search(entries, query: "AUTH", cwd: "/repo/app", worktree: "/repo")
        XCTAssertEqual(matches.map(\.command), ["auth", "auth login", "git auth", "cat authorz", "cat authors"])
        XCTAssertEqual(matches[1].cwd, "/repo/app")
        XCTAssertEqual(matches[1].exitStatus, 3)
        XCTAssertEqual(PaletteHistory.search(entries, query: "", cwd: "/repo/app", worktree: "/repo").prefix(3).map(\.command),
                       ["ls", "auth login", "git auth"])
    }

    func testHistoryCapsAfterGrouping() {
        let entries = (0..<150).flatMap { number in
            Array(repeating: PaletteHistory.Entry(command: "cmd \(number)", cwd: nil, worktree: nil,
                                                 timestamp: nil, exitStatus: nil), count: 3)
        }
        let results = PaletteHistory.search(entries, query: "cmd", cwd: "/", worktree: nil)
        XCTAssertEqual(results.count, 100)
        XCTAssertEqual(Set(results.map(\.command)).count, 100)
    }

    func testEmptyQueryMatches() {
        let match = FuzzyMatcher.score(query: "", candidate: "src/App.swift")
        XCTAssertEqual(match?.score, 0)
    }

    func testMissReturnsNil() {
        XCTAssertNil(FuzzyMatcher.score(query: "zzz", candidate: "src/App.swift"))
    }

    func testConsecutiveBeatsSparse() throws {
        let tight = FuzzyMatcher.score(query: "app", candidate: "AppDelegate.swift")
        let sparse = FuzzyMatcher.score(query: "app", candidate: "a_p_p_other.swift")
        let tightScore = try tightXCT(tight)
        let sparseScore = try tightXCT(sparse)
        XCTAssertGreaterThan(tightScore, sparseScore)
    }

    func testRankIsStable() {
        let ranked = FuzzyMatcher.rank(query: "vul", candidates: ["vulto", "zebra", "crate"], limit: 10)
        XCTAssertEqual(ranked.map(\.candidate), ["vulto"])
    }

    func testPaletteSearchKinds() {
        let items = [
            PaletteItem(id: "1", title: "README.md", subtitle: "file", kind: .file, payload: "README.md"),
            PaletteItem(id: "2", title: "main", subtitle: "branch", kind: .branch, payload: "main"),
            PaletteItem(id: "3", title: "Toggle panel", subtitle: "action", kind: .action, payload: "panel"),
        ]
        let search = PaletteSearch(limit: 10)
        let hits = search.search(query: "read", items: items)
        XCTAssertEqual(hits.map(\.id), ["1"])
    }

    private func tightXCT(_ match: FuzzyMatch?) throws -> Int {
        try XCTUnwrap(match).score
    }
}
