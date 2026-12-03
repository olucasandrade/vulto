import Foundation

public enum Vulto {
    public static let version = "0.0.1"
    public static let bundleIdentifier = "sh.vulto.app"
    public static let productName = "vulto"
    public static let displayName = "Vulto"
}

public struct AgentLaunchConfiguration: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var executable: String
    public var arguments: [String]

    public init(id: String = UUID().uuidString, name: String, executable: String, arguments: [String] = []) {
        self.id = id
        self.name = name
        self.executable = executable
        self.arguments = arguments
    }

    public static let openCodeID = "opencode"

    public static func prioritized(_ custom: [Self], order: [String]) -> [Self] {
        let agents = custom.filter { $0.id != openCodeID } + [
            Self(id: openCodeID, name: "OpenCode", executable: "opencode"),
        ]
        var seen: Set<String> = []
        return (order.compactMap { id in agents.first { $0.id == id } } + agents).filter {
            seen.insert($0.id).inserted
        }
    }
}

public enum QuickTerminalEdge: String, Codable, CaseIterable, Sendable {
    case top, bottom, left, right
}

public struct VultoSettings: Codable, Equatable, Sendable {
    public var appearanceFollowsGhostty: Bool
    public var agentPanelVisible: Bool
    public var autocompleteEnabled: Bool
    public var aiAutocompleteEnabled: Bool
    public var customHTTPBaseURL: URL?
    public var customHTTPModel: String?
    public var openCodeExecutable: String?
    public var customAgents: [AgentLaunchConfiguration]
    public var agentPriority: [String]
    public var httpProviderPriority: [String]
    public var quickTerminalEdge: QuickTerminalEdge
    public var showCommandActivity: Bool

    public var orderedAgents: [AgentLaunchConfiguration] {
        AgentLaunchConfiguration.prioritized(customAgents, order: agentPriority)
    }

    public init(
        appearanceFollowsGhostty: Bool = true,
        agentPanelVisible: Bool = false,
        autocompleteEnabled: Bool = true,
        aiAutocompleteEnabled: Bool = true,
        customHTTPBaseURL: URL? = nil,
        customHTTPModel: String? = nil,
        openCodeExecutable: String? = nil,
        customAgents: [AgentLaunchConfiguration] = [],
        agentPriority: [String] = [],
        httpProviderPriority: [String] = [],
        quickTerminalEdge: QuickTerminalEdge = .top,
        showCommandActivity: Bool = true
    ) {
        self.appearanceFollowsGhostty = appearanceFollowsGhostty
        self.agentPanelVisible = agentPanelVisible
        self.autocompleteEnabled = autocompleteEnabled
        self.aiAutocompleteEnabled = aiAutocompleteEnabled
        self.customHTTPBaseURL = customHTTPBaseURL
        self.customHTTPModel = customHTTPModel
        self.openCodeExecutable = openCodeExecutable
        self.customAgents = customAgents
        self.agentPriority = agentPriority
        self.httpProviderPriority = httpProviderPriority
        self.quickTerminalEdge = quickTerminalEdge
        self.showCommandActivity = showCommandActivity
    }

    private enum CodingKeys: String, CodingKey {
        case appearanceFollowsGhostty, agentPanelVisible, autocompleteEnabled, aiAutocompleteEnabled
        case customHTTPBaseURL, customHTTPModel, openCodeExecutable
        case customAgents, agentPriority, httpProviderPriority, quickTerminalEdge, showCommandActivity
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            appearanceFollowsGhostty: try values.decodeIfPresent(Bool.self, forKey: .appearanceFollowsGhostty) ?? true,
            agentPanelVisible: try values.decodeIfPresent(Bool.self, forKey: .agentPanelVisible) ?? false,
            autocompleteEnabled: try values.decodeIfPresent(Bool.self, forKey: .autocompleteEnabled) ?? true,
            aiAutocompleteEnabled: try values.decodeIfPresent(Bool.self, forKey: .aiAutocompleteEnabled) ?? true,
            customHTTPBaseURL: try values.decodeIfPresent(URL.self, forKey: .customHTTPBaseURL),
            customHTTPModel: try values.decodeIfPresent(String.self, forKey: .customHTTPModel),
            openCodeExecutable: try values.decodeIfPresent(String.self, forKey: .openCodeExecutable),
            customAgents: try values.decodeIfPresent([AgentLaunchConfiguration].self, forKey: .customAgents) ?? [],
            agentPriority: try values.decodeIfPresent([String].self, forKey: .agentPriority) ?? [],
            httpProviderPriority: try values.decodeIfPresent([String].self, forKey: .httpProviderPriority) ?? [],
            quickTerminalEdge: (try? values.decode(QuickTerminalEdge.self, forKey: .quickTerminalEdge)) ?? .top,
            showCommandActivity: try values.decodeIfPresent(Bool.self, forKey: .showCommandActivity) ?? true
        )
    }
}

public enum VultoPaths {
    /// Files Ghostty itself loads, in the order documented at
    /// https://ghostty.org/docs/config (XDG first, then the macOS Application
    /// Support files, which are loaded afterwards and therefore win).
    /// The current filename is `config.ghostty`. `config` is the pre-1.2.3 name
    /// and is still read. Do not hard-load only `~/.config/ghostty/config`.
    public static func ghosttyConfigCandidates(home: URL, xdgConfigHome: URL? = nil) -> [URL] {
        let xdgRoot = xdgConfigHome ?? home.appendingPathComponent(".config", isDirectory: true)
        let xdg = xdgRoot.appendingPathComponent("ghostty", isDirectory: true)
        let mac = home.appendingPathComponent(
            "Library/Application Support/com.mitchellh.ghostty",
            isDirectory: true
        )
        return [
            xdg.appendingPathComponent("config"),
            xdg.appendingPathComponent("config.ghostty"),
            mac.appendingPathComponent("config"),
            mac.appendingPathComponent("config.ghostty"),
        ]
    }

    public static func applicationSupport(home: URL) -> URL {
        let support = home.appendingPathComponent("Library/Application Support", isDirectory: true)
        let current = support.appendingPathComponent("Vulto", isDirectory: true)
        let legacy = support.appendingPathComponent("Raio", isDirectory: true)
        var isDirectory: ObjCBool = false
        if !FileManager.default.fileExists(atPath: current.path),
           FileManager.default.fileExists(atPath: legacy.path, isDirectory: &isDirectory),
           isDirectory.boolValue
        {
            return legacy
        }
        return current
    }

    public static func agentsDirectory(home: URL) -> URL {
        applicationSupport(home: home).appendingPathComponent("agents", isDirectory: true)
    }

    public static func settingsFile(home: URL) -> URL {
        applicationSupport(home: home).appendingPathComponent("settings.json")
    }

    public static func modelPreferencesFile(home: URL) -> URL {
        applicationSupport(home: home).appendingPathComponent("model-preferences.json")
    }
}

public enum SettingsStore {
    public static func load(from url: URL) -> VultoSettings {
        guard let data = try? Data(contentsOf: url) else {
            return VultoSettings()
        }
        return (try? JSONDecoder().decode(VultoSettings.self, from: data)) ?? VultoSettings()
    }

    public static func save(_ settings: VultoSettings, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(settings)
        try data.write(to: url, options: [.atomic])
    }
}
