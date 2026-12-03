import Foundation

/// A reduced, JSON-serialisable view of a Fig completion spec.
/// Fig's upstream specs are TypeScript (`withfig/autocomplete`, MIT) compiled to
/// JavaScript. Vulto does not execute that TypeScript. M4 converts the parts we
/// need (name, subcommands, options) into this JSON shape at build time.
/// Dynamic Fig generators stay out of the hot path.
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
    private var missing: Set<String> = []

    public init(directory: URL) {
        self.directory = directory
    }

    public func spec(named command: String) -> CompletionSpec? {
        guard !command.isEmpty, command != ".", command != "..",
              command.allSatisfy({ $0.isLetter || $0.isNumber || "_-.".contains($0) })
        else { return nil }
        return cacheLock.withLock {
            if let cached = cache[command] { return cached }
            if missing.contains(command) { return nil }
            let url = directory.appendingPathComponent("\(command).json")
            guard let data = try? Data(contentsOf: url),
                  let decoded = try? JSONDecoder().decode(CompletionSpec.self, from: data)
            else {
                missing.insert(command)
                return nil
            }
            cache[command] = decoded
            return decoded
        }
    }
}

public enum CommandLineTokens {
    struct Line {
        var tokens: [String] = []
        var ranges: [Range<String.Index>] = []
        var endsInSeparator = false
        var unclosedQuote = false
        var hasOperators = false
        var partial: String { endsInSeparator ? "" : tokens.last ?? "" }
    }

    public static func tokenize(_ line: String) -> [String] {
        scan(line).tokens
    }

    public static func endsAtWordBoundary(_ input: String) -> Bool {
        guard input.last == " " else { return false }
        let line = scan(input)
        return line.endsInSeparator && !line.tokens.isEmpty && !line.unclosedQuote && !line.hasOperators
    }

    static func scan(_ line: String) -> Line {
        var result = Line()
        var token = ""
        var start: String.Index?
        var quote: Character?
        var escaped = false
        for index in line.indices {
            let character = line[index]
            if start == nil, !character.isWhitespace { start = index }
            if escaped {
                token.append(character)
                escaped = false
            } else if let activeQuote = quote {
                if character == activeQuote {
                    quote = nil
                } else if character == "\\" && activeQuote == "\"" {
                    escaped = true
                } else {
                    token.append(character)
                }
            } else if character.isWhitespace {
                if let start {
                    result.tokens.append(token)
                    result.ranges.append(start ..< index)
                }
                token = ""
                start = nil
                result.endsInSeparator = true
                continue
            } else if character == "'" || character == "\"" {
                quote = character
            } else if character == "\\" {
                escaped = true
            } else {
                if "|;&<>".contains(character) { result.hasOperators = true }
                token.append(character)
            }
            result.endsInSeparator = false
        }
        if let start {
            result.tokens.append(token)
            result.ranges.append(start ..< line.endIndex)
        }
        result.unclosedQuote = quote != nil || escaped
        return result
    }

    public static func suggestions(line: String, store: any CompletionSpecStore) -> [CompletionNode] {
        let scanned = scan(line)
        guard !scanned.hasOperators, !scanned.unclosedQuote,
              let command = scanned.tokens.first, let spec = store.spec(named: command),
              scanned.tokens.count > 1 || scanned.endsInSeparator
        else { return [] }
        let completed = scanned.endsInSeparator ? scanned.tokens : Array(scanned.tokens.dropLast())
        var nodes = spec.subcommands + spec.options
        for token in completed.dropFirst() {
            if !token.hasPrefix("-"), let node = nodes.first(where: { $0.name == token }) {
                nodes = node.children
            }
        }
        let partial = scanned.partial
        return nodes.filter { node in
            !completed.contains(node.name)
                && (partial.isEmpty || node.name.hasPrefix(partial) || node.insert.hasPrefix(partial))
        }
    }
}

public struct ProjectArgument: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case directory(parent: String)
        case branch
        case script
    }

    public let kind: Kind
    public let partial: String

    public init(kind: Kind, partial: String) {
        self.kind = kind
        self.partial = partial
    }

    public static func parse(_ input: String) -> Self? {
        let line = CommandLineTokens.scan(input)
        guard GhostText.isSafeLine(input), !line.unclosedQuote, !line.hasOperators,
              !input.contains(where: { $0.isWhitespace && $0 != " " })
        else { return nil }
        let complete = line.endsInSeparator ? line.tokens[...] : line.tokens.dropLast()
        let token = line.partial
        if !line.endsInSeparator, let range = line.ranges.last, input[range] != token { return nil }
        guard !token.hasPrefix("-"), !token.hasPrefix("#"), !token.hasPrefix("="), !token.contains(where: { "$`*?[]{}()<>&|;!\\".contains($0) }) else { return nil }
        switch Array(complete) {
        case ["cd"]:
            if let slash = token.lastIndex(of: "/") {
                if token.hasPrefix("~"), !token.hasPrefix("~/") { return nil }
                return Self(kind: .directory(parent: String(token[...slash])), partial: String(token[token.index(after: slash)...]))
            }
            return token.hasPrefix("~") ? nil : Self(kind: .directory(parent: ""), partial: token)
        case ["git", "switch"]:
            return token.hasPrefix("~") ? nil : Self(kind: .branch, partial: token)
        case ["npm", "run"], ["pnpm", "run"], ["yarn", "run"], ["bun", "run"]:
            return token.hasPrefix("~") ? nil : Self(kind: .script, partial: token)
        default: return nil
        }
    }

    public func completion(_ input: String, names: [String]) -> String? {
        guard !partial.isEmpty else { return nil }
        for name in names where name.utf8.starts(with: partial.utf8) && name != partial {
            guard GhostText.isSafeLine(name), !name.hasPrefix("-"),
                  !name.hasPrefix(".") || partial.hasPrefix(".") else { continue }
            let remainder = String(decoding: name.utf8.dropFirst(partial.utf8.count), as: UTF8.self)
            let escaped = remainder.reduce(into: "") { text, character in
                if character.isWhitespace || "\\'\"$`*?[]{}()<>|;&!#~".contains(character) { text.append("\\") }
                text.append(character)
            }
            return input + escaped
        }
        return nil
    }

    public func containsArgument(in candidate: String, names: [String]) -> Bool {
        let tokens = CommandLineTokens.tokenize(candidate)
        switch kind {
        case .directory(let parent):
            guard tokens.count == 2, tokens[0] == "cd", tokens[1].hasPrefix(parent) else { return true }
            let tail = tokens[1].dropFirst(parent.count)
            guard !tail.isEmpty, let name = tail.split(separator: "/").first else { return true }
            return names.contains(String(name))
        case .branch, .script:
            return tokens.count < 3 || tokens[2].hasPrefix("-") || names.contains(tokens[2])
        }
    }
}
