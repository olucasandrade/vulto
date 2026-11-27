import Foundation
import VultoCore

public enum ModelBackendKind: String, Codable, Sendable {
    case acp
    case http
    case codexAppServer
}

public struct ModelDescriptor: Equatable, Sendable, Identifiable {
    public var id: String
    public var displayName: String
    public var backend: ModelBackendKind
    public var agentID: String?
    public var presetID: String?
    public var badge: ModelBadge
    public var fallbackIDs: [String]
    public var requestModelID: String?

    public var wireModelID: String { requestModelID ?? id }

    public init(
        id: String,
        displayName: String,
        backend: ModelBackendKind,
        agentID: String? = nil,
        presetID: String? = nil,
        badge: ModelBadge,
        fallbackIDs: [String] = [],
        requestModelID: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.backend = backend
        self.agentID = agentID
        self.presetID = presetID
        self.badge = badge
        self.fallbackIDs = fallbackIDs
        self.requestModelID = requestModelID
    }
}

public protocol ModelPreferenceStore: Sendable {
    func lastModelID(projectDirectory: String) -> String?
    func setLastModelID(_ id: String?, projectDirectory: String)
}

public final class MemoryModelPreferenceStore: ModelPreferenceStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    public init() {}

    public func lastModelID(projectDirectory: String) -> String? {
        lock.lock()
        let value = values[projectDirectory]
        lock.unlock()
        return value
    }

    public func setLastModelID(_ id: String?, projectDirectory: String) {
        lock.lock()
        values[projectDirectory] = id
        lock.unlock()
    }
}

public final class FileModelPreferenceStore: ModelPreferenceStore, @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()

    public init(url: URL) {
        self.url = url
    }

    public func lastModelID(projectDirectory: String) -> String? {
        lock.withLock { load()[projectDirectory] }
    }

    public func setLastModelID(_ id: String?, projectDirectory: String) {
        lock.withLock {
            var settings = load()
            settings[projectDirectory] = id
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(settings).write(to: url, options: [.atomic])
            } catch {
                VultoLog.error("Could not save model preferences", category: "agent")
            }
        }
    }

    public func reset() throws {
        try lock.withLock {
            do { try FileManager.default.removeItem(at: url) }
            catch let error as CocoaError where error.code == .fileNoSuchFile {}
        }
    }

    private func load() -> [String: String] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }
}

public struct ModelRegistry: Sendable {
    public var models: [ModelDescriptor]
    public var preferences: any ModelPreferenceStore

    public init(models: [ModelDescriptor], preferences: any ModelPreferenceStore = MemoryModelPreferenceStore()) {
        self.models = models
        self.preferences = preferences
    }

    public static func scaffoldDefaults() -> ModelRegistry {
        ModelRegistry(models: [
            ModelDescriptor(
                id: "opencode/big-pickle",
                displayName: "Big Pickle",
                backend: .acp,
                agentID: "opencode",
                badge: .free,
                fallbackIDs: ["opencode/deepseek-v4.1-flash-free"]
            ),
            ModelDescriptor(
                id: "opencode/deepseek-v4.1-flash-free",
                displayName: "DeepSeek V4.1 Flash Free",
                backend: .acp,
                agentID: "opencode",
                badge: .free,
                fallbackIDs: ["opencode/big-pickle"]
            ),
        ])
    }

    public func model(id: String) -> ModelDescriptor? {
        models.first { $0.id == id }
    }

    public func rememberedOrDefault(projectDirectory: String, defaultID: String) -> String {
        if let remembered = preferences.lastModelID(projectDirectory: projectDirectory), model(id: remembered) != nil {
            return remembered
        }
        return defaultID
    }

    public func remember(_ id: String, projectDirectory: String) {
        preferences.setLastModelID(id, projectDirectory: projectDirectory)
    }

    /// Walks `fallbackIDs` after a 429 or a 5xx. Other statuses do not fall over.
    public func fallback(after modelID: String, status: Int?) -> String? {
        guard status == 429 || (status ?? 0) >= 500 else {
            return nil
        }
        guard let current = model(id: modelID) else {
            return nil
        }
        return current.fallbackIDs.first { model(id: $0) != nil }
    }
}
