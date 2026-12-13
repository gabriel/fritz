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

    // A stable, folderless conversation keeps legacy threads and their permissions separate.
    func restoreConversation() async {
        guard isLoading, !isEditing else { return }
        isEditing = true
        defer { isEditing = false; isLoading = false }
        do {
            let threadID = try await repository.conversation()
            let chat = ChatStore(agent: agent, repository: repository, threadID: threadID,
                                 modelCatalog: modelCatalog, appSettings: appSettings, localChat: localChat)
            await chat.restore()
            selectedChat = chat
            canSave = true
        } catch { self.error = "Could not open chat: \(error.localizedDescription)" }
    }

    func shutdown() async {
        canSave = false
        selectedChat?.stop()
        await selectedChat?.finish()
    }
}
