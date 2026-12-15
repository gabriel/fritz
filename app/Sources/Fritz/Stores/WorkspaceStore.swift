import Fritz
import FritzUI
import Foundation
import Observation
import ToastUI

@MainActor @Observable final class WorkspaceStore {
    private(set) var selectedChat: ChatStore?
    private(set) var canSave = false
    private(set) var isEditing = false
    private(set) var isLoading = true
    let errorToasts = ToastCenter()
    var error: String? {
        didSet {
            if let error {
                errorToasts.show(error, severity: .error)
            }
        }
    }

    let database: AppDatabase
    let appSettings: AppSettings
    let repository: ChatRepository
    let modelCatalog: RemoteModelCatalog
    @ObservationIgnored private let agent: AgentClient
    private let localChat: LocalChatRuntime

    init(agent: AgentClient, dataDirectory: URL = FritzPaths.data, localChat: LocalChatRuntime? = nil) {
        self.agent = agent
        self.localChat = localChat ?? LocalChatRuntime(agent: agent)
        let database = AppDatabase(directory: dataDirectory)
        self.database = database
        appSettings = AppSettings(database: database)
        repository = ChatRepository(directory: dataDirectory)
        modelCatalog = RemoteModelCatalog(cacheURL: dataDirectory.appendingPathComponent("model-catalog-cache.json"))
    }

    var canSwitchChat: Bool {
        guard let selectedChat else { return false }
        return canSave && !isEditing && selectedChat.isReady && !selectedChat.hasPendingWork
    }

    var canStartChat: Bool {
        guard let selectedChat else { return false }
        return canSwitchChat && (!selectedChat.messages.isEmpty || !selectedChat.draft.isEmpty || !selectedChat.attachments.isEmpty)
    }

    private func loadChat(_ id: UUID) async throws -> ChatStore {
        let chat = ChatStore(agent: agent, repository: repository, threadID: id,
                             modelCatalog: modelCatalog, appSettings: appSettings, localChat: localChat)
        await chat.restore()
        guard chat.isReady else { throw AgentFailure(message: chat.error ?? "Could not restore chat.") }
        return chat
    }

    func restoreConversation() async {
        guard isLoading, !isEditing else { return }
        isEditing = true
        defer { isEditing = false; isLoading = false }
        do {
            selectedChat = try await loadChat(repository.conversation())
            canSave = true
        } catch { self.error = "Could not open chat: \(error.localizedDescription)" }
    }

    func switchChat(to id: UUID? = nil) async {
        guard let current = selectedChat, id == nil ? canStartChat : canSwitchChat else { return }
        isEditing = true
        defer { isEditing = false }
        guard await current.savePreferences(), canSave, !current.hasPendingWork else { return }
        do {
            if let id {
                let chat = try await loadChat(id)
                try await repository.selectSession(id)
                selectedChat = chat
            } else {
                let id = try await repository.newSession(preferences: current.newChatPreferences)
                selectedChat = try await loadChat(id)
            }
        } catch { self.error = "Could not switch chats: \(error.localizedDescription)" }
    }

    func shutdown() async {
        canSave = false
        selectedChat?.stop()
        await selectedChat?.finish()
    }
}
