import FritzUI
import SwiftUI

// Adapted from REL's native message and activity views.
struct ChatMessageRow: View {
    let message: ChatMessage
    let isActive: Bool
    let isOpenUIEnabled: Bool
    let activity: ChatTurnActivity?
    let activeTools: [ChatToolActivity]
    let repository: ChatRepository
    let openBody: () -> Void
    let copyResponse: @MainActor () async -> Bool
    let addFollowUp: (String) -> Void

    var body: some View {
        let wasStopped = !isActive && message.wasStoppedByUser
        VStack(alignment: .leading, spacing: ChatVisualStyle.transcriptSpacing) {
            if message.role == "user" {
                if !message.attachmentNames.isEmpty {
                    VStack(alignment: .trailing, spacing: 4) {
                        ForEach(Array(message.attachmentNames.enumerated()), id: \.offset) { _, name in
                            Label(name, systemImage: "paperclip")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.trailing, 14)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                if !message.content.isEmpty { ChatUserMessage(content: message.content) }
            } else {
                if isActive {
                    if let activity { ChatTurnStatus(activity: activity) }
                    if !activeTools.isEmpty {
                        ChatActivityRow(activities: activeTools, entryID: message.id, repository: repository)
                    }
                } else if wasStopped || message.elapsedTime != nil || message.toolCount > 0 {
                    ChatCompletedWorkDisclosure(message: message, repository: repository)
                }
                if !message.content.isEmpty {
                    ChatAssistantMessage(content: message.content, usage: isActive ? nil : message.usageSummary,
                                         isStreaming: isActive, hasMoreBody: message.hasMoreBody,
                                         isOpenUIEnabled: isOpenUIEnabled,
                                         allowsActions: !isActive && message.isComplete,
                                         copy: copyResponse,
                                         addFollowUp: addFollowUp)
                }
                if !isActive && !message.isComplete && !wasStopped {
                    if let failure = message.failureMessage {
                        ChatErrorMessage(content: failure)
                    } else if message.elapsedTime == nil {
                        ChatStatusMessage(content: "Response interrupted")
                    }
                }
            }
            if message.hasMoreBody {
                Button("Read Full Message", action: openBody)
                    .buttonStyle(.link)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ChatTurnStatus: View {
    let activity: ChatTurnActivity

    var body: some View {
        switch activity {
        case .status(let label):
            ChatActivityIndicator(label: label)
        case .waiting(let start):
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let minutes = start.duration(to: .now).components.seconds / 60
                ChatActivityIndicator(label: minutes > 0 ? "Thinking \(minutes)m" : "Thinking")
            }
        }
    }
}

struct ChatActivityRow: View {
    let activities: [ChatToolActivity]
    let maximumActivityCount: Int?
    let isActive: Bool
    let wasStopped: Bool
    let entryID: UUID
    let repository: ChatRepository

    init(
        activities: [ChatToolActivity],
        maximumActivityCount: Int? = 6,
        isActive: Bool = true,
        wasStopped: Bool = false,
        entryID: UUID,
        repository: ChatRepository
    ) {
        self.activities = activities
        self.maximumActivityCount = maximumActivityCount
        self.isActive = isActive
        self.wasStopped = wasStopped
        self.entryID = entryID
        self.repository = repository
    }

    var body: some View {
        let work = ChatOrchestration(activities: activities, isActive: isActive, wasStopped: wasStopped)
        if !work.workers.isEmpty {
            ChatOrchestrationView(work: work) { tool in
                ChatStoredToolDetails(activity: tool, isActive: isActive, entryID: entryID, repository: repository)
            }
        }
        if !work.other.isEmpty { ordinaryActivities(work.other) }
    }

    private func ordinaryActivities(_ activities: [ChatToolActivity]) -> some View {
        FritzUI.ChatActivityRow(
            activities: activities.map {
                FritzUI.ChatActivity(id: $0.id,
                    title: $0.progressTitle,
                    status: $0.status(isActive: isActive).presentation,
                    hasDetails: true, systemImage: $0.systemImage)
            }, maximumActivityCount: maximumActivityCount, showsHeading: false
        ) { item in
            if let tool = activities.first(where: { $0.id == item.id }) {
                ChatStoredToolDetails(activity: tool, isActive: isActive, entryID: entryID, repository: repository)
            }
        }
    }
}

struct ChatStoredBody: View {
    let entry: ChatMessage
    let repository: ChatRepository
    @Environment(\.dismiss) private var dismiss
    @State private var chunks: [String] = []
    @State private var cursor: Int64 = 0
    @State private var hasMore = false
    @State private var isLoading = true
    @State private var error: String?

    var body: some View {
        FritzDialog {
            Group {
                if let error { Text(error).foregroundStyle(.red) }
                else if isLoading { ProgressView() }
                else {
                    ScrollView {
                        Text(chunks.joined()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, 24)
        } actions: {
            if cursor > 0 { Button("Previous") { Task { await load(max(0, cursor - 4)) } }.disabled(isLoading) }
            if hasMore { Button("Next") { Task { await load(cursor + 4) } }.disabled(isLoading) }
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
        .padding(.vertical, 12)
        .frame(width: 640, height: 440)
        .task { await load(0) }
    }

    private func load(_ offset: Int64) async {
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await repository.body(entry.id, from: offset)
            chunks = Array(page.prefix(4))
            hasMore = page.count > 4
            cursor = offset
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

private struct ChatStoredToolDetails: View {
    let activity: ChatToolActivity
    let isActive: Bool
    let entryID: UUID
    let repository: ChatRepository
    @State private var loaded: ChatToolActivity?
    @State private var error: String?

    var body: some View {
        Group {
            if let loaded { ChatToolDetails(activity: loaded, isActive: isActive) }
            else if let error { Text(error).padding() }
            else { ProgressView().padding() }
        }
        .task(id: activity.success) {
            do {
                loaded = try await repository.tool(entryID, callID: activity.id)
                if loaded == nil { error = "This tool record is unavailable." }
            } catch { self.error = error.localizedDescription }
        }
    }
}
