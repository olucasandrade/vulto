import Foundation

/// A reduced, JSON-serialisable view of a Fig completion spec.
/// Fig's upstream specs are TypeScript (`withfig/autocomplete`, MIT) compiled to
/// JavaScript. Raio does not execute that TypeScript. M4 converts the parts we
/// need (name, subcommands, options) into this JSON shape at build time.
/// Dynamic Fig generators stay out of the hot path; see docs/AUTOCOMPLETE.md.
public struct CompletionNode: Codable, Equatable, Sendable {
    public var name: String
    public var description: String
    public var insert: String
    public var children: [CompletionNode]

    public init(name: String, description: String = "", insert: String? = nil, children: [CompletionNode] = []) {
        self.name = name
        self.description = description
        self.insert = insert ?? name
        self.children = children
    }
}

public struct CompletionSpec: Codable, Equatable, Sendable {
    public var name: String
    public var description: String
    public var subcommands: [CompletionNode]
    public var options: [CompletionNode]

    public init(
        name: String,
        description: String = "",
        subcommands: [CompletionNode] = [],
        options: [CompletionNode] = []
    ) {
        self.name = name
        self.description = description
        self.subcommands = subcommands
        self.options = options
    }
}

public protocol CompletionSpecStore: Sendable {
    func spec(named command: String) -> CompletionSpec?
}

public struct MemoryCompletionSpecStore: CompletionSpecStore {
    private let specs: [String: CompletionSpec]

    public init(specs: [CompletionSpec]) {
        var map: [String: CompletionSpec] = [:]
        for spec in specs {
            map[spec.name] = spec
        }
        self.specs = map
    }

    public func spec(named command: String) -> CompletionSpec? {
        specs[command]
    }
}

public final class JSONCompletionSpecStore: CompletionSpecStore, @unchecked Sendable {
    private let directory: URL
    private let cacheLock = NSLock()
    private var cache: [String: CompletionSpec] = [:]

    public init(directory: URL) {
        self.directory = directory
    }

    public func spec(named command: String) -> CompletionSpec? {
        cacheLock.lock()
        if let cached = cache[command] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()
        let url = directory.appendingPathComponent("\(command).json")
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(CompletionSpec.self, from: data)
        else {
            return nil
        }
        cacheLock.lock()
        cache[command] = decoded
        cacheLock.unlock()
        return decoded
    }
}

public enum CommandLineTokens {
    /// Splits a prompt line on whitespace. Quotes are not interpreted yet.
    /// M4 replaces this with a shell-aware splitter before Fig lookup.
    public static func tokenize(_ line: String) -> [String] {
        line.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    public static func suggestions(line: String, store: any CompletionSpecStore) -> [CompletionNode] {
        let tokens = tokenize(line)
        guard let command = tokens.first, let spec = store.spec(named: command) else {
            return []
        }
        let partial = line.hasSuffix(" ") ? "" : (tokens.last ?? "")
        let completed = line.hasSuffix(" ") ? tokens : Array(tokens.dropLast())
        var nodes = spec.subcommands + spec.options
        if completed.count > 1 {
            var current = spec.subcommands
            for token in completed.dropFirst() {
                guard let next = current.first(where: { $0.name == token }) else {
                    return []
                }
                current = next.children
            }
            nodes = current
        }
        if partial.isEmpty {
            return nodes
        }
        return nodes.filter { $0.name.hasPrefix(partial) || $0.insert.hasPrefix(partial) }
    }
}
