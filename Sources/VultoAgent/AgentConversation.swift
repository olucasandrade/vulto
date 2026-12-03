import Foundation

public struct AgentConversation: Sendable, Equatable {
    public let id: String
    public let cwd: String
    public let title: String
    public let preview: String
    public let updatedAt: Date?

    public init(id: String, cwd: String, title: String, preview: String = "", updatedAt: Date? = nil) {
        self.id = id
        self.cwd = cwd
        self.title = title
        self.preview = preview
        self.updatedAt = updatedAt
    }
}

public struct AgentConversationMessage: Sendable, Equatable {
    public enum Role: Sendable {
        case user, assistant
    }

    public let role: Role
    public var text: String

    public init(role: Role, text: String) {
        self.role = role
        self.text = text
    }
}
