import Foundation
import XCTest
@testable import VultoCore

final class CoreTests: XCTestCase {
    func testGhosttyConfigOrder() {
        let home = URL(fileURLWithPath: "/Users/test", isDirectory: true)
        let paths = VultoPaths.ghosttyConfigCandidates(home: home).map(\.path)
        XCTAssertEqual(
            paths,
            [
                "/Users/test/.config/ghostty/config",
                "/Users/test/.config/ghostty/config.ghostty",
                "/Users/test/Library/Application Support/com.mitchellh.ghostty/config",
                "/Users/test/Library/Application Support/com.mitchellh.ghostty/config.ghostty",
            ]
        )
    }

    func testSettingsRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = directory.appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        var settings = VultoSettings()
        XCTAssertTrue(SettingsStore.load(from: url).aiAutocompleteEnabled)
        settings.aiAutocompleteEnabled = false
        try SettingsStore.save(settings, to: url)
        let loaded = SettingsStore.load(from: url)
        XCTAssertFalse(loaded.aiAutocompleteEnabled)
        XCTAssertTrue(loaded.autocompleteEnabled)
        XCTAssertTrue(loaded.appearanceFollowsGhostty)
    }

    func testInterruptedCommandsAreNotFailures() {
        for status in [129, 130, 131, 137, 143] {
            let result = CommandBlock.Result(exitStatus: status, output: "")
            XCTAssertTrue(result.wasInterrupted)
            XCTAssertFalse(result.isFailure)
        }
        for status in [1, 127, 134, 139] {
            XCTAssertTrue(CommandBlock.Result(exitStatus: status, output: "").isFailure)
        }
        XCTAssertFalse(CommandBlock.Result(exitStatus: 0, output: "").isFailure)
        XCTAssertFalse(CommandBlock.Result(exitStatus: nil, output: "").isFailure)
    }

    func testCommandBlockOutputSkipsPromptAndKeepsRenderedText() {
        let before = "previous output\nrepo % \n"
        let after = "previous output\nrepo % echo done\ndone\n"
        let output = CommandBlock.output(after: before, through: after, command: "echo done")
        XCTAssertEqual(output, "done")
        let block = CommandBlock(command: "echo done", cwd: "/repo", result: .init(exitStatus: 0, output: output))
        XCTAssertEqual(block.result?.exitStatus, 0)
    }

    func testPartialSettingsAndOpenCodeOverrideRoundTrip() throws {
        let legacy = Data(#"{"autocompleteEnabled":false,"modelUsageEnabled":true}"#.utf8)
        var settings = try JSONDecoder().decode(VultoSettings.self, from: legacy)
        XCTAssertFalse(settings.autocompleteEnabled)
        XCTAssertTrue(settings.appearanceFollowsGhostty)
        XCTAssertTrue(settings.aiAutocompleteEnabled)
        let optedOut = Data(#"{"aiAutocompleteEnabled":false}"#.utf8)
        XCTAssertFalse(try JSONDecoder().decode(VultoSettings.self, from: optedOut).aiAutocompleteEnabled)
        XCTAssertNil(settings.openCodeExecutable)
        XCTAssertTrue(settings.httpProviderPriority.isEmpty)
        XCTAssertEqual(settings.quickTerminalEdge, .top)
        settings.quickTerminalEdge = .right
        settings.openCodeExecutable = "~/.local/bin/opencode"
        let encoded = try JSONEncoder().encode(settings)
        let values = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(values["modelUsageEnabled"])
        XCTAssertEqual(try JSONDecoder().decode(VultoSettings.self, from: encoded), settings)
    }

    func testConfiguredAgentAndProviderPrioritiesRoundTrip() throws {
        let first = AgentLaunchConfiguration(id: "one", name: "One", executable: "one", arguments: ["--acp"])
        let second = AgentLaunchConfiguration(id: "two", name: "Two", executable: "~/two")
        let settings = VultoSettings(customAgents: [first, second], agentPriority: ["absent", "two", "two", "opencode"], httpProviderPriority: ["groq", "openrouter"])
        let decoded = try JSONDecoder().decode(VultoSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.orderedAgents.map(\.id), ["two", "opencode", "one"])
        XCTAssertEqual(decoded.orderedAgents.last?.arguments, ["--acp"])
        XCTAssertEqual(decoded.httpProviderPriority, ["groq", "openrouter"])
    }

    func testOpenCodeLocatorOrder() {
        let home = URL(fileURLWithPath: "/Users/test", isDirectory: true)
        let existing = Set([
            "/opt/homebrew/bin/opencode",
            "/Users/test/.opencode/bin/opencode",
            "/Users/test/Library/Application Support/Vulto/agents/opencode-v1.19.6/opencode",
        ])
        let fromPath = OpenCodeLocator.locate(pathHit: "/opt/homebrew/bin/opencode", home: home) { existing.contains($0) }
        XCTAssertEqual(fromPath?.source, .path)
        let fromHome = OpenCodeLocator.locate(pathHit: nil, home: home) { existing.contains($0) }
        XCTAssertEqual(fromHome?.source, .userInstall)
        let vendoredOnly: Set<String> = [
            "/Users/test/Library/Application Support/Vulto/agents/opencode-v1.19.6/opencode",
        ]
        let fromSupport = OpenCodeLocator.locate(pathHit: nil, home: home) { vendoredOnly.contains($0) }
        XCTAssertEqual(fromSupport?.source, .applicationSupport)
        XCTAssertNil(OpenCodeLocator.locate(pathHit: nil, home: home) { _ in false })
    }

    func testApplicationSupportPrefersVultoAndReusesLegacyData() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: home) }
        let legacy = home.appendingPathComponent("Library/Application Support/Raio", isDirectory: true)
        let current = home.appendingPathComponent("Library/Application Support/Vulto", isDirectory: true)

        XCTAssertEqual(VultoPaths.applicationSupport(home: home), current)
        try files.createDirectory(at: legacy, withIntermediateDirectories: true)
        XCTAssertEqual(VultoPaths.applicationSupport(home: home), legacy)
        try files.createDirectory(at: current, withIntermediateDirectories: true)
        XCTAssertEqual(VultoPaths.applicationSupport(home: home), current)
    }

    func testPinnedChecksumIs64Hex() {
        XCTAssertEqual(PinnedBinary.openCodeDarwinArm64SHA256.count, 64)
        XCTAssertTrue(PinnedBinary.openCodeDarwinArm64SHA256.allSatisfy(\.isHexDigit))
        XCTAssertEqual(PinnedBinary.openCodeVersion, "v1.19.6")
    }
}

extension CoreTests {
    func testDiscoverPackageScriptsChoosesTheOwningWorkspaceAndManager() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let workspace = root.appendingPathComponent("workspace")
        let owning = workspace.appendingPathComponent("packages/ui")
        let nested = owning.appendingPathComponent("src")
        try files.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try Data(#"{"scripts":{"outer":"exit 1"}}"#.utf8).write(to: root.appendingPathComponent("package.json"))
        XCTAssertEqual(PackageScripts.discover(from: nested.path, worktree: workspace.path), .failure(.notFound))

        let outer = workspace.appendingPathComponent("package.json")
        let manifest = owning.appendingPathComponent("package.json")
        try Data(#"{"packageManager":"pnpm@10","scripts":{"test":"echo parent"}}"#.utf8).write(to: outer)
        XCTAssertEqual(try PackageScripts.discover(from: nested.path, worktree: workspace.path).get().directory,
                       workspace.resolvingSymlinksInPath().path)
        try Data(#"{"scripts":{"test":"touch sentinel","Sam's task":"echo child","-option":"true","bad\tname":"true","null":null}}"#.utf8).write(to: manifest)
        let inherited = try PackageScripts.discover(from: nested.path, worktree: workspace.path).get()
        XCTAssertEqual(inherited.directory, owning.resolvingSymlinksInPath().path)
        XCTAssertEqual(inherited.scripts, ["Sam's task", "test"])
        XCTAssertEqual(inherited.managers, [.pnpm])
        XCTAssertFalse(files.fileExists(atPath: owning.appendingPathComponent("sentinel").path))
    }

    func testDiscoverPackageScriptsReportsManagerConflictAndNearestManifestErrors() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let nested = root.appendingPathComponent("child")
        try files.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try Data(#"{"scripts":{"outer":"true"}}"#.utf8).write(to: root.appendingPathComponent("package.json"))
        let manifest = nested.appendingPathComponent("package.json")
        try Data(#"{"scripts":{"inner":"true"}}"#.utf8).write(to: manifest)
        XCTAssertEqual(try PackageScripts.discover(from: nested.path, worktree: root.path).get().managers, [.npm])
        for name in ["yarn.lock", "bun.lock", "bun.lockb"] { try Data().write(to: nested.appendingPathComponent(name)) }
        XCTAssertEqual(try PackageScripts.discover(from: nested.path, worktree: root.path).get().managers, [.yarn, .bun])
        try Data(#"{"packageManager":"pnpm@10","scripts":{"inner":"true"}}"#.utf8).write(to: manifest)
        XCTAssertEqual(try PackageScripts.discover(from: nested.path, worktree: root.path).get().managers, [.pnpm])
        try Data(#"{"packageManager":"other@1","scripts":{"inner":"true"}}"#.utf8).write(to: manifest)
        XCTAssertEqual(PackageScripts.discover(from: nested.path, worktree: root.path), .failure(.unsupportedManager))
        try Data(#"{"scripts":{}}"#.utf8).write(to: manifest)
        XCTAssertEqual(try PackageScripts.discover(from: nested.path, worktree: root.path).get().scripts, [])
        try Data("[invalid".utf8).write(to: manifest)
        XCTAssertEqual(PackageScripts.discover(from: nested.path, worktree: root.path), .failure(.malformed))
        try Data(repeating: 32, count: 1_048_577).write(to: manifest)
        XCTAssertEqual(PackageScripts.discover(from: nested.path, worktree: root.path), .failure(.oversized))
    }

    func testPackageScriptsUsesNearestManifestAndReadsItsReplacement() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let nested = root.appendingPathComponent("packages/ui")
        try files.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let outer = root.appendingPathComponent("package.json")
        let inner = nested.appendingPathComponent("package.json")
        try Data(#"{"scripts":{"test":"echo root","build":"echo build"}}"#.utf8).write(to: outer)
        XCTAssertEqual(PackageScripts.nearest(to: nested.path), ["build", "test"])
        try Data(#"{"scripts":{"test:ui":"echo ui"}}"#.utf8).write(to: inner, options: .atomic)
        XCTAssertEqual(PackageScripts.nearest(to: nested.path), ["test:ui"])
        try Data(#"{"scripts":{"test:browser":"echo browser"}}"#.utf8).write(to: inner, options: .atomic)
        XCTAssertEqual(PackageScripts.nearest(to: nested.path), ["test:browser"])
        try Data("broken".utf8).write(to: inner)
        XCTAssertNil(PackageScripts.nearest(to: nested.path))
    }
}
