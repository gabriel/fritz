import FritzUI
import SwiftUI

struct ChatCompletedWorkDisclosure: View {
    let message: ChatMessage
    let repository: ChatRepository

    var body: some View {
        FritzUI.ChatCompletedWorkDisclosure(summary: message.workSummary, hasActivities: message.toolCount > 0) {
            StoredChatActivities(id: message.id, wasStopped: message.wasStoppedByUser, repository: repository)
        }
    }
}

private struct StoredChatActivities: View {
    let id: UUID
    let wasStopped: Bool
    let repository: ChatRepository
    @State private var activities: [ChatToolActivity]?
    @State private var error: String?

    var body: some View {
        Group {
            if let activities {
                ChatActivityRow(activities: activities, maximumActivityCount: nil,
                                isActive: false, wasStopped: wasStopped, entryID: id, repository: repository)
            } else if let error {
                Text(error).foregroundStyle(.secondary)
            } else { ProgressView().controlSize(.small) }
        }
        .task {
            do { activities = try await repository.tools(id) }
            catch { self.error = error.localizedDescription }
        }
    }
}
