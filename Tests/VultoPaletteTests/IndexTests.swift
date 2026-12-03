import Foundation
import XCTest
@testable import VultoPalette

final class IndexTests: XCTestCase {
    func testVisibleLocalServerLinksKeepScreenOrderAndEndpointDetails() {
        let screen = """
        Server at (http://127.0.0.1:5173/a(b)), or <https://[::1]:8443/docs?q=a%20b#start>.
        http://LOCALHOST:80/ http://localhost
        http://127.0.0.1:5173/other;path
        http://127.0.0.1:5173/other;path
        """
        XCTAssertEqual(LocalServerLinks.extract(from: screen).map(\.absoluteString), [
            "http://127.0.0.1:5173/a(b)", "https://[::1]:8443/docs?q=a%20b#start",
            "http://LOCALHOST:80/", "http://127.0.0.1:5173/other;path",
        ])
        XCTAssertEqual(LocalServerLinks.extract(from: #"Open "http://localhost/O'Neil;""#).first?.path, "/O'Neil;")
    }

    func testRejectsMalformedAndNonLoopbackLinks() {
        let screen = """
        http://localhost.example.org/ http://localhost@remote.example/ http://localhoſt/
        https://user:pass@localhost/ ftp://127.0.0.1:5000/
        http://0.0.0.0:8080/ http://[::]:8080/ http://127.0.0.2
        http://localhost:0/ http://localhost:65536/ http://localhost:999999999999999999999/
        http://localhost:/ http://localhost:/path http://localhost:%3830/ http://localhost/%gg
        http://localhost\u{0001}evil/path http://localhost\\evil.example http://
        localhost:3000 https://example.com/http://localhost:3000
        """
        XCTAssertTrue(LocalServerLinks.extract(from: screen).isEmpty)
        XCTAssertEqual(LocalServerLinks.extract(from: "http://\nlocalhost:8080").count, 0)
    }

    func testCurrentBranchFollowsTheWorkingCheckout() throws {
        guard let git = PaletteIndex.findGit() else { throw XCTSkip("Git is required for this fixture.") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = directory.appendingPathComponent("repo")
        let nested = root.appendingPathComponent("nested")
        let linked = directory.appendingPathComponent("linked")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let index = PaletteIndex(support: directory, git: git)
        try runGit(git, cwd: root, arguments: ["init", "-q", "-b", "feature/start"])
        XCTAssertEqual(index.currentBranch(cwd: nested.path), .named("feature/start"))
        try runGit(git, cwd: root, arguments: [
            "-c", "user.name=Vulto", "-c", "user.email=qa@example.com", "-c", "commit.gpgsign=false",
            "commit", "--allow-empty", "-qm", "fixture",
        ])
        XCTAssertEqual(index.currentBranch(cwd: nested.path), .named("feature/start"))
        let created = try index.createWorktree(cwd: nested.path, branch: "qa/parallel")
        XCTAssertEqual(index.currentBranch(cwd: created), .named("qa/parallel"))
        XCTAssertEqual(index.currentBranch(cwd: root.path), .named("feature/start"))
        XCTAssertThrowsError(try index.createWorktree(cwd: root.path, branch: "qa/parallel"))
        XCTAssertThrowsError(try index.createWorktree(cwd: root.path, branch: "../outside"))
        XCTAssertThrowsError(try index.createWorktree(cwd: directory.path, branch: "outside"))
        try runGit(git, cwd: root, arguments: ["worktree", "add", "-qb", "linked-branch", linked.path])
        XCTAssertEqual(index.currentBranch(cwd: linked.path), .named("linked-branch"))
        try runGit(git, cwd: root, arguments: ["checkout", "-q", "--detach"])
        XCTAssertEqual(index.currentBranch(cwd: nested.path), .detached)
        XCTAssertEqual(index.currentBranch(cwd: directory.path), .notRepository)
        XCTAssertEqual(PaletteIndex(support: directory, git: nil).currentBranch(cwd: directory.path), .unavailable)
    }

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

        try runGit(git, cwd: root, arguments: ["tag", "qa"])
        XCTAssertTrue(try index.localBranches(cwd: nested.path, bounded: true).contains("qa"))
        try runGit(git, cwd: root, arguments: ["branch", "-D", "qa"])
        XCTAssertFalse(try index.localBranches(cwd: nested.path, bounded: true).contains("qa"))
    }

    func testBoundedGitWaitIncludesChildExitAfterPipesClose() throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: script) }
        try "#!/bin/sh\nexec >&- 2>&-; exec /bin/sleep 5\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let start = ContinuousClock.now
        XCTAssertThrowsError(try GitProcess.run(
            script, cwd: "/", arguments: [], limits: .init(timeout: .milliseconds(50))
        )) { XCTAssertEqual(($0 as? POSIXError)?.code, .ETIMEDOUT) }
        XCTAssertLessThan(start.duration(to: .now), .seconds(2))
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
