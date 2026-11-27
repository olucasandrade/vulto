import Foundation
import VultoSecrets

public enum ReplyCommands {
    private static let languages: Set<String> = ["sh", "bash", "zsh", "shell", "console"]

    public static func extract(from markdown: String, redactor: SecretRedactor = SecretRedactor()) -> [String] {
        var fence: (marker: Character, count: Int, language: String)?
        var lines: [String] = []
        var commands: [String] = []
        var seen = Set<String>()
        func append(_ command: String) {
            if isInsertable(command), redactor.redact(command) == command, seen.insert(command).inserted {
                commands.append(command)
            }
        }
        for raw in markdown.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let current = fence {
                let run = line.prefix { $0 == current.marker }
                if run.count >= current.count, run.count == line.count {
                    if languages.contains(current.language) {
                        standaloneCommands(lines, console: current.language == "console").forEach(append)
                    }
                    fence = nil
                    lines = []
                } else if languages.contains(current.language) {
                    lines.append(line)
                }
            } else if let marker = line.first, marker == "`" || marker == "~" {
                let run = line.prefix { $0 == marker }
                if run.count >= 3 {
                    let language = line.dropFirst(run.count).trimmingCharacters(in: .whitespaces).lowercased()
                    fence = (marker, run.count, language)
                }
            } else if let command = explicitInlineCommand(line) {
                append(command)
            }
        }
        return commands
    }

    private static func explicitInlineCommand(_ line: String) -> String? {
        let statement = line.hasPrefix("- ") ? String(line.dropFirst(2)) : line
        guard let opening = statement.firstIndex(of: "`") else { return nil }
        let lead = statement[..<opening].trimmingCharacters(in: .whitespaces).lowercased()
        guard ["run", "run:", "try", "try:", "execute", "execute:"].contains(lead) else { return nil }
        let remainder = statement[statement.index(after: opening)...]
        guard let closing = remainder.firstIndex(of: "`") else { return nil }
        return String(remainder[..<closing])
    }

    public static func isInsertable(_ command: String) -> Bool {
        !command.isEmpty && command.utf8.count <= 1_024
            && !command.contains(SecretRedactor.placeholder)
            && !command.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }
    }

    private static func standaloneCommands(_ lines: [String], console: Bool) -> [String] {
        let content = lines.filter { !$0.isEmpty && !$0.hasPrefix("#") }
        if console { return content.compactMap { $0.hasPrefix("$ ") ? String($0.dropFirst(2)) : nil } }
        if content.count > 1 {
            let compoundWords: Set<Substring> = ["if", "then", "elif", "else", "fi", "for", "while", "until", "do", "done", "case", "esac", "{", "}", "(", ")"]
            if content.contains(where: { line in
                let tokens = line.split(whereSeparator: \.isWhitespace)
                return line.hasSuffix("\\") || line.hasSuffix("|") || line.hasSuffix("&&")
                    || line.contains("<<") || tokens.contains { compoundWords.contains($0) }
            }) { return [] }
        }
        return content.map { $0.hasPrefix("$ ") ? String($0.dropFirst(2)) : $0 }
    }
}
