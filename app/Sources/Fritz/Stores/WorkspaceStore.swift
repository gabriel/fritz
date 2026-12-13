import Fritz
import FritzUI
import Foundation
import Observation
import ToastUI

@MainActor @Observable final class WorkspaceStore {
    private(set) var projects: [FritzProject] = []
    private var collapsedProjects: Set<UUID> = []
    private var threadPages: [UUID: ThreadPage] = [:]
    private static let collapsedProjectsKey = "collapsedSidebarProjects"
    private(set) var selectedProject: FritzProject?
    private(set) var selectedThread: ProjectThread?
    private(set) var selectedChat: ChatStore?
    private(set) var canSave = false
    private(set) var isEditing = false
    private(set) var isLoading = true
    private(set) var archiveRevision = 0
    private(set) var hasMoreProjects = false
    private(set) var projectCursors: [Int64] = [0]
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
    enum Destination { case chat, inbox, linear, github }
    private(set) var destination: Destination = .chat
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
    @ObservationIgnored private var threadPageRequests: [UUID: (revision: Int, cursors: [Int64])] = [:]
    @ObservationIgnored private var pendingSelection: UUID?
    private var requestedSidebarThreadID: UUID?
    private var unavailableProjects: Set<UUID> = []
    private var projectPageEnd: Int64?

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

    // A stable, folderless conversation keeps legacy threads and their permissions separate.
    func restoreConversation() async {
        guard isLoading, !isEditing else { return }
        isEditing = true
        defer { isEditing = false; isLoading = false }
        do {
            let selection = try await repository.conversation()
            let chat = ChatStore(agent: agent, repository: repository, threadID: selection.thread.id,
                                 modelCatalog: modelCatalog, appSettings: appSettings, localChat: localChat)
            await chat.restore()
            chats[chat.threadID] = (selection.project.id, chat)
            selectedProject = selection.project
            selectedThread = selection.thread
            selectedChat = chat
            canSave = true
        } catch { self.error = "Could not open chat: \(error.localizedDescription)" }
    }

    func restore() async {
        guard isLoading, !isEditing else { return }
        isEditing = true
        defer { isEditing = false; isLoading = false }
        do {
            collapsedProjects = try database.setting(Self.collapsedProjectsKey) ?? []
        } catch { self.error = "Could not restore sidebar visibility: \(error.localizedDescription)" }
        do {
            let selection = try await repository.selection()
            selectedProject = selection?.project
            selectedThread = selection?.thread
            try await loadProjects()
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

    func isExpanded(_ projectID: UUID) -> Bool {
        !collapsedProjects.contains(projectID)
    }

    func setExpanded(_ expanded: Bool, projectID: UUID) {
        guard expanded != isExpanded(projectID) else { return }
        if expanded { collapsedProjects.remove(projectID) }
        else { collapsedProjects.insert(projectID) }
        do { try database.set(collapsedProjects, for: Self.collapsedProjectsKey) }
        catch { self.error = "Could not save sidebar visibility: \(error.localizedDescription)" }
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

    func pageThreads(in projectID: UUID, forward: Bool) async {
        guard !isEditing, let page = threadPages[projectID] else { return }
        var cursors = page.cursors
        if forward, page.hasMore, let end = page.rows.last?.position { cursors.append(end) }
        else if !forward, cursors.count > 1 { cursors.removeLast() }
        else { return }
        await run { try await self.loadThreads(in: projectID, cursors: cursors) }
    }

    func showInbox() { showDestination(.inbox) }

    func showDestination(_ destination: Destination) {
        requestedSidebarThreadID = nil
        pendingSelection = nil
        self.destination = destination
    }

    func captureChatMessage(_ message: ChatMessage, projectID: UUID?, threadID: UUID) async {
        guard canSave else { return }
        do {
            let text = message.hasMoreBody ? try await repository.fullBody(message.id) : message.content
            guard canSave else { return }
            guard !text.isEmpty else { throw AgentFailure(message: "The saved message is unavailable.") }
            guard inbox.capture(text, projectID: projectID, threadID: threadID, entryID: message.id) else {
                throw AgentFailure(message: inbox.error ?? "Inbox is unavailable.")
            }
            if selectedThreadID == threadID, !isEditing { showInbox() }
        } catch {
            self.error = "Could not save the message to Inbox: \(error.localizedDescription)"
        }
    }

    func submitInboxRequest(_ text: String, projectID: UUID?, model: ChatModelOption?, autoStart: Bool,
                            calendar: CalendarAccess? = nil, integrations: DesktopIntegrations? = nil) async -> Bool {
        guard canSave, !isEditing else { return false }
        if !autoStart { return inbox.capture(text, projectID: projectID) }
        guard agent.isRunning, let model, model.category == .llm, model.connectionID != nil else {
            inbox.error = "An available default chat model is required to start a request."
            return false
        }
        let id = UUID()
        guard inbox.capture(text, projectID: projectID, id: id) else { return false }
        if let request = inbox.requests.first(where: { $0.id == id }) {
            await startInboxChat(request, projectID: projectID, model: model, send: true,
                                 calendar: calendar, integrations: integrations)
        }
        return true
    }

    func startInboxChat(_ request: InboxRequest, projectID: UUID?, model: ChatModelOption? = nil, send: Bool = false,
                        calendar: CalendarAccess? = nil, integrations: DesktopIntegrations? = nil, draft: String? = nil) async {
        await run {
            guard self.inbox.requests.contains(where: { $0.id == request.id && $0.status == .captured }) else { return }
            try await self.flushSelectedPreferences()
            let selection = try await self.repository.startInboxChat(id: request.id, projectID: projectID,
                draft: draft ?? request.title, defaultInstructions: self.appSettings.defaultInstructions)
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

    func openItemChat(_ draft: String, projectID: UUID?, model: ChatModelOption?, captured: InboxRequest?) async {
        if let captured {
            await startInboxChat(captured, projectID: projectID, model: model, draft: draft)
            return
        }
        await run {
            try await self.flushSelectedPreferences()
            let selection = try await self.repository.startInboxChat(id: UUID(), projectID: projectID,
                draft: draft, defaultInstructions: self.appSettings.defaultInstructions)
            await self.showNew(selection, initialModel: model)
        }
    }

    func runWorkflow(_ request: InboxRequest, draft: String, model: ChatModelOption,
                     integrations: DesktopIntegrations?, stillCurrent: () -> Bool) async throws {
        guard let workflow = request.workflow, canSave, !isEditing,
              inbox.requests.contains(where: { $0.id == request.id && $0.status == .monitoring }) else {
            throw AgentFailure(message: "The workspace is busy. Resume the workflow when it is available.")
        }
        isEditing = true
        defer { isEditing = false; retrySelection() }
        let selection = try await repository.startInboxChat(id: request.id, projectID: request.projectID,
            draft: draft, defaultInstructions: appSettings.defaultInstructions, selectThread: false)
        let chat = makeChat(selection)
        await chat.restore()
        guard chat.isReady, selection.project.directory == workflow.directory else {
            throw AgentFailure(message: "The project changed or its chat could not be opened.")
        }
        chat.select(model)
        chat.projectAccessOverride = workflow.access
        guard await chat.savePreferences(), chat.canSend else {
            throw AgentFailure(message: "Could not prepare the workflow chat.")
        }
        try Task.checkCancellation()
        guard stillCurrent(), inbox.requests.contains(where: { $0.id == request.id && $0.status == .monitoring }) else {
            throw AgentFailure(message: "The event or workflow changed before sending.")
        }
        // Persist the handoff before starting a turn so relaunch cannot resend it.
        guard inbox.update(request.id, status: .started, threadID: chat.threadID) else {
            throw AgentFailure(message: inbox.error ?? "Could not save the workflow status.")
        }
        chats[chat.threadID] = (selection.project.id, chat)
        if selection.project.id == ProjectRepository.standaloneID { hasStandaloneChats = true }
        chat.send(integrations: integrations)
        if !chat.isResponding {
            inbox.update(request.id, status: .interrupted, outcome: "Open the prepared chat to send this request.")
        }
        do { try await loadThreads(in: selection.project.id) }
        catch { self.error = error.localizedDescription }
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
        guard let id, canSave, destination != .chat || id != sidebarSelectionID else { return }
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
        if id == selectedThreadID { destination = .chat; return }
        await run {
            guard let selection = try await self.repository.lookup(id) else { return }
            try await self.flushSelectedPreferences()
            try await self.repository.select(id)
            await self.show(selection)
            self.destination = .chat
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
            try await loadThreads(in: selection.project.id)
        } catch { self.error = error.localizedDescription }
        await show(selection, initialModel: initialModel)
        await refreshAvailability()
        destination = .chat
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
            guard let projectID = try await self.repository.lookup(id)?.project.id else { return }
            await self.chats[id]?.1.finish()
            try await self.repository.archive(id, archived: archived)
            self.archiveRevision += 1
            if self.selectedThreadID == id {
                if archived { await self.show(nil) }
                else { self.selectedThread = try await self.repository.lookup(id)?.thread }
            }
            try await self.refreshThreadPage(in: projectID)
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
            self.setExpanded(true, projectID: id)
            try await self.loadProjects()
            if self.projects.isEmpty, self.projectCursors.count > 1 {
                try await self.loadProjects(cursors: [0])
            }
        }
    }

    func deleteThread(_ id: UUID) async {
        await run {
            guard let projectID = try await self.repository.lookup(id)?.project.id else { return }
            await self.chats[id]?.1.finish()
            try await self.repository.delete(id)
            self.archiveRevision += 1
            self.chats.removeValue(forKey: id)
            if self.selectedThreadID == id {
                self.selectedChat = nil
                await self.show(nil)
            }
            try await self.refreshThreadPage(in: projectID)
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

    private func makeChat(_ selection: ProjectSelection) -> ChatStore {
        let id = selection.thread.id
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
        return created
    }

    private func show(_ selection: ProjectSelection?, initialModel: ChatModelOption? = nil) async {
        let priorChat = selectedChat
        let chat = selection.map { chats[$0.thread.id]?.1 ?? makeChat($0) }
        await chat?.restore()
        if let chat, chat.isReady, let initialModel { chat.select(initialModel) }
        if let id = selection?.project.id, threadPages[id] == nil {
            do { try await loadThreads(in: id) }
            catch { self.error = error.localizedDescription }
        }
        // Publish the loaded conversation with its final sidebar row.
        if let selection, let chat { chats[chat.threadID] = (selection.project.id, chat) }
        selectedProject = selection?.project
        selectedThread = selection?.thread
        selectedChat = chat
        pruneThreadPages()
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
        guard let fresh = try await repository.lookup(id)?.thread else { return }
        if selectedThreadID == id { selectedThread = fresh }
        if threadPages[fresh.projectID] != nil {
            try await loadThreads(in: fresh.projectID)
        }
    }

    private func refreshThreadPage(in projectID: UUID) async throws {
        if projectID == ProjectRepository.standaloneID {
            try await refreshStandaloneChats()
        } else if threadPages[projectID] != nil {
            try await loadThreads(in: projectID)
        }
    }

    private func loadProjects(cursors: [Int64]? = nil) async throws {
        projectRevision += 1
        let revision = projectRevision
        let cursors = cursors ?? projectCursors
        let page = try await repository.projects(after: cursors.last ?? 0)
        let projectIDs = page.rows.map(\.id) + [selectedProject?.id].compactMap { $0 }
        for id in projectIDs where threadPages[id] == nil {
            try await loadThreads(in: id)
        }
        guard revision == projectRevision else { return }
        projectCursors = cursors
        projectPageEnd = page.rows.last?.position
        hasMoreProjects = page.hasMore
        projects = page.rows
        pruneThreadPages()
    }

    private func refreshStandaloneChats() async throws {
        let id = ProjectRepository.standaloneID
        try await loadThreads(in: id)
        if let page = threadPages[id], page.cursors.count == 1 {
            hasStandaloneChats = !page.rows.isEmpty
        } else {
            let first = try await repository.threads(in: id, includeArchived: false)
            hasStandaloneChats = !first.rows.isEmpty
        }
    }

    private func loadThreads(in id: UUID, cursors: [Int64]? = nil) async throws {
        let cursors = cursors ?? threadPageRequests[id]?.cursors ?? threadPages[id]?.cursors ?? [0]
        threadRevision += 1
        let revision = threadRevision
        threadPageRequests[id] = (revision, cursors)
        defer {
            if threadPageRequests[id]?.revision == revision { threadPageRequests[id] = nil }
        }
        let page = try await repository.threads(in: id, after: cursors.last ?? 0, includeArchived: false)
        guard threadPageRequests[id]?.revision == revision else { return }
        threadPages[id] = ThreadPage(rows: page.rows, cursors: cursors, hasMore: page.hasMore)
    }

    private func pruneThreadPages() {
        var retained = Set(sidebarProjects.map(\.id))
        retained.insert(ProjectRepository.standaloneID)
        threadPages = threadPages.filter { retained.contains($0.key) }
        threadPageRequests = threadPageRequests.filter { retained.contains($0.key) }
    }

    var sidebarProjects: [FritzProject] {
        guard let selectedProject, selectedProject.id != ProjectRepository.standaloneID, !projects.contains(where: { $0.id == selectedProject.id }) else { return projects }
        return projects + [selectedProject]
    }

    func sidebarThreadPage(in projectID: UUID) -> ThreadPage {
        guard isExpanded(projectID) else { return ThreadPage() }
        var page = threadPages[projectID] ?? ThreadPage()
        if let selectedThread, selectedThread.projectID == projectID, !selectedThread.isArchived,
           !page.rows.contains(where: { $0.id == selectedThread.id }) {
            page.rows.append(selectedThread)
        }
        return page
    }

    struct ThreadPage {
        var rows: [ProjectThread] = []
        var cursors: [Int64] = [0]
        var hasMore = false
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
