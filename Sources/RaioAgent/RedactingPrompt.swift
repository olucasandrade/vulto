import Foundation
import RaioSecrets

public struct RedactingPrompt: Equatable, Sendable {
    public let messages: [ChatMessage]
    public let didRedact: Bool

    public static func make(
        messages: [ChatMessage],
        redactor: SecretRedactor = SecretRedactor(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> RedactingPrompt {
        let safe = redactor.includingEnvironment(environment)
        let redacted = messages.map { ChatMessage(role: $0.role, content: safe.redact($0.content)) }
        return RedactingPrompt(messages: redacted, didRedact: redacted != messages)
    }

    public static func make(
        text: String,
        attachments: [String] = [],
        redactor: SecretRedactor = SecretRedactor(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> RedactingPrompt {
        let messages = ([text] + attachments).map { ChatMessage(role: "user", content: $0) }
        return make(messages: messages, redactor: redactor, environment: environment)
    }
}
