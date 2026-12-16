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
        return canSwitchChat && (!selectedChat.messages.isEmpty || selectedChat.hasDraftText || !selectedChat.attachments.isEmpty)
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
