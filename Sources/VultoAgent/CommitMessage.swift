import Foundation
import VultoSecrets

public struct CommitMessageRequest: Equatable, Sendable {
    public let text: String
    public let truncated: Bool

    public init(text: String, truncated: Bool) {
        self.text = text
        self.truncated = truncated
    }
}

public enum CommitMessage {
    public static let diffLimit = 20_000

    public static func make(
        stagedDiff: String, redactor: SecretRedactor = SecretRedactor()
    ) -> CommitMessageRequest? {
        guard !stagedDiff.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let safe = RedactingPrompt.make(text: stagedDiff, redactor: redactor).messages.first?.content ?? ""
        let truncated = safe.count > diffLimit
        let note = truncated ? "\n[Staged diff truncated at \(diffLimit) characters.]" : ""
        let instruction = "Write a concise imperative Git commit subject for the staged diff below. Return only the subject on one line."
        return CommitMessageRequest(text: instruction + "\n\n" + safe.prefix(diffLimit) + note, truncated: truncated)
    }

    public static func subject(from reply: String) -> String? {
        for line in reply.components(separatedBy: .newlines) {
            let cleaned = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.isEmpty || cleaned.hasPrefix("```") { continue }
            let subject = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`")).trimmingCharacters(in: .whitespaces)
            guard !subject.isEmpty, subject.count <= 160,
                  !subject.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            else { return nil }
            return subject
        }
        return nil
    }
}
