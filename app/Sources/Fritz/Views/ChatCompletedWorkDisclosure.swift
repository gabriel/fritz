import FritzUI
import SwiftUI

struct ChatCompletedWorkDisclosure: View {
    let message: ChatMessage
    let repository: ChatRepository

    var body: some View {
        FritzUI.ChatCompletedWorkDisclosure(summary: message.workSummary, hasActivities: message.toolCount > 0) {
            StoredChatActivities(message: message, repository: repository)
        }
    }
}

private struct StoredChatActivities: View {
    let message: ChatMessage
    let repository: ChatRepository
    @State private var activities: [ChatToolActivity]?
    @State private var error: String?

    var body: some View {
        Group {
            if let activities {
                ChatActivityRow(activities: activities, maximumActivityCount: nil,
                                turn: message.orchestrationTurn(isActive: false), usage: message.usageSummary,
                                entryID: message.id, repository: repository)
            } else if let error {
                Text(error).foregroundStyle(.secondary)
            } else { ProgressView().controlSize(.small) }
        }
        .task {
            do { activities = try await repository.tools(message.id) }
            catch { self.error = error.localizedDescription }
        }
    }
}
