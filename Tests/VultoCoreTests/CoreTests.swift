import Foundation
import XCTest
@testable import VultoCore

final class CoreTests: XCTestCase {
    func testGhosttyConfigOrder() {
        let home = URL(fileURLWithPath: "/Users/lucas", isDirectory: true)
        let paths = VultoPaths.ghosttyConfigCandidates(home: home).map(\.path)
        XCTAssertEqual(
            paths,
            [
                "/Users/lucas/.config/ghostty/config",
                "/Users/lucas/.config/ghostty/config.ghostty",
                "/Users/lucas/Library/Application Support/com.mitchellh.ghostty/config",
                "/Users/lucas/Library/Application Support/com.mitchellh.ghostty/config.ghostty",
            ]
        )
    }

    func testSettingsRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = directory.appendingPathComponent("settings.json")
        var settings = VultoSettings()
        settings.aiAutocompleteEnabled = true
        try SettingsStore.save(settings, to: url)
        let loaded = SettingsStore.load(from: url)
        XCTAssertTrue(loaded.aiAutocompleteEnabled)
        XCTAssertTrue(loaded.appearanceFollowsGhostty)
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
        let legacy = Data(#"{"autocompleteEnabled":false}"#.utf8)
        var settings = try JSONDecoder().decode(VultoSettings.self, from: legacy)
        XCTAssertFalse(settings.autocompleteEnabled)
        XCTAssertTrue(settings.appearanceFollowsGhostty)
        XCTAssertTrue(settings.aiAutocompleteEnabled)
        let optedOut = Data(#"{"aiAutocompleteEnabled":false}"#.utf8)
        XCTAssertFalse(try JSONDecoder().decode(VultoSettings.self, from: optedOut).aiAutocompleteEnabled)
        XCTAssertNil(settings.openCodeExecutable)
        XCTAssertTrue(settings.modelUsageEnabled)
        XCTAssertTrue(settings.httpProviderPriority.isEmpty)
        XCTAssertEqual(settings.quickTerminalEdge, .top)
        settings.quickTerminalEdge = .right
        settings.openCodeExecutable = "~/.local/bin/opencode"
        let encoded = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(VultoSettings.self, from: encoded), settings)
    }

    func testConfiguredAgentPriorityAndToggleRoundTrip() throws {
        let first = AgentLaunchConfiguration(id: "one", name: "One", executable: "one", arguments: ["--acp"])
        let second = AgentLaunchConfiguration(id: "two", name: "Two", executable: "~/two")
        let settings = VultoSettings(customAgents: [first, second], agentPriority: ["absent", "two", "two", "opencode"], httpProviderPriority: ["groq", "openrouter"], modelUsageEnabled: false)
        let decoded = try JSONDecoder().decode(VultoSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.orderedAgents.map(\.id), ["two", "opencode", "one"])
        XCTAssertEqual(decoded.orderedAgents.last?.arguments, ["--acp"])
        XCTAssertFalse(decoded.modelUsageEnabled)
        XCTAssertEqual(decoded.httpProviderPriority, ["groq", "openrouter"])
    }

    func testOpenCodeLocatorOrder() {
        let home = URL(fileURLWithPath: "/Users/lucas", isDirectory: true)
        let existing = Set([
            "/opt/homebrew/bin/opencode",
            "/Users/lucas/.opencode/bin/opencode",
            "/Users/lucas/Library/Application Support/Vulto/agents/opencode-v1.19.6/opencode",
        ])
        let fromPath = OpenCodeLocator.locate(pathHit: "/opt/homebrew/bin/opencode", home: home) { existing.contains($0) }
        XCTAssertEqual(fromPath?.source, .path)
        let fromHome = OpenCodeLocator.locate(pathHit: nil, home: home) { existing.contains($0) }
        XCTAssertEqual(fromHome?.source, .userInstall)
        let vendoredOnly: Set<String> = [
            "/Users/lucas/Library/Application Support/Vulto/agents/opencode-v1.19.6/opencode",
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
