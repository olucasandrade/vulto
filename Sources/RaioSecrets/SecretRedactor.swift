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
        let literals = extraLiterals
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= Self.minimumLiteralLength }
            .sorted { $0.count > $1.count }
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

    private static let expressions: [NSRegularExpression] = {
        let patterns = [
            #"(?i)\bauthorization\s*:\s*bearer\s+\S+"#,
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
