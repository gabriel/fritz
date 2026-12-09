import Fritz
import FritzUI
import Foundation
import Observation
import ToastUI

@MainActor @Observable final class WorkspaceStore {
    private(set) var projects: [FritzProject] = []
    private(set) var threads: [ProjectThread] = []
    private(set) var expandedProjectID: UUID?
    private(set) var selectedProject: FritzProject?
    private(set) var selectedThread: ProjectThread?
    private(set) var selectedChat: ChatStore?
    private(set) var canSave = false
    private(set) var isEditing = false
    private(set) var isLoading = true
    private(set) var archiveRevision = 0
    private(set) var hasMoreProjects = false
    private(set) var hasMoreThreads = false
    private(set) var projectCursors: [Int64] = [0]
    private(set) var threadCursors: [Int64] = [0]
    // Shared workspace operations can originate in a different window, such as Settings.
    @TaskLocal static var errorToastTarget: ToastCenter?
    let errorToasts = ToastCenter()
    var error: String? {
        didSet {
            if let error {
                (Self.errorToastTarget ?? errorToasts).show(error, severity: .error)
            }
        }
    }

    let inbox: InboxStore
    private(set) var showsInbox = false
    private(set) var hasStandaloneChats = false
    private(set) var inboxProjectRevision = 0
    let database: AppDatabase
    let appSettings: AppSettings
    let repository: ProjectRepository
    let modelCatalog: RemoteModelCatalog
    @ObservationIgnored private let agent: AgentClient
    private let localChat: LocalChatRuntime
    private var chats: [UUID: (UUID, ChatStore)] = [:]
    @ObservationIgnored private var availabilityCheck = false
    @ObservationIgnored private var projectRevision = 0
    @ObservationIgnored private var threadRevision = 0
    @ObservationIgnored private var pendingSelection: UUID?
    private var requestedSidebarThreadID: UUID?
    private var unavailableProjects: Set<UUID> = []
    private var projectPageEnd: Int64?
    private var threadPageEnd: Int64?

    init(agent: AgentClient, dataDirectory: URL = FritzPaths.data, localChat: LocalChatRuntime? = nil) {
        self.agent = agent
        self.localChat = localChat ?? LocalChatRuntime(agent: agent)
        let database = AppDatabase(directory: dataDirectory)
        self.database = database
        inbox = InboxStore(database: database)
        appSettings = AppSettings(database: database)
        repository = ProjectRepository(directory: dataDirectory)
        modelCatalog = RemoteModelCatalog(cacheURL: dataDirectory.appendingPathComponent("model-catalog-cache.json"))
        inbox.restore()
    }

    func restore() async {
        guard isLoading, !isEditing else { return }
        isEditing = true
        defer { isEditing = false; isLoading = false }
        do {
            let selection = try await repository.selection()
            selectedProject = selection?.project
            selectedThread = selection?.thread
            expandedProjectID = selection?.project.id
            try await loadProjects()
            try await loadThreads()
            try await refreshStandaloneChats()
            await refreshAvailability()
            await show(selection)
            canSave = true
        } catch { self.error = "Could not restore projects: \(error.localizedDescription)" }
    }

    var selectedThreadID: UUID? { selectedThread?.id }
    var sidebarSelectionID: UUID? { requestedSidebarThreadID ?? selectedThreadID }
    var canCreateThread: Bool {
        canSave && !isEditing && (selectedProject.map { isAvailable($0) } ?? projects.contains { isAvailable($0) })
    }

    func isAvailable(_ project: FritzProject) -> Bool {
        !unavailableProjects.contains(project.id)
    }

    func refreshAvailability() async {
        guard !availabilityCheck else { return }
        availabilityCheck = true
        defer { availabilityCheck = false }
        let revision = projectRevision
        var indexed = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        if let selectedProject { indexed[selectedProject.id] = selectedProject }
        for (projectID, chat) in chats.values {
            guard chat.isResponding, indexed[projectID] == nil else { continue }
            if let project = try? await repository.lookup(chat.threadID)?.project { indexed[projectID] = project }
        }
        let unavailable = await repository.unavailable(Array(indexed.values))
        guard revision == projectRevision else { return }
        unavailableProjects = unavailable
        for (id, chat) in Array(chats.values) where unavailable.contains(id) { chat.stop() }
    }

    func expand(_ projectID: UUID, expanded: Bool) async {
        guard !isEditing, expanded || expandedProjectID == projectID else { return }
        await run {
            self.expandedProjectID = expanded ? projectID : nil
            self.threadCursors = [0]
            try await self.loadThreads()
        }
    }

    func pageProjects(forward: Bool) async {
        guard !isEditing else { return }
        var cursors = projectCursors
        if forward, hasMoreProjects, let projectPageEnd { cursors.append(projectPageEnd) }
        else if !forward, cursors.count > 1 { cursors.removeLast() }
        else { return }
        await run {
            try await self.loadProjects(cursors: cursors)
            await self.refreshAvailability()
        }
    }

    func pageThreads(forward: Bool) async {
        guard !isEditing else { return }
        var cursors = threadCursors
        if forward, hasMoreThreads, let threadPageEnd { cursors.append(threadPageEnd) }
        else if !forward, cursors.count > 1 { cursors.removeLast() }
        else { return }
        await run { try await self.loadThreads(cursors: cursors) }
    }

    func showInbox() {
        requestedSidebarThreadID = nil
        pendingSelection = nil
        showsInbox = true
    }

    func submitInboxRequest(_ text: String, projectID: UUID?, model: ChatModelOption, autoStart: Bool,
                            calendar: CalendarAccess? = nil, integrations: DesktopIntegrations? = nil) async -> Bool {
        guard canSave, !isEditing, agent.isRunning, model.category == .llm, model.connectionID != nil else {
            inbox.error = "An available default chat model is required to create a request."
            return false
        }
        let id = UUID()
        guard inbox.capture(text, projectID: projectID, id: id) else { return false }
        if autoStart, let request = inbox.requests.first(where: { $0.id == id }) {
            await startInboxChat(request, projectID: projectID, model: model, send: true,
                                 calendar: calendar, integrations: integrations)
        }
        return true
    }

    func startInboxChat(_ request: InboxRequest, projectID: UUID?, model: ChatModelOption? = nil, send: Bool = false,
                        calendar: CalendarAccess? = nil, integrations: DesktopIntegrations? = nil) async {
        await run {
            guard self.inbox.requests.contains(where: { $0.id == request.id && $0.status == .captured }) else { return }
            try await self.flushSelectedPreferences()
            let selection = try await self.repository.startInboxChat(id: request.id, projectID: projectID,
                draft: request.title, defaultInstructions: self.appSettings.defaultInstructions)
            await self.showNew(selection)
            guard let chat = self.selectedChat, chat.isReady else {
                throw AgentFailure(message: "The request is saved. Fritz could not open its chat.")
            }
            if let model {
                chat.select(model)
                guard await chat.savePreferences() else {
                    throw AgentFailure(message: "The request is saved. Fritz could not save its chat model.")
                }
            }
            guard !send || chat.canSend else {
                throw AgentFailure(message: "The request is saved. Its chat is currently unable to send.")
            }
            guard self.inbox.update(request.id, status: .started, threadID: selection.thread.id) else {
                throw AgentFailure(message: self.inbox.error ?? "Fritz could not save the request status.")
            }
            if send { chat.send(calendar: calendar, integrations: integrations) }
        }
    }

    func openInboxChat(_ id: UUID, entryID: UUID?, retry: InboxRequest? = nil) async {
        guard canSave, !isEditing else { return }
        do {
            guard try await repository.lookup(id) != nil else {
                throw AgentFailure(message: "This chat is no longer available.")
            }
            await select(id)
            guard selectedThreadID == id, let chat = selectedChat else { return }
            if let entryID { await chat.reveal(entryID) }
            if let retry, let approval = retry.approval {
                guard selectedThread?.isArchived == false, chat.isReady, !chat.isResponding else {
                    throw AgentFailure(message: "Open an active chat with no response in progress to prepare a fresh review.")
                }
                let prompt = "Review this request again:\n\(approval.title)\n\(approval.destination)\n\(approval.content)"
                if !chat.draft.contains(prompt) {
                    chat.draft = chat.draft.isEmpty ? prompt : chat.draft + "\n\n" + prompt
                }
                if await chat.savePreferences() {
                    inbox.update(retry.id, status: .started, outcome: "Prepared a draft for a fresh review in Chat.")
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    func resolveInboxApproval(_ request: InboxRequest, approved: Bool, answer: String? = nil) {
        guard let id = request.threadID, let chat = chats[id]?.1 else { return }
        chat.resolveIntegration(request.id, approved: approved, answer: answer)
    }

    func selectFromSidebar(_ id: UUID?) {
        guard let id, canSave, showsInbox || id != sidebarSelectionID else { return }
        // AppKit reads the selection again before the asynchronous switch completes.
        requestedSidebarThreadID = id
        Task {
            guard requestedSidebarThreadID == id else { return }
            await select(id)
        }
    }

    func select(_ id: UUID?) async {
        guard let id, canSave else { return }
        if isEditing {
            pendingSelection = id
            return
        }
        defer {
            if requestedSidebarThreadID == id { requestedSidebarThreadID = nil }
        }
        if id == selectedThreadID { showsInbox = false; return }
        await run {
            guard let selection = try await self.repository.lookup(id) else { return }
            try await self.flushSelectedPreferences()
            try await self.repository.select(id)
            await self.show(selection, revealOnFirstPage: self.expandedProjectID != selection.project.id)
            self.showsInbox = false
        }
    }

    func openPastChat(_ source: UUID, from thread: UUID) async {
        do {
            guard try await repository.canOpenPastChat(source, from: thread) else {
                throw AgentFailure(message: "The source chat is unavailable in this project.")
            }
            guard selectedThreadID == thread else { return }
            await select(source)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func flushSelectedPreferences() async throws {
        if let selectedChat, !(await selectedChat.savePreferences()) {
            throw AgentFailure(message: "Could not save the current draft. Resolve the storage error and try again.")
        }
    }

    @discardableResult
    func createProject(name input: String, directory: URL? = nil) async throws -> UUID {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw AgentFailure(message: "Enter a project name.") }
        guard canSave, !isEditing else { throw AgentFailure(message: "The project workspace is unavailable or busy.") }
        isEditing = true
        defer { isEditing = false; retrySelection() }
        try await flushSelectedPreferences()
        let selection = try await repository.createProject(name: name, directory: directory,
                                                           defaultDirectory: Self.defaultProjectDirectory(name: name),
                                                           defaultInstructions: appSettings.defaultInstructions)
        await showNew(selection)
        return selection.project.id
    }

    func createThread(in projectID: UUID, defaultModel: () async throws -> ChatModelOption? = { nil }) async {
        await run {
            try await self.flushSelectedPreferences()
            let selection = try await self.repository.createThread(in: projectID, defaultInstructions: self.appSettings.defaultInstructions)
            var model: ChatModelOption?
            do { model = try await defaultModel() }
            catch { self.error = "Could not select the running model: \(error.localizedDescription)" }
            await self.showNew(selection, initialModel: model)
        }
    }

    private func showNew(_ selection: ProjectSelection, initialModel: ChatModelOption? = nil) async {
        inboxProjectRevision += 1
        if selection.project.id == ProjectRepository.standaloneID { hasStandaloneChats = true }
        do {
            try await loadProjects()
        } catch { self.error = error.localizedDescription }
        await show(selection, revealOnFirstPage: true, initialModel: initialModel)
        await refreshAvailability()
        showsInbox = false
    }

    func renameProject(_ id: UUID, to input: String) async {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        await run {
            try await self.repository.renameProject(id, name: name)
            self.inboxProjectRevision += 1
            self.archiveRevision += 1
            if let threadID = self.selectedThreadID, self.selectedProject?.id == id {
                self.selectedProject = try await self.repository.lookup(threadID)?.project
            }
            try await self.loadProjects()
        }
    }

    func setProjectInstructions(_ id: UUID, input: String) async throws {
        guard canSave, !isEditing else { throw AgentFailure(message: "The project workspace is unavailable or busy.") }
        isEditing = true
        defer { isEditing = false; retrySelection() }
        let instructions = try AppSettings.validatedInstructions(input)
        try await repository.setProjectInstructions(id, instructions: instructions.isEmpty ? nil : instructions)
        if let threadID = selectedThreadID, selectedProject?.id == id {
            selectedProject = try await repository.lookup(threadID)?.project
        }
        try await loadProjects()
    }

    func renameThread(_ id: UUID, to input: String) async {
        let title = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        await run {
            try await self.repository.renameThread(id, title: title)
            self.archiveRevision += 1
            try await self.refreshThread(id)
        }
    }

    func setArchived(_ id: UUID, _ archived: Bool) async {
        await run {
            await self.chats[id]?.1.finish()
            try await self.repository.archive(id, archived: archived)
            self.archiveRevision += 1
            if self.selectedThreadID == id {
                if archived { await self.show(nil) }
                else { self.selectedThread = try await self.repository.lookup(id)?.thread }
            }
            try await self.loadThreads()
            try await self.refreshStandaloneChats()
        }
    }

    func deleteProject(_ id: UUID) async {
        await run {
            let projectChats = self.chats.values.filter { $0.0 == id }.map(\.1)
            let deletingSelection = self.selectedProject?.id == id
            let priorChat = deletingSelection ? self.selectedChat : nil
            if deletingSelection { self.selectedChat = nil }
            for chat in projectChats { chat.stop() }
            for chat in projectChats { await chat.finish() }
            do {
                try await self.repository.deleteProject(id)
                self.inboxProjectRevision += 1
            } catch {
                if let priorChat {
                    self.chats[priorChat.threadID] = (id, priorChat)
                    self.selectedChat = priorChat
                }
                throw error
            }
            self.archiveRevision += 1
            for chat in projectChats { self.chats.removeValue(forKey: chat.threadID) }
            self.unavailableProjects.remove(id)
            if deletingSelection { await self.show(nil) }
            if self.expandedProjectID == id {
                self.expandedProjectID = nil
                self.threadCursors = [0]
                try await self.loadThreads()
            }
            try await self.loadProjects()
            if self.projects.isEmpty, self.projectCursors.count > 1 {
                try await self.loadProjects(cursors: [0])
            }
        }
    }

    func deleteThread(_ id: UUID) async {
        await run {
            await self.chats[id]?.1.finish()
            try await self.repository.delete(id)
            self.archiveRevision += 1
            self.chats.removeValue(forKey: id)
            if self.selectedThreadID == id {
                self.selectedChat = nil
                await self.show(nil)
            }
            try await self.loadThreads()
            try await self.refreshStandaloneChats()
        }
    }

    func repairProject(_ id: UUID, directory: URL?) async {
        await run {
            for (projectID, chat) in Array(self.chats.values) where projectID == id {
                await chat.finish()
                self.chats.removeValue(forKey: chat.threadID)
            }
            try await self.repository.repairProject(id, directory: directory)
            self.projectRevision += 1
            self.unavailableProjects.remove(id)
            if let threadID = self.selectedThreadID, self.selectedProject?.id == id {
                self.selectedChat = nil
                try await self.show(self.repository.lookup(threadID))
            }
            try await self.loadProjects()
        }
    }

    func shutdown() async {
        canSave = false
        // Stop all transports before waiting on any one thread's final write.
        let pending = Array(chats.values.map(\.1))
        for chat in pending { chat.stop() }
        for chat in pending { await chat.finish() }
    }

    private func show(_ selection: ProjectSelection?, revealOnFirstPage: Bool = false, initialModel: ChatModelOption? = nil) async {
        let priorChat = selectedChat
        let chat: ChatStore?
        if let selection {
            let id = selection.thread.id
            if let existing = chats[id]?.1 {
                chat = existing
            } else {
                let created = ChatStore(agent: agent, repository: repository, threadID: id,
                                        projectPath: selection.project.directory, instructions: selection.thread.instructions,
                                        modelCatalog: modelCatalog,
                                        appSettings: appSettings, localChat: localChat, inbox: inbox,
                                        projectID: selection.project.id == ProjectRepository.standaloneID ? nil : selection.project.id)
                created.onFirstPrompt = { [weak self] in
                    Task {
                        do { try await self?.refreshThread(id) }
                        catch { self?.error = error.localizedDescription }
                    }
                }
                created.onIdle = { [weak self] in self?.pruneChats() }
                chat = created
            }
        } else { chat = nil }

        await chat?.restore()
        if let chat, chat.isReady, let initialModel { chat.select(initialModel) }
        if let selection, revealOnFirstPage {
            do {
                let projectID = selection.project.id
                let page = try await repository.threads(in: projectID, includeArchived: false)
                // Discard refreshes that started against the previous sidebar page.
                threadRevision += 1
                expandedProjectID = projectID
                applyThreadPage(page, cursors: [0])
            } catch { self.error = error.localizedDescription }
        }
        // Publish the loaded conversation with its final sidebar row.
        if let selection, let chat { chats[chat.threadID] = (selection.project.id, chat) }
        selectedProject = selection?.project
        selectedThread = selection?.thread
        selectedChat = chat
        if priorChat !== chat, let priorChat { _ = await priorChat.savePreferences() }
        pruneChats()
    }

    private func pruneChats() {
        // Retain only the selected view and chats with in-flight work. SQLite is the
        // inactive cache, so visits to thousands of threads cannot accumulate.
        chats = chats.filter { id, pair in
            id == selectedChat?.threadID || pair.1.hasPendingWork
        }
    }

    private func refreshThread(_ id: UUID) async throws {
        if let fresh = try await repository.lookup(id), selectedThreadID == id {
            selectedThread = fresh.thread
        }
        if expandedProjectID != nil { try await loadThreads() }
    }

    private func loadProjects(cursors: [Int64]? = nil) async throws {
        projectRevision += 1
        let revision = projectRevision
        let cursors = cursors ?? projectCursors
        let page = try await repository.projects(after: cursors.last ?? 0)
        guard revision == projectRevision else { return }
        projectCursors = cursors
        projectPageEnd = page.rows.last?.position
        hasMoreProjects = page.hasMore
        projects = page.rows
    }

    private func refreshStandaloneChats() async throws {
        let page = try await repository.threads(in: ProjectRepository.standaloneID, includeArchived: false)
        hasStandaloneChats = !page.rows.isEmpty
    }

    private func loadThreads(cursors: [Int64]? = nil) async throws {
        threadRevision += 1
        let revision = threadRevision
        guard let id = expandedProjectID else {
            threads = []
            hasMoreThreads = false
            return
        }
        let cursors = cursors ?? threadCursors
        let page = try await repository.threads(in: id, after: cursors.last ?? 0, includeArchived: false)
        guard revision == threadRevision else { return }
        applyThreadPage(page, cursors: cursors)
    }

    private func applyThreadPage(_ page: SidebarPage<ProjectThread>, cursors: [Int64]) {
        threadCursors = cursors
        threadPageEnd = page.rows.last?.position
        hasMoreThreads = page.hasMore
        threads = page.rows
    }

    var sidebarProjects: [FritzProject] {
        guard let selectedProject, selectedProject.id != ProjectRepository.standaloneID, !projects.contains(where: { $0.id == selectedProject.id }) else { return projects }
        return projects + [selectedProject]
    }

    var sidebarThreads: [ProjectThread] {
        guard let selectedThread, selectedThread.projectID == expandedProjectID,
              !selectedThread.isArchived,
              !threads.contains(where: { $0.id == selectedThread.id }) else { return threads }
        return threads + [selectedThread]
    }

    private func run(_ operation: () async throws -> Void) async {
        guard canSave, !isEditing else { return }
        isEditing = true
        error = nil
        defer { isEditing = false; retrySelection() }
        do { try await operation() }
        catch { self.error = error.localizedDescription }
    }

    private func retrySelection() {
        guard let pendingSelection else { return }
        self.pendingSelection = nil
        Task { await select(pendingSelection) }
    }

    static func defaultProjectDirectory(name: String) -> URL {
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents", isDirectory: true)
            .appendingPathComponent("Fritz", isDirectory: true)
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return root }
        // Keep the display name intact while preventing separators, control characters,
        // and special path components from becoming the folder name.
        let safeName = name.replacingOccurrences(of: #"[\s/\\:<>"|?*\p{Cc}]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return root.appendingPathComponent(safeName.isEmpty ? "Project" : safeName, isDirectory: true)
    }

}
