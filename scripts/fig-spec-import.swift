import Foundation

private enum Token: Equatable {
    case literal(String)
    case identifier(String)
    case symbol(Character)
    case opaque
}

private struct Spec: Encodable {
    var name: String
    var description: String
    var subcommands: [Node]
    var options: [Node]
}

private struct Node: Encodable {
    var name: String
    var description: String
    var insert: String
    var children: [Node]
}

private struct Fields {
    var names: [String] = []
    var description = ""
    var subcommands: [Node] = []
    var options: [Node] = []
}

private struct Lexer {
    let input: [Character]
    var index = 0
    var previous: Token?

    init(_ source: String) { input = Array(source) }
    var current: Character? { index < input.count ? input[index] : nil }
    var next: Character? { index + 1 < input.count ? input[index + 1] : nil }

    mutating func tokenize() -> [Token] {
        var output: [Token] = []
        while let character = current {
            let token: Token
            if character.isWhitespace {
                index += 1
                continue
            }
            if character == "/", next == "/" {
                while let value = current, !value.isNewline { index += 1 }
                continue
            }
            if character == "/", next == "*" {
                index += 2
                while let value = current, value != "*" || next != "/" { index += 1 }
                index = min(index + 2, input.count)
                continue
            }
            if character == "\"" || character == "'" || character == "`" {
                let string = quoted(character)
                token = character == "`" ? .opaque : .literal(string)
            } else if character == "/", beginsRegex {
                skipRegex()
                token = .opaque
            } else if character.isLetter || character.isNumber || character == "_" || character == "$" {
                let start = index
                while let value = current, value.isLetter || value.isNumber || value == "_" || value == "$" {
                    index += 1
                }
                token = .identifier(String(input[start..<index]))
            } else {
                index += 1
                token = .symbol(character)
            }
            output.append(token)
            previous = token
        }
        return output
    }

    private var beginsRegex: Bool {
        switch previous {
        case .symbol(let symbol): "(=:[,!?>&|".contains(symbol)
        case .identifier("return"), nil: true
        default: false
        }
    }

    private mutating func quoted(_ delimiter: Character) -> String {
        index += 1
        var result = ""
        while let character = current {
            index += 1
            if character == delimiter { break }
            if character == "\\", let escaped = current {
                index += 1
                switch escaped {
                case "n": result.append("\n")
                case "t": result.append("\t")
                case "r": result.append("\r")
                default: result.append(escaped)
                }
            } else {
                result.append(character)
            }
        }
        return result
    }

    private mutating func skipRegex() {
        index += 1
        var inClass = false
        while let value = current, !value.isNewline {
            index += 1
            if value == "\\" { index = min(index + 1, input.count) }
            else if value == "[" { inClass = true }
            else if value == "]" { inClass = false }
            else if value == "/", !inClass { return }
        }
    }
}

private struct Parser {
    let tokens: [Token]
    var index = 0
    var current: Token? { index < tokens.count ? tokens[index] : nil }

    mutating func object() -> Fields {
        var fields = Fields()
        guard consume("{") else { return fields }
        while let token = current, token != .symbol("}") {
            switch token {
            case .identifier(let name), .literal(let name):
                index += 1
                if consume(":") {
                    switch name {
                    case "name": fields.names = names()
                    case "description":
                        if case .literal(let description) = current {
                            fields.description = description
                            index += 1
                        }
                    case "subcommands": fields.subcommands = nodes()
                    case "options": fields.options = nodes()
                    default: break
                    }
                }
            default: break
            }
            skipExpression(until: [",", "}"])
            if !consume(",") { break }
        }
        _ = consume("}")
        return fields
    }

    private mutating func names() -> [String] {
        if case .literal(let name) = current {
            index += 1
            return [name]
        }
        guard consume("[") else { return [] }
        var values: [String] = []
        while let token = current, token != .symbol("]") {
            if case .literal(let name) = token { values.append(name) }
            skipExpression(until: [",", "]"])
            if !consume(",") { break }
        }
        _ = consume("]")
        return values
    }

    private mutating func nodes() -> [Node] {
        guard consume("[") else { return [] }
        var output: [Node] = []
        while let token = current, token != .symbol("]") {
            if token == .symbol("{") {
                let fields = object()
                output += fields.names.filter { !$0.isEmpty }.map {
                    Node(name: $0, description: fields.description, insert: $0, children: fields.subcommands + fields.options)
                }
            }
            skipExpression(until: [",", "]"])
            if !consume(",") { break }
        }
        _ = consume("]")
        return output
    }

    private mutating func consume(_ symbol: Character) -> Bool {
        guard current == .symbol(symbol) else { return false }
        index += 1
        return true
    }

    private mutating func skipExpression(until delimiters: Set<Character>) {
        var stack: [Character] = []
        while let token = current {
            if case .symbol(let symbol) = token {
                if stack.isEmpty, delimiters.contains(symbol) { return }
                if let end = ["{": "}", "[": "]", "(": ")"][symbol] as Character? {
                    stack.append(end)
                } else if symbol == stack.last {
                    stack.removeLast()
                }
            }
            index += 1
        }
    }
}

@main
private enum Importer {
    static func main() throws {
        guard CommandLine.arguments.count == 3 else { throw ImportError.usage }
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let destination = URL(fileURLWithPath: CommandLine.arguments[2])
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        for name in ["git", "cd", "ls", "brew", "swift"] {
            let file = input.appendingPathComponent(name).appendingPathExtension("ts")
            let source = try String(contentsOf: file, encoding: .utf8)
            guard let start = source.range(of: "const completionSpec: Fig.Spec = ") else {
                throw ImportError.staticSpec(name)
            }
            var lexer = Lexer(String(source[start.upperBound...]))
            var parser = Parser(tokens: lexer.tokenize())
            let fields = parser.object()
            guard fields.names.contains(name) else { throw ImportError.staticSpec(name) }
            let result = Spec(name: name, description: fields.description, subcommands: fields.subcommands, options: fields.options)
            var data = try encoder.encode(result)
            data.append(10)
            try data.write(to: destination.appendingPathComponent(name).appendingPathExtension("json"), options: .atomic)
            print("\(name): \(fields.subcommands.count) subcommands, \(fields.options.count) options")
        }
    }

    private enum ImportError: Error {
        case usage
        case staticSpec(String)
    }
}
