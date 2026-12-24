import Foundation

public struct ChatHistoryItem<ID: Hashable & Sendable>: Identifiable, Sendable {
    public let id: ID
    public let title: String
    public let updated: Date
    public let archived: Bool

    public init(id: ID, title: String, updated: Date, archived: Bool) {
        self.id = id
        self.title = title
        self.updated = updated
        self.archived = archived
    }
}

public enum ChatHistoryAction: Sendable { case archive, restore, delete }
