import Foundation

public struct SecretRedactor: Sendable {
    public static let placeholder = "[REDACTED]"
    /// Literal secrets shorter than this are ignored so a value like "test" cannot
    /// wipe ordinary words. Pattern matches (tokens, PEM, Bearer) have their own
    /// minimums inside the expressions.
    public static let minimumLiteralLength = 8

    public var extraLiterals: [String]

    public init(extraLiterals: [String] = []) {
        self.extraLiterals = extraLiterals
    }

    public func redact(_ text: String) -> String {
        var output = text
        let values = extraLiterals.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let literals = Set(values).filter { $0.count >= Self.minimumLiteralLength }.sorted { $0.count > $1.count }
        for literal in literals {
            output = output.replacingOccurrences(of: literal, with: Self.placeholder)
        }
        for expression in Self.expressions {
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            output = expression.stringByReplacingMatches(
                in: output,
                range: range,
                withTemplate: Self.placeholder
            )
        }
        return output
    }

    public func includingEnvironment(
        _ environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> SecretRedactor {
        let values = environment.compactMap { name, value in
            Self.isSensitiveName(name) ? value : nil
        }
        return SecretRedactor(extraLiterals: extraLiterals + values)
    }

    public static func isProtectedFileName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower == ".env" || lower.hasPrefix(".env.")
            || [".zsh_history", ".bash_history", "fish_history", ".ssh", ".aws"].contains(lower)
    }

    public static func exportedLiterals(in shellCommand: String) -> [String] {
        guard let expression = exportAssignment else { return [] }
        let range = NSRange(shellCommand.startIndex..<shellCommand.endIndex, in: shellCommand)
        return expression.matches(in: shellCommand, range: range).compactMap { match in
            guard let span = Range(match.range(at: 1), in: shellCommand) else { return nil }
            var value = String(shellCommand[span])
            if value.first == "'" || value.first == "\"", value.first == value.last {
                value = String(value.dropFirst().dropLast())
            }
            return value.count >= minimumLiteralLength ? value : nil
        }
    }

    private static func isSensitiveName(_ name: String) -> Bool {
        let parts = name.uppercased().split(whereSeparator: { $0 == "_" || $0 == "-" })
        if parts.contains(where: { ["SECRET", "TOKEN", "PASSWORD", "PASSWD", "AUTHORIZATION"].contains($0) }) {
            return true
        }
        return parts.contains("KEY") && parts.contains(where: { ["API", "ACCESS", "PRIVATE"].contains($0) })
    }

    private static let valuePattern = #"(?:"[^"\n]*"|'[^'\n]*'|[^\s;&|]+)"#
    private static let exportAssignment = try? NSRegularExpression(
        pattern: #"\bexport\s+(?:--\s+)?[A-Za-z_][A-Za-z0-9_]*=("# + valuePattern + ")"
    )

    private static let expressions: [NSRegularExpression] = {
        let patterns = [
            #"(?i)\bauthorization\s*:\s*bearer\s+\S+"#,
            #"(?i)\b[A-Z_0-9-]*(?:SECRET|TOKEN|PASSWORD|PASSWD|AUTHORIZATION|API[_-]?KEY|ACCESS[_-]?KEY|PRIVATE[_-]?KEY)[A-Z_0-9-]*\s*[=:]\s*"# + valuePattern,
            #"(?i)\b(api[_-]?key|secret|token|password|passwd|authorization)\b\s*[=:]\s*\S+"#,
            #"(?i)\bexport\s+(api[_-]?key|secret|token|password|passwd)\b\s*=\s*\S+"#,
            #"ghp_[A-Za-z0-9]{20,}"#,
            #"github_pat_[A-Za-z0-9_]{20,}"#,
            #"sk-[A-Za-z0-9]{20,}"#,
            #"AKIA[0-9A-Z]{16}"#,
            #"xox[baprs]-[A-Za-z0-9-]{10,}"#,
            #"(?i)\bBearer\s+[A-Za-z0-9._\-]{8,}"#,
            #"-----BEGIN [A-Z ]+PRIVATE KEY-----[\s\S]*?-----END [A-Z ]+PRIVATE KEY-----"#,
        ]
        return patterns.map { pattern in
            do {
                return try NSRegularExpression(pattern: pattern)
            } catch {
                preconditionFailure("programmer error: invalid redactor pattern \(pattern)")
            }
        }
    }()
}
