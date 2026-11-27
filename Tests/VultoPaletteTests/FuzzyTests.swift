import XCTest
@testable import VultoPalette

final class FuzzyTests: XCTestCase {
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
