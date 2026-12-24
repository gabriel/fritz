import SwiftUI

/// A reply's run while it is live and after it is saved. Both states share one
/// view, so finishing a response leaves the monitor exactly as the user had it.
struct ChatOrchestrationReply: View {
    let message: ChatMessage
    let isActive: Bool
    let liveActivities: [ChatToolActivity]
    let modelName: String?
    let repository: ChatRepository
    @State private var activities: [ChatToolActivity] = []
    @State private var isExpanded: Bool
    @State private var error: String?

    init(message: ChatMessage, isActive: Bool, liveActivities: [ChatToolActivity], modelName: String?,
         repository: ChatRepository) {
        self.message = message
        self.isActive = isActive
        self.liveActivities = liveActivities
        self.modelName = modelName
        self.repository = repository
        _isExpanded = State(initialValue: isActive)
    }

    var body: some View {
        let turn = message.orchestrationTurn(isActive: isActive, modelName: modelName)
        let work = ChatOrchestration(activities: activities, isActive: isActive, wasStopped: message.wasStoppedByUser)
        let steps = work.steps(in: turn)
        VStack(alignment: .leading, spacing: 10) {
            OrchestrationMonitor(steps: steps.isEmpty ? message.orchestration?.placeholders ?? [] : steps,
                                 turn: turn, usage: message.usageSummary, timeline: work.timeline,
                                 isExpanded: Binding { isExpanded && !steps.isEmpty } set: { isExpanded = $0 }) { id in
                if let tool = activities.first(where: { $0.id == id }) {
                    ChatStoredToolDetails(activity: tool, isActive: isActive, entryID: message.id, repository: repository)
                }
            }
            if let error {
                HStack {
                    Text(error).foregroundStyle(.secondary)
                    Button("Retry") { Task { await load() } }
                }
            }
            if isExpanded, !work.other.isEmpty {
                ChatActivityRow(activities: work.other, maximumActivityCount: isActive ? 6 : nil, turn: turn,
                                entryID: message.id, repository: repository)
            }
        }
        // The store clears live activity when the response ends. Keep the last set.
        .onChange(of: liveActivities, initial: true) { _, live in
            if isActive, !live.isEmpty { activities = live }
        }
        .task(id: isExpanded) {
            if isExpanded, !isActive, activities.isEmpty { await load() }
        }
    }

    private func load() async {
        error = nil
        do { activities = try await repository.tools(message.id) }
        catch { self.error = "Could not load this run. \(error.localizedDescription)" }
    }
}
