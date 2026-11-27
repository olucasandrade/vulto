import Foundation
import VultoCore

public struct ProviderPlanUsage: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let plan: String?
    public let durationMinutes: Int?
    public let remainingPercent: Double

    public init(id: String, name: String, plan: String?, durationMinutes: Int?, remainingPercent: Double) {
        self.id = id
        self.name = name
        self.plan = plan
        self.durationMinutes = durationMinutes
        self.remainingPercent = remainingPercent
    }
}

public struct ModelTokenUsage: Equatable, Sendable {
    public let input: Int
    public let output: Int

    public init(input: Int, output: Int) {
        self.input = input
        self.output = output
    }
}

public struct ModelUsage: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public private(set) var requests = 0
    public private(set) var requestsWithTokenCounts = 0
    public private(set) var inputTokens = 0
    public private(set) var outputTokens = 0

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    fileprivate mutating func record(tokens: ModelTokenUsage?) {
        requests += 1
        if let tokens {
            requestsWithTokenCounts += 1
            inputTokens += min(max(0, tokens.input), Int.max - inputTokens)
            outputTokens += min(max(0, tokens.output), Int.max - outputTokens)
        }
    }
}

public final class ModelUsageStore: Sendable {
    private let url: URL
    private let lock = NSLock()

    public init(url: URL) { self.url = url }

    public func snapshot() throws -> [ModelUsage] {
        try lock.withLock {
            try load().values.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        }
    }

    public func record(id: String, name: String, tokens: ModelTokenUsage? = nil) throws {
        try lock.withLock {
            var models = try load()
            var entry = models[id] ?? ModelUsage(id: id, name: name)
            entry.name = name
            entry.record(tokens: tokens)
            models[id] = entry
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(models).write(to: url, options: .atomic)
        }
    }

    public func reset() throws {
        try lock.withLock {
            do { try FileManager.default.removeItem(at: url) }
            catch let error as CocoaError where error.code == .fileNoSuchFile {}
        }
    }

    private func load() throws -> [String: ModelUsage] {
        do { return try JSONDecoder().decode([String: ModelUsage].self, from: Data(contentsOf: url)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [:] }
    }
}
