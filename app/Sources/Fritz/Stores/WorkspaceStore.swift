import Fritz
import FritzUI
import Foundation
import Observation
import ToastUI

@MainActor @Observable final class WorkspaceStore {
    private(set) var projects: [FritzProject] = []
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

    var defaultChatModel: () -> ChatModelOption? = { nil }

    private func newChatPreferences(from current: ChatStore, in projectID: UUID) throws -> ChatPreferences {
        let sameProject = current.projectID == projectID
        let previous = current.newChatPreferences
        let remembered = try appSettings.projectModel(for: projectID)
        // The first chat carries the model chosen in New Project. Until the user
        // changes it, keep that selection even when the app default changes.
        if remembered == nil, sameProject, current.project != nil, previous.modelID != nil { return previous }
        let choice = remembered ?? defaultChatModel().map(ChatPreferences.defaults)
        guard let choice else { return sameProject ? previous : ChatPreferences() }
        if sameProject, choice.connectionID == previous.connectionID, choice.modelID == previous.modelID {
            return previous
        }
        return choice
    }

    var canStartChat: Bool {
        guard let selectedChat else { return false }
        return canSwitchChat && (!selectedChat.messages.isEmpty || selectedChat.hasDraftText || !selectedChat.attachments.isEmpty)
    }

    private func loadChat(_ id: UUID, in expectedProject: UUID? = nil) async throws -> ChatStore {
        let projectID = try await repository.projectID(for: id)
        if let expectedProject, expectedProject != projectID {
            throw AgentFailure(message: "This chat belongs to a different project.")
        }
        let chat = ChatStore(agent: agent, repository: repository, threadID: id,
                             modelCatalog: modelCatalog, appSettings: appSettings, localChat: localChat)
        await chat.restore()
        guard chat.isReady else { throw AgentFailure(message: chat.error ?? "Could not restore chat.") }
        if projectID != ChatRepository.standaloneID {
            guard let project = projects.first(where: { $0.id == projectID }) else {
                throw AgentFailure(message: "The project for this chat is unavailable.")
            }
            chat.applyProject(project)
        }
        return chat
    }

    func restoreConversation() async {
        guard isLoading, !isEditing else { return }
        isEditing = true
        defer { isEditing = false; isLoading = false }
        do {
            projects = try await repository.restoreProjects(inherited: appSettings.error == nil ? appSettings.legacyOrchestration : nil)
            selectedChat = try await loadChat(repository.conversation())
            canSave = true
        } catch { self.error = "Could not open chat: \(error.localizedDescription)" }
    }

    func switchProject(to projectID: UUID) async {
        guard projectID != selectedChat?.projectID,
              projectID == ChatRepository.standaloneID || projects.contains(where: { $0.id == projectID }) else { return }
        await navigate(to: projectID, chatID: nil)
    }

    func switchChat(to id: UUID? = nil) async {
        guard let current = selectedChat, id != current.threadID, id != nil || canStartChat else { return }
        await navigate(to: current.projectID, chatID: id)
    }

    private func navigate(to projectID: UUID, chatID: UUID?) async {
        guard let current = selectedChat, canSwitchChat else { return }
        isEditing = true
        defer { isEditing = false }
        guard await current.savePreferences(), canSave, !current.hasPendingWork else { return }
        do {
            let existing = projectID == current.projectID ? chatID : try await repository.currentSession(in: projectID)
            if let existing {
                let chat = try await loadChat(existing, in: projectID)
                try await repository.selectSession(existing)
                selectedChat = chat
            } else {
                let preferences = try newChatPreferences(from: current, in: projectID)
                let id = try await repository.newSession(preferences: preferences, projectID: projectID)
                selectedChat = try await loadChat(id)
            }
        } catch { self.error = "Could not switch chats: \(error.localizedDescription)" }
    }

    /// Older projects may only have a model saved with their current chat.
    func projectModel(for id: UUID) async throws -> ChatPreferences? {
        if let remembered = try appSettings.projectModel(for: id) { return remembered }
        if let current = selectedChat, current.projectID == id { return current.newChatPreferences }
        guard let thread = try await repository.currentSession(in: id),
              let saved = try await repository.preferences(for: thread) else { return nil }
        return ChatPreferences(connectionID: saved.connectionID, modelID: saved.modelID,
                               effort: saved.effort, speed: saved.speed)
    }

    func saveProject(_ draft: FritzProject, creatingFolder: Bool, model: ChatModelOption? = nil) async throws {
        guard let current = selectedChat, canSwitchChat else {
            throw AgentFailure(message: "Finish the current chat activity before saving the project.")
        }
        isEditing = true
        defer { isEditing = false }
        let creating = !projects.contains(where: { $0.id == draft.id })
        if creating || (model != nil && current.projectID == draft.id) {
            guard await current.savePreferences(), canSave, !current.hasPendingWork else {
                throw AgentFailure(message: "Could not save the current chat.")
            }
        }
        if let model, model.category != .llm || model.connectionID == nil {
            throw AgentFailure(message: "Choose a configured chat model for this project.")
        }
        let firstChat = creating ? (model ?? defaultChatModel()).map(ChatPreferences.defaults) ?? ChatPreferences() : nil
        let project = try await repository.saveProject(draft, creatingFolder: creatingFolder, firstChat: firstChat,
                                                        updatedModel: creating ? nil : model)
        if let index = projects.firstIndex(where: { $0.id == project.id }) {
            projects[index] = project
            if current.projectID == project.id {
                current.applyProject(project)
                if let model {
                    current.select(model, restoring: true)
                    current.effort = model.defaultReasoning ?? .medium
                    current.speed = model.defaultSpeed
                }
            }
            if let model { try appSettings.rememberModel(model, for: project.id) }
        } else {
            projects.insert(project, at: 0)
            selectedChat = try await loadChat(repository.conversation())
        }
    }

    func shutdown() async {
        canSave = false
        appSettings.memoryGeneration.cancel()
        selectedChat?.stop()
        await selectedChat?.finish()
    }
}

/// One queue per workspace keeps successive judgments in order without delaying chat.
@MainActor @Observable final class MemoryGeneration {
    private struct Result: Decodable { let added: Bool }

    private(set) var revision = UUID()
    private(set) var error: String?
    @ObservationIgnored private(set) var session = UUID()
    @ObservationIgnored private var pending: [[String]] = []
    private var worker: Task<Void, Never>?
    var isRunning: Bool { worker != nil }

    func cancel() {
        session = UUID()
        worker?.cancel()
        worker = nil
        pending.removeAll()
        error = nil
    }

    func enqueue(_ message: String, agent: AgentClient, model: String) {
        // Avoid sending documents, code blocks and common secret-bearing messages
        // for an independent judgment. Only complete sentences are eligible.
        guard message.utf8.count <= 4096,
              !["```", "password", "api key", "api_key", "secret", "token", "sk-", "private key"]
                .contains(where: message.localizedCaseInsensitiveContains) else { return }
        var candidates: [String] = []
        message.enumerateSubstrings(in: message.startIndex..., options: .bySentences) { sentence, _, _, stop in
            guard let text = sentence?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty, text.utf8.count <= 512, !text.hasSuffix("?"),
                  !text.hasPrefix(">"), !text.hasPrefix("/"), !text.contains("://") else { return }
            candidates.append(text)
            stop = candidates.count == 4
        }
        guard !candidates.isEmpty else { return }
        guard pending.count < 4 else {
            error = "Automatic memory is busy. This message was skipped."
            return
        }
        pending.append(candidates)
        guard worker == nil else { return }
        worker = Task {
            defer { if !Task.isCancelled { worker = nil } }
            while !pending.isEmpty, !Task.isCancelled {
                let candidates = pending.removeFirst()
                do {
                    let result: Result = try await agent.request("memory.generate", params: [
                        "decisionModel": model, "candidates": candidates,
                    ])
                    guard !Task.isCancelled else { return }
                    if result.added { revision = UUID() }
                    error = nil
                } catch {
                    guard !Task.isCancelled else { return }
                    self.error = "Couldn’t generate a memory. \(error.localizedDescription)"
                }
            }
        }
    }
}
