import Foundation
import XCTest
@testable import VultoPalette

final class IndexTests: XCTestCase {
    func testRepositoryFromNestedDirectoryRanksReadmeAndIgnoresFiles() throws {
        guard let git = PaletteIndex.findGit() else { throw XCTSkip("Git is required for this fixture.") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = directory.appendingPathComponent("workspace")
        let nested = root.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        try runGit(git, cwd: root, arguments: ["init", "-q"])
        try "ignored.log\n".write(to: root.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        for file in ["README.md", "report.txt", "ignored.log", "sub/tracked file.txt"] {
            try file.write(to: root.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        try runGit(git, cwd: root, arguments: ["add", "."])
        try runGit(git, cwd: root, arguments: ["-c", "user.name=Vulto", "-c", "user.email=qa@example.com", "-c", "commit.gpgsign=false", "commit", "-qm", "fixture"])
        try runGit(git, cwd: root, arguments: ["branch", "qa"])
        let index = PaletteIndex(support: directory.appendingPathComponent("support"), git: git)
        index.recordDirectory(nested.path)
        let snapshot = index.load(cwd: nested.path, actions: [])
        let discovered = URL(fileURLWithPath: try XCTUnwrap(snapshot.repositoryRoot), isDirectory: true)
        XCTAssertEqual(discovered.resolvingSymlinksInPath().pathComponents, root.resolvingSymlinksInPath().pathComponents)
        XCTAssertTrue(snapshot.items.contains { $0.kind == .branch && $0.payload == "qa" })
        XCTAssertTrue(snapshot.items.contains { $0.kind == .file && $0.payload == "sub/tracked file.txt" })
        XCTAssertFalse(snapshot.items.contains { $0.payload == "ignored.log" })
        XCTAssertEqual(PaletteSearch().search(query: "read", items: snapshot.items).first?.title, "README.md")
        XCTAssertEqual(PaletteSearch().search(query: "", items: snapshot.items).first?.payload, nested.path)
        let folderSnapshot = index.load(cwd: nested.path, actions: [], includeFiles: false)
        XCTAssertFalse(folderSnapshot.items.contains { $0.kind == .file })
        XCTAssertTrue(folderSnapshot.items.contains { $0.kind == .branch && $0.payload == "qa" })
        XCTAssertEqual(folderSnapshot.items.first { $0.kind == .directory }?.payload, nested.path)
        XCTAssertNoThrow(try index.cleanForCheckout(cwd: nested.path))
        try "changed".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try index.cleanForCheckout(cwd: nested.path)) { error in
            guard case .dirty(let status) = error as? PaletteIndexError else {
                XCTFail("Expected a dirty tree, got \(error)")
                return
            }
            XCTAssertTrue(status.contains("README.md"))
        }
        try "never share this".write(to: root.appendingPathComponent(".env.local"), atomically: true, encoding: .utf8)
        try runGit(git, cwd: root, arguments: ["add", "README.md", ".env.local"])
        let staged = try index.stagedDiff(cwd: nested.path)
        XCTAssertTrue(staged.contains("README.md"))
        XCTAssertFalse(staged.contains("never share this"))
        XCTAssertEqual(try index.stagedNames(cwd: nested.path), ["README.md"])
    }

    func testFilesystemFallbackHonorsIgnoreRules() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for child in [".git", "sub", "node_modules"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(child), withIntermediateDirectories: true)
        }
        try "*.log\n!keep.log\nnode_modules/\n".write(to: root.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        for name in ["skip.log", "keep.log", "sub/note.txt", "node_modules/package.json"] {
            try name.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let index = PaletteIndex(support: root.appendingPathComponent("support"), git: nil)
        let files = index.load(cwd: root.appendingPathComponent("sub").path, actions: []).items.map(\.payload)
        XCTAssertTrue(files.contains("keep.log"))
        XCTAssertTrue(files.contains("sub/note.txt"))
        XCTAssertFalse(files.contains("skip.log"))
        XCTAssertFalse(files.contains("node_modules/package.json"))
    }

    func testQuoteAndRelativePath() {
        XCTAssertEqual(PaletteIndex.relativePath("README.md", root: "/tmp/project", cwd: "/tmp/project/src"), "../README.md")
        XCTAssertEqual(PaletteIndex.relativePath("-file", root: "/tmp/project", cwd: "/tmp/project"), "./-file")
        XCTAssertEqual(PaletteIndex.quote("sub/O'Neil.swift"), "'sub/O'\\''Neil.swift'")
    }

    private func runGit(_ git: URL, cwd: URL, arguments: [String]) throws {
        let result = try GitProcess.run(git, cwd: cwd.path, arguments: arguments)
        XCTAssertTrue(result.succeeded, result.errors)
    }
}
