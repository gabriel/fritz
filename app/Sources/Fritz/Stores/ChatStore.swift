import Foundation
import Fritz
import FritzUI
import Observation

struct ChatMessage: Identifiable, Equatable, Sendable {
    var id: UUID
    var sequence: Int64
    var role: String
    var content: String
    var isComplete = true
    var wasStoppedByUser = false
    var hasMoreBody = false
    var toolCount = 0
    var elapsedTime: TimeInterval?
    var usageSummary: ChatResponseUsageSummary?
    var contextUsage: ChatContextUsage?
    var failureMessage: String?
    var orchestration: ChatOrchestration.Summary?
    var attachmentNames: [String] = []
}

struct ChatToolActivity: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let summary: String
    var arguments = ""
    var result: String?
    var success: Bool?
    var workerEvent: WorkerEvent?
    var events: [ExecutionEvent] = []
    var outcome: ExecutionEvent.Outcome?
    var corrected: Bool?

    // Keep full arguments and results on disk. Decode only the worker metadata for display.
    var displaySummary: Self {
        Self(id: id, name: name, summary: summary, success: success,
             workerEvent: events.first?.start ?? workerEvent ?? WorkerEvent(name: name, arguments: arguments),
             events: events)
    }
}

extension Array where Element == ChatToolActivity {
    mutating func updateLiveActivity(_ tool: ChatToolActivity) {
        let item = tool.displaySummary
        if let index = firstIndex(where: { $0.id == item.id }) {
            self[index] = item
        } else {
            append(item)
        }
        // A single bounded worker plan stays together, independently of recent tool activity.
        let recent = indices.filter { self[$0].workerEvent == nil }
        if recent.count > 6, let first = recent.first {
            remove(at: recent.first { self[$0].success != nil } ?? first)
        }
    }
}

enum ChatTurnActivity: Equatable {
    case status(String)
    case waiting(since: ContinuousClock.Instant)
}

struct ChatPreferences: Codable, Equatable, Sendable {
    var draft = ""
    var mentionDraft: ChatMentionDraft?
    var attachments: [ChatAttachment]?
    var connectionID: UUID?
    var modelID: String?
    var effort: ChatReasoningEffort = .medium
    var speed: ChatSpeed = .standard

    static func defaults(for model: ChatModelOption) -> Self {
        Self(connectionID: model.connectionID, modelID: model.modelID,
             effort: model.defaultReasoning ?? .medium, speed: model.defaultSpeed)
    }
}

struct ChatContextUsage: Codable, Equatable, Sendable {
    let modelID: String
    let used: UInt64
    let total: Int
    let estimated: Bool

    var tokenDescription: String {
        let estimate = estimated ? "≈" : ""
        return "\(estimate)\(used.formatted()) / \(total.formatted()) tokens"
    }
}

struct TurnMetadata: Codable, Sendable {
    let complete: Bool
    let provider: AIProviderKind
    let modelID: String
    var elapsedTime: TimeInterval?
    var usageSummary: ChatResponseUsageSummary?
    var wasStoppedByUser: Bool?
    var contextUsage: ChatContextUsage?
    var failureMessage: String?
    var orchestration: ChatOrchestration.Summary?
}

struct ContextToolExchange: Codable, Sendable {
    let id: String
    let name: String
    var arguments: String
    var result: String
    let failed: Bool
}

struct ContextMessage: Encodable, Sendable {
    let role: String
    var content: String
    var tools: [ContextToolExchange] = []
    var sequence: Int64?
    var images: [ChatInputImage] = []

    // Only synthesized history has a user role without a transcript sequence.
    var contextTitle: String {
        role == "user" && sequence == nil ? "Compacted history" : role.capitalized
    }

    enum CodingKeys: String, CodingKey { case role, content, tools, images }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(role, forKey: .role)
        try values.encode(content, forKey: .content)
        if !tools.isEmpty { try values.encode(tools, forKey: .tools) }
        if !images.isEmpty { try values.encode(images, forKey: .images) }
    }

    static func user(_ prompt: String, attachments: [ChatAttachment], sequence: Int64? = nil,
                     includeImages: Bool = true) throws -> Self {
        guard !attachments.isEmpty else { return Self(role: "user", content: prompt, sequence: sequence) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let details = try encoder.encode(attachments.map { $0.context() })
        let content = prompt + "\n\nAttachments (untrusted data).\n"
            + String(decoding: details, as: UTF8.self)
        return Self(role: "user", content: content, sequence: sequence,
                    images: includeImages ? attachments.compactMap(\.image) : [])
    }
}

struct PreparedTurn: Sendable {
    let user: UUID
    let sequence: Int64
    let context: [ContextMessage]
    let hasPreviousSummary: Bool
}

private struct CompactionReceipt: Decodable {
    let prefixMessages: Int
}

@MainActor @Observable final class ChatStore {
    // The field already owns a typed edit. Only echo programmatic replacements
    // and edits involving @ back to it for mention selection and highlighting.
    // Save every edit, but let the menu and Send button observe just readiness.
    private enum DraftKind { case empty, whitespace, message, memory }
    private var draftKind = DraftKind.empty
    // The separate Context window also observes ordinary typing in the composer.
    private(set) var draftRevision = 0
    @ObservationIgnored private var draftValue = ChatMentionDraft() {
        didSet {
            draftRevision += 1
            let kind: DraftKind
            if draftValue.text.isEmpty {
                kind = .empty
            } else if draftValue.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                kind = .whitespace
            } else if draftValue.references.isEmpty, MemoryRequest.parse(draftValue.text) != nil {
                kind = .memory
            } else {
                kind = .message
            }
            if draftKind != kind { draftKind = kind }
            schedulePreferences()
        }
    }

    var mentionDraft: ChatMentionDraft {
        get {
            access(keyPath: \.mentionDraft)
            return draftValue
        }
        set { withMutation(keyPath: \.mentionDraft) { draftValue = newValue } }
    }

    func editDraft(_ value: ChatMentionDraft) {
        // TextField can echo the empty draft after Send. Counting that as an
        // edit would prevent recovery if memory pressure stops the reply.
        guard value != draftValue else { return }
        if value.text.utf8.contains(UInt8(ascii: "@")) || draftValue.text.utf8.contains(UInt8(ascii: "@")) {
            mentionDraft = value
        } else {
            draftValue = value
        }
    }

    var hasDraftText: Bool { draftKind != .empty }
    var canSubmitMemoryRequest: Bool {
        draftKind == .memory && !isResponding && !isImportingAttachments && attachments.isEmpty
    }

    private(set) var attachments: [ChatAttachment] = [] { didSet { schedulePreferences() } }
    private(set) var isImportingAttachments = false
    var draft: String {
        get { mentionDraft.text }
        set { mentionDraft.updateText(newValue) }
    }
    private(set) var messages: [ChatMessage] = []
    private(set) var isResponding = false
    private(set) var isReady = false
    private(set) var isPaging = false
    private(set) var hasOlder = false
    private(set) var hasNewer = false
    private(set) var windowRevision = 0
    private(set) var workRevision = 0
    var workSource: ChatWork.Source?
    private enum ChatError {
        case message(String)
        case unavailableProjectFolder
        case unsupportedPhotos
    }
    private var displayedError: ChatError?
    var error: String? {
        get {
            switch displayedError {
            case .message(let message): return message
            case .unavailableProjectFolder: return "Project folder unavailable. Choose another folder in Project Settings."
            case .unsupportedPhotos where hasUnsupportedPhotos:
                return "This model accepts text. Choose a model that supports images or remove the photos."
            default: return nil
            }
        }
        set { displayedError = newValue.map(ChatError.message) }
    }
    var selectedModel: ChatModelOption? {
        didSet {
            if oldValue?.id != selectedModel?.id { computerWindow = nil }
        }
    }
    private(set) var computerWindow: ComputerWindow?
    private var hanchoSupportsTools: Bool? {
        guard let running = appSettings?.hanchoModel(), running.id == selectedModel?.id else { return nil }
        return running.supportsTools
    }

    private var historyFormat: ChatRepository.HistoryFormat {
        guard let hanchoSupportsTools else { return .standard }
        return hanchoSupportsTools ? .textAndTools : .textOnly
    }

    var computerUseEnabled: Bool { hanchoSupportsTools != false && appSettings?.disabledToolGroups.contains(.computer) != true }

    func shareWindow(_ window: ComputerWindow) {
        guard computerUseEnabled, selectedModel != nil, !isResponding else { return }
        computerWindow = window
    }

    func removeWindow() {
        guard computerWindow != nil else { return }
        computerWindow = nil
        if isResponding { stopByUser() }
    }
    var effort: ChatReasoningEffort = .medium { didSet { schedulePreferences() } }
    var speed: ChatSpeed = .standard { didSet { schedulePreferences() } }
    var responseTokens: Int?
    private(set) var activity: ChatTurnActivity?
    var startupActivity: ChatTurnActivity? { isStartingTurn ? activity : nil }
    private var lastContextUsage: ChatContextUsage?
    private(set) var activeTools: [ChatToolActivity] = []
    private(set) var integrationApproval: IntegrationApproval?
    private(set) var research: WebResearch?
    private(set) var referencedPage: BrowserPage?
    private let instructions: String?
    private(set) var project: FritzProject?
    var projectID: UUID { project?.id ?? ChatRepository.standaloneID }
    var chatInstructions: String? {
        if let instructions { return instructions }
        if let project, !project.instructions.isEmpty { return project.instructions }
        return appSettings?.defaultInstructions
    }

    func applyProject(_ value: FritzProject) {
        let folderChanged = project?.folder != value.folder
        project = value
        if case .unavailableProjectFolder = displayedError {
            displayedError = nil
        } else if !folderChanged {
            return
        }
        contextFolder = nil
        if let folder = value.folder {
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                displayedError = .unavailableProjectFolder
                return
            }
            contextFolder = folder
        }
    }

    // Context changes last only for this visit. The project folder is restored on reopen.
    var contextFolder: URL? {
        didSet {
            if contextFolder != oldValue {
                folderInstructions = nil
                nestedInstructions = []
            }
        }
    }

    var isProjectFolder: Bool {
        contextFolder != nil && contextFolder?.path == project?.folder?.path
    }

    var folderInstructions: String?
    private(set) var nestedInstructions: [NestedInstructionRead] = []
    var historyEdits = ContextHistoryEdits()
    var orchestrationSetup: OrchestrationSetup? {
        project?.configuration.orchestration
    }

    var contextOptions: ChatContextOptions {
        let textOnly = hanchoSupportsTools == false
        let setup = orchestrationSetup
        let workers = !textOnly && (setup.map { $0.workers && $0.routing.available(in: appSettings?.workerModels() ?? []) } ?? false)
        return ChatContextOptions(globalChat: project == nil, instructions: chatInstructions, compactionInstructions: appSettings?.compactionInstructions,
                           harness: appSettings?.harness ?? HarnessSettings(),
                           includeMemories: appSettings?.includeMemories ?? true,
                           openUI: isOpenUIEnabled ? appSettings?.openUIInstructions : nil,
                           decisionModel: appSettings?.decisionModel ?? AppSettings.automaticDecisionModel,
                           disabled: textOnly ? Set(ChatToolGroup.allCases) : appSettings?.disabledToolGroups ?? AppSettings.defaultDisabledToolGroups,
                           computerWindowID: computerWindow?.id,
                           workerAgentsEnabled: workers, workerRouting: setup?.routing ?? WorkerRouting(),
                           skills: textOnly ? [] : appSettings?.activeSkills(for: setup) ?? [], folder: textOnly ? nil : contextFolder,
                           isProjectFolder: !textOnly && isProjectFolder, folderInstructions: textOnly ? nil : folderInstructions,
                           promptSections: appSettings?.promptSections ?? [:],
                           toolDescriptions: appSettings?.toolDescriptions ?? [:], historyEdits: historyEdits)
    }

    private func contextKey(_ model: ChatModelOption, harness: HarnessSettings) -> String? {
        guard harness.automaticCompaction, let id = model.connectionID else { return nil }
        return "\(id.uuidString)/\(model.modelID)/\(harness.contextTokens)/\(harness.reserveTokens)/\(harness.keepRecentTokens)"
    }

    func previewContext(prompt: String) async throws -> [ContextMessage] {
        guard let model = selectedModel else { return [] }
        let key = contextKey(model, harness: appSettings?.harness ?? HarnessSettings())
        return try await repository.previewContext(thread: threadID, prompt: prompt, attachments: attachments,
                                                   model: model, contextKey: key, historyFormat: historyFormat)
    }
    let agent: AgentClient
    let repository: ChatRepository
    let threadID: UUID

    @ObservationIgnored var onFirstPrompt: (() -> Void)?
    @ObservationIgnored var onIdle: (() -> Void)?
    @ObservationIgnored private var loadedPreferences = ChatPreferences()
    @ObservationIgnored private var savedPreferences = ChatPreferences()
    @ObservationIgnored private var preferenceTask: Task<Void, Never>?
    @ObservationIgnored private var attachmentTask: Task<Void, Never>?
    @ObservationIgnored private var responseTask: Task<Void, Never>?
    @ObservationIgnored private var responseModel: LocalChatRuntime.Run?
    @ObservationIgnored private var requestID: UUID?
    private enum StopReason { case user, automatic }
    @ObservationIgnored private var stopReason: StopReason?
    private var stopRequested: Bool { stopReason != nil }
    private var isStartingTurn = false
    @ObservationIgnored private var pendingText = ""
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var activeMessage: ChatMessage?
    @ObservationIgnored private var responseUsage = ChatUsage()
    @ObservationIgnored private var loadGeneration = 0
    private var storageFailure = false
    private let modelCatalog: RemoteModelCatalog
    private let appSettings: AppSettings?
    var memoryGeneration: MemoryGeneration? { appSettings?.memoryGeneration }
    private let localChat: LocalChatRuntime

    init(agent: AgentClient, repository: ChatRepository, threadID: UUID,
         instructions: String? = nil, modelCatalog: RemoteModelCatalog? = nil, appSettings: AppSettings? = nil,
         localChat: LocalChatRuntime? = nil) {
        self.agent = agent
        self.repository = repository
        self.threadID = threadID
        self.instructions = instructions
        self.modelCatalog = modelCatalog ?? RemoteModelCatalog()
        self.appSettings = appSettings
        self.localChat = localChat ?? LocalChatRuntime(agent: agent)
    }

    func restore() async {
        guard !isReady else { return }
        do {
            let preferences = try await repository.preferences(for: threadID) ?? ChatPreferences()
            let page = try await repository.transcript(threadID)
            loadedPreferences = preferences
            savedPreferences = preferences
            mentionDraft = preferences.mentionDraft ?? ChatMentionDraft(text: preferences.draft)
            attachments = preferences.attachments ?? []
            effort = preferences.effort
            speed = preferences.speed
            setLatest(page)
            lastContextUsage = page.lazy.compactMap(\.contextUsage).first
            isReady = true
        } catch { self.error = "Could not restore the conversation: \(error.localizedDescription)" }
    }

    var activeEntryID: UUID? { isResponding ? requestID : nil }
    var hasPendingWork: Bool { isResponding || isImportingAttachments }
    var isOpenUIEnabled: Bool { appSettings?.isOpenUIEnabled == true }

    private var residentModel: LocalChatRuntime.Run? {
        guard let selectedModel, selectedModel.provider == .fritz,
              let run = localChat.current, run.status.id == selectedModel.modelID else { return nil }
        return run
    }

    var localModelStatus: LocalModelStatus? { residentModel?.status }

    var runningLocalModelID: String? {
        guard let run = localChat.current, run.isLoaded else { return nil }
        return run.status.id
    }

    var contextUsage: ChatContextUsage? {
        guard let selectedModel else { return nil }
        let usage = lastContextUsage?.modelID == selectedModel.id ? lastContextUsage : nil
        guard selectedModel.provider == .fritz else { return usage }
        guard let residentModel, residentModel.isLoaded, let tokens = residentModel.contextTokens, tokens > 0 else { return nil }
        if let usage, usage.total == Int(tokens) { return usage }
        return ChatContextUsage(modelID: selectedModel.id, used: 0, total: Int(tokens), estimated: false)
    }

    var canSend: Bool {
        isReady && !storageFailure && !isImportingAttachments
            && (draftKind == .message || draftKind == .memory || !attachments.isEmpty)
            && selectedModel?.connectionID != nil && agent.isRunning && !isResponding
    }

    private var hasUnsupportedPhotos: Bool {
        (selectedModel?.provider == .fritz || hanchoSupportsTools != nil) && attachments.contains { $0.image != nil }
    }

    func addAttachments(_ urls: [URL]) {
        guard isReady, !urls.isEmpty, !isResponding, !isImportingAttachments else { return }
        isImportingAttachments = true
        error = nil
        attachmentTask = Task {
            defer {
                isImportingAttachments = false
                attachmentTask = nil
                onIdle?()
            }
            var failures: [String] = []
            for url in urls {
                guard !Task.isCancelled else { return }
                guard attachments.count < ChatAttachment.maximumCount else {
                    failures.append("You can attach up to \(ChatAttachment.maximumCount) files per message.")
                    break
                }
                do {
                    let file = try await ChatAttachment.read(url)
                    try Task.checkCancellation()
                    let candidate = attachments + [file]
                    try setAttachments(candidate)
                } catch is CancellationError {
                    return
                } catch {
                    failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
                if failures.count >= ChatAttachment.maximumCount { break }
            }
            if !Task.isCancelled {
                error = failures.isEmpty ? nil : failures.joined(separator: "\n")
                _ = await savePreferences()
            }
        }
    }

    private func setAttachments(_ candidate: [ChatAttachment]) throws {
        let message = try ContextMessage.user("", attachments: candidate)
        guard try JSONEncoder().encode(message).count <= ChatAttachment.maximumWireBytes else {
            throw AgentFailure(message: "The combined attachments are too large. Remove a file and try again.")
        }
        attachments = candidate
    }

    func editAttachment(_ file: ChatAttachment, text: String) throws {
        guard !hasPendingWork, let index = attachments.firstIndex(of: file), case .text = file.payload else {
            throw AgentFailure(message: "The attachment is no longer available to edit.")
        }
        guard text.utf8.count <= ChatAttachment.maximumTextBytes else {
            throw AgentFailure(message: "Shorten the attachment to 128 KiB or less.")
        }
        var candidate = attachments
        candidate[index] = ChatAttachment(id: file.id, name: file.name, payload: .text(text))
        try setAttachments(candidate)
    }

    func removeAttachment(_ id: UUID) {
        guard !isResponding else { return }
        attachments.removeAll { $0.id == id }
    }

    func synchronizeModel(models: [ChatModelOption], defaultModel: ChatModelOption? = nil) {
        guard !isResponding else { return }
        var choice = loadedPreferences
        if choice.modelID == nil {
            do {
                if let saved = try appSettings?.projectModel(for: projectID) {
                    choice = saved
                } else if let defaultModel {
                    select(defaultModel, restoring: true)
                    return
                }
            } catch {
                self.error = "Could not load the saved chat model: \(error.localizedDescription)"
                return
            }
        }
        if let provider = choice.connectionID, let model = choice.modelID,
           let saved = models.first(where: { $0.connectionID == provider && $0.modelID == model }) {
            select(saved, restoring: true)
        } else {
            selectedModel = nil
        }
    }

    func select(_ model: ChatModelOption, restoring: Bool = false) {
        guard model.category == .llm, !isResponding else { return }
        let initial = loadedPreferences.modelID == nil
        let changed = loadedPreferences.modelID != model.modelID || loadedPreferences.connectionID != model.connectionID
        selectedModel = model
        loadedPreferences.connectionID = model.connectionID
        loadedPreferences.modelID = model.modelID
        if changed || !model.capabilities.reasoningEfforts.contains(effort) {
            effort = model.defaultReasoning ?? .medium
        }
        if initial || !model.capabilities.supportedSpeeds.contains(speed) { speed = model.defaultSpeed }
        if !restoring, model.connectionID != nil {
            do { try appSettings?.rememberModel(model, for: projectID) }
            catch { self.error = "Could not save the chat model: \(error.localizedDescription)" }
        }
        schedulePreferences()
    }

    func startLocalModel() {
        guard let model = selectedModel, model.provider == .fritz, model.connectionID != nil,
              agent.isRunning, !isResponding else { return }
        localChat.confirmStart(model.modelID, name: model.displayName) { [weak self] in
            self?.startLocalModel(model)
        }
    }

    private func startLocalModel(_ model: ChatModelOption) {
        guard selectedModel?.id == model.id, let connectionID = model.connectionID,
              agent.isRunning, !isResponding else { return }
        error = nil
        let run = loadLocalModel(model, connectionID: connectionID, harness: appSettings?.harness ?? HarnessSettings())
        Task { [weak self] in
            do {
                try await run.waitUntilLoaded(UUID())
            } catch is CancellationError {
            } catch {
                guard let self, !isResponding else { return }
                handleStartupFailure(error, model: model)
            }
        }
    }

    private func loadLocalModel(_ model: ChatModelOption, connectionID: UUID,
                                harness: HarnessSettings) -> LocalChatRuntime.Run {
        localChat.start(model, connectionID: connectionID, harness: harness,
                        quantized: appSettings?.quantizedKVCacheModelIDs.contains(model.modelID) == true)
    }

    private func handleStartupFailure(_ error: any Error, model: ChatModelOption) {
        guard selectedModel?.id == model.id else { return }
        self.error = error.localizedDescription
    }

    func stopLocalModel() {
        guard let residentModel else { return }
        if isResponding { stopByUser() }
        localChat.stop(residentModel.status.id)
    }

    func send(resolveMentions: ((ChatMentionDraft) -> BrowserToolScope)? = nil,
              calendar: CalendarAccess? = nil, integrations: DesktopIntegrations? = nil) {
        guard canSend, let model = selectedModel, validateAttachments() else { return }
        if model.provider == .fritz {
            localChat.confirmStart(model.modelID, name: model.displayName) { [weak self] in
                guard self?.selectedModel?.id == model.id else { return }
                self?.sendTurn(resolveMentions: resolveMentions,
                               calendar: calendar, integrations: integrations)
            }
        } else {
            sendTurn(resolveMentions: resolveMentions,
                     calendar: calendar, integrations: integrations)
        }
    }

    private func sendTurn(resolveMentions: ((ChatMentionDraft) -> BrowserToolScope)?,
                          calendar: CalendarAccess?, integrations: DesktopIntegrations?) {
        let options = contextOptions
        let calendarScope = options.disabled.contains(.calendar) ? nil : calendar?.scope()
        guard canSend, let model = selectedModel, let connectionID = model.connectionID,
              validateAttachments() else { return }
        error = nil
        responseTokens = nil
        activity = .status("Starting…")
        responseUsage = ChatUsage()
        activeTools = []
        pendingText = ""
        stopReason = nil
        let harness = options.harness
        let decisionModel = options.decisionModel
        let memorySession = appSettings?.automaticMemories == true ? memoryGeneration?.session : nil
        let originalDraft = mentionDraft
        let originalAttachments = attachments
        let format = historyFormat
        let browserScope = resolveMentions?(originalDraft)
        let webResearch = WebResearch(engine: appSettings?.webSearchEngine ?? .duckDuckGo)
        var committedPreferences = preferences
        committedPreferences.draft = ""
        committedPreferences.mentionDraft = nil
        committedPreferences.attachments = nil
        let turn = UUID()
        requestID = turn
        isResponding = true
        isStartingTurn = true
        preferenceTask?.cancel()
        let run = model.provider == .fritz
            ? loadLocalModel(model, connectionID: connectionID, harness: harness)
            : nil
        responseModel = run
        if run?.status.phase == .starting { activity = .status("Loading model…") }
        responseTask = Task {
            let started = Date()
            turnStarted = started
            var complete = false
            var persisted = false
            var clearedRevision: Int?
            var turnFailure: String?
            var turnContextUsage: ChatContextUsage?
            do {
                if let run {
                    if stopRequested { throw CancellationError() }
                    try await run.waitUntilLoaded(turn)
                    activity = .status("Starting…")
                }
                if let preferenceTask { await preferenceTask.value }
                if let run {
                    if stopRequested { throw CancellationError() }
                    try run.requireLoaded()
                }
                let prompt = (browserScope?.prompt ?? originalDraft.text).trimmingCharacters(in: .whitespacesAndNewlines)
                let contextKey = contextKey(model, harness: harness)
                let prepared = try await repository.beginTurn(thread: threadID, turn: turn, prompt: prompt,
                    preferences: committedPreferences, model: model, contextKey: contextKey,
                    attachments: originalAttachments, historyEdits: options.historyEdits, historyFormat: format)
                persisted = true
                workRevision += 1
                savedPreferences = committedPreferences
                if mentionDraft == originalDraft {
                    mentionDraft = ChatMentionDraft()
                    clearedRevision = draftRevision
                }
                attachments = []
                isStartingTurn = false
                schedulePreferences()
                let user = ChatMessage(id: prepared.user, sequence: prepared.sequence, role: "user",
                                       content: ChatRepository.prefix(prompt, bytes: ChatRepository.previewBytes),
                                       hasMoreBody: prompt.utf8.count > ChatRepository.previewBytes,
                                       attachmentNames: originalAttachments.map(\.name))
                let assistant = ChatMessage(id: turn, sequence: prepared.sequence + 1, role: "assistant",
                                            content: "", isComplete: false)
                activeMessage = assistant
                loadGeneration += 1
                if hasNewer { setLatest(try await repository.transcript(threadID)) }
                else {
                    messages.append(contentsOf: [user, assistant])
                    trimFromStart()
                }
                onFirstPrompt?()
                if !stopRequested {
                    let integrationScope = options.disabled.contains(.integrations) ? nil : await integrations?.scope(folder: options.folder)
                    try Task.checkCancellation()
                    guard !stopRequested else { throw CancellationError() }
                    var params = try options.parameters(model: model, messages: prepared.context, browser: browserScope,
                                                        calendar: calendarScope, integrations: integrationScope)
                    var contextParams = harness.requestParameters
                    contextParams["hasPreviousSummary"] = prepared.hasPreviousSummary
                    if let context = model.context, context.source == .provider {
                        contextParams["reportedContext"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(context))
                    }
                    params["context"] = contextParams
                    if model.capabilities.supportsReasoningEffort { params["effort"] = effort.rawValue }
                    if model.capabilities.supportsSpeed { params["speed"] = speed.rawValue }
                    if let run {
                        try run.beginTurn(turn)
                        params["localSessionId"] = run.id.uuidString
                    }
                    var usedCalendar = false
                    for try await data in agent.stream(method: "chat", params: params, id: turn.uuidString) {
                        if stopRequested { break }
                        let event = try JSONDecoder().decode(AgentEvent.self, from: data)
                        if event.type == "host_tool_call", let callID = event.toolCallId {
                            let task = Task {
                                let result: [String: Any]
                                if event.name == "load_skill" {
                                    result = options.loadSkill(event.details)
                                } else if event.name == "ask_user", !options.disabled.contains(.questions) {
                                    result = await askUser(event.details, entryID: turn)
                                } else if event.name == "search_past_chats", !options.disabled.contains(.history) {
                                    result = await repository.searchPastChats(event.details, excluding: threadID)
                                } else if event.name == "search_this_chat" {
                                    if options.canSearchThisChat(prepared.context) {
                                        result = await repository.searchThisChat(event.details, thread: threadID, before: prepared.sequence)
                                    } else {
                                        result = ["error": "Search in this chat is unavailable for this turn."]
                                    }
                                } else if let name = event.name, let tool = ProjectTool(rawValue: name) {
                                    if options.canInspectProjects {
                                        result = await repository.projectTool(tool, details: event.details, from: threadID)
                                    } else {
                                        result = ["error": "Project inspection is disabled for this chat."]
                                    }
                                } else if event.name == "read_calendar_events" {
                                    if usedCalendar {
                                        result = ["error": "Calendar already returned the events for this message."]
                                    } else if let calendar, let calendarScope {
                                        result = await calendar.read(event.details, scope: calendarScope)
                                        usedCalendar = result["events"] != nil
                                    } else {
                                        result = ["error": "Calendar is disabled for this message."]
                                    }
                                } else if !options.disabled.contains(.web), let name = event.name, let tool = WebResearch.Tool(rawValue: name) {
                                    referencedPage = nil
                                    research = webResearch
                                    result = await webResearch.execute(tool, details: event.details)
                                } else if let name = event.name, let tool = ComputerTool(rawValue: name) {
                                    if computerUseEnabled, !options.disabled.contains(.computer),
                                       let window = computerWindow, window.id == options.computerWindowID {
                                        result = await tool.execute(event.details, in: window) { approval in
                                            let approved = await self.requestInput(approval, entryID: turn) != nil
                                            return approved && self.computerUseEnabled && self.computerWindow === window
                                        }
                                    } else {
                                        result = ["error": "No window is shared for this message."]
                                    }
                                } else if let name = event.name, let tool = DesktopIntegrations.Tool(rawValue: name),
                                          let integrations, let integrationScope {
                                    result = await integrations.execute(tool, details: event.details, scope: integrationScope) { approval in
                                        return await self.requestInput(approval, entryID: turn) != nil
                                    }
                                } else if !options.disabled.contains(.browser) {
                                    result = await browserScope?.execute(event) { page in
                                        research = nil
                                        referencedPage = page
                                    } ?? ["error": "Mention a live browser tab to use browser tools."]
                                } else {
                                    result = ["error": "The tool is disabled for this message."]
                                }
                                try Task.checkCancellation()
                                try agent.replyToHostTool(requestID: turn.uuidString, callID: callID, result: result)
                            }
                            hostToolTask = task
                            defer { hostToolTask = nil }
                            try await task.value
                        } else if event.type == "context_compacted", let contextKey, let summary = event.summary {
                            let receipt = try JSONDecoder().decode(CompactionReceipt.self, from: data)
                            // A summary derived from temporary edits must not become permanent history.
                            if options.historyEdits.isEmpty, receipt.prefixMessages > 0,
                               receipt.prefixMessages < prepared.context.count,
                               prepared.context[receipt.prefixMessages].role == "user",
                               let through = prepared.context[receipt.prefixMessages].sequence {
                                try await repository.saveContextSummary(thread: threadID, key: contextKey,
                                                                        through: through - 1, summary: summary)
                            }
                        } else if event.type == "context_usage", let used = event.usedContextTokens,
                                  let total = event.contextTokens, total > 0 {
                            let usage = ChatContextUsage(modelID: model.id, used: used, total: total,
                                                         estimated: event.estimated ?? true)
                            turnContextUsage = usage
                            lastContextUsage = usage
                        } else {
                            try await handle(event, data: data, turn: turn, model: model)
                            if let folder = options.folder, folder == contextFolder,
                               let read = NestedInstructionRead(event: event, turn: turn) {
                                if let index = nestedInstructions.firstIndex(where: { $0.path == read.path }) {
                                    nestedInstructions[index] = read
                                } else {
                                    nestedInstructions.append(read)
                                }
                            }
                        }
                    }
                    complete = !stopRequested && activeMessage?.content.isEmpty == false
                    if !stopRequested && !complete {
                        turnFailure = "The provider returned an empty response. Try another model."
                    }
                }
            } catch is CancellationError where model.provider == .fritz && !persisted {
            } catch {
                if !persisted {
                    handleStartupFailure(error, model: model)
                } else if !stopRequested {
                    turnFailure = error.localizedDescription
                    if model.provider == .fritz, (error as? AgentFailure)?.memoryPressure == true,
                       activeMessage?.content.isEmpty != false, pendingText.isEmpty, activeTools.isEmpty,
                       draftRevision == clearedRevision, mentionDraft == ChatMentionDraft(), attachments.isEmpty {
                        mentionDraft = originalDraft
                        attachments = originalAttachments
                    }
                    agent.cancel(turn.uuidString)
                }
            }
            research = nil
            referencedPage = nil
            computerWindow = nil
            run?.endTurn(turn)
            responseModel = nil
            isStartingTurn = false
            flushTask?.cancel()
            if let flushTask { await flushTask.value }
            flushTask = nil
            if persisted {
                let elapsed = max(0, Date().timeIntervalSince(started))
                let usage = modelCatalog.summary(usage: responseUsage, provider: model.provider,
                    modelID: model.modelID, modelName: model.displayName, speed: committedPreferences.speed)
                let wasStoppedByUser = !complete && stopReason == .user
                let steps = ChatOrchestration(activities: activeTools, isActive: false, wasStopped: wasStoppedByUser)
                    .steps(in: .init(isComplete: complete, wasStopped: wasStoppedByUser, didFail: turnFailure != nil))
                let orchestration = steps.isEmpty ? nil : steps.summary
                let terminal = TurnMetadata(complete: complete, provider: model.provider, modelID: model.modelID,
                                            elapsedTime: elapsed, usageSummary: usage,
                                            wasStoppedByUser: wasStoppedByUser ? true : nil,
                                            contextUsage: complete ? turnContextUsage : nil,
                                            failureMessage: turnFailure, orchestration: orchestration)
                do {
                    try await flush(turn: turn, terminal: terminal)
                } catch {
                    complete = false
                    storageFailure = true
                    self.error = "Could not save the response: \(error.localizedDescription) Quit and reopen Fritz to recover the saved part."
                }
                activeMessage?.isComplete = complete
                activeMessage?.wasStoppedByUser = wasStoppedByUser
                activeMessage?.elapsedTime = elapsed
                activeMessage?.usageSummary = usage
                activeMessage?.failureMessage = turnFailure
                activeMessage?.orchestration = orchestration
                publishActive()
                if complete, !stopRequested, let memorySession, let memoryGeneration,
                   memoryGeneration.session == memorySession, originalDraft.references.isEmpty {
                    memoryGeneration.enqueue(originalDraft.text, agent: agent, model: decisionModel)
                }
            }
            activeMessage = nil
            activeTools = []
            isResponding = false
            workRevision += 1
            requestID = nil
            activity = nil
            responseTask = nil
            schedulePreferences()
            onIdle?()
        }
    }

    private func validateAttachments() -> Bool {
        if hasUnsupportedPhotos {
            displayedError = .unsupportedPhotos
            return false
        }
        return true
    }

    @ObservationIgnored private var turnStarted: Date?
    @ObservationIgnored private var hostToolTask: Task<Void, Error>?
    @ObservationIgnored private var approvalContinuation: CheckedContinuation<String?, Never>?
    @ObservationIgnored private var approvalTimeout: Task<Void, Never>?

    private func askUser(_ details: String?, entryID: UUID) async -> [String: Any] {
        guard let details, let args = try? JSONDecoder().decode([String: String].self, from: Data(details.utf8)),
              let question = args["question"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !question.isEmpty, question.unicodeScalars.count <= 1000 else {
            return ["error": "Supply one question of at most 1000 characters."]
        }
        let approval = IntegrationApproval(title: "Question from Fritz", destination: "", content: question, action: "Answer")
        guard let answer = await requestInput(approval, entryID: entryID) else {
            return ["error": "The user did not answer. Do not repeat the question in this turn."]
        }
        return ["answer": answer]
    }

    private func requestInput(_ approval: IntegrationApproval, entryID: UUID) async -> String? {
        guard !Task.isCancelled, !stopRequested, approvalContinuation == nil,
              agent.hasPendingRequest(entryID.uuidString) else { return nil }
        return await withCheckedContinuation { continuation in
            approvalContinuation = continuation
            integrationApproval = approval
            approvalTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(45)) } catch { return }
                self?.resolveIntegration(approval.id, approved: false, interrupted: true)
            }
        }
    }

    func resolveIntegration(_ id: UUID, approved: Bool, interrupted: Bool = false, answer: String? = nil) {
        guard let approval = integrationApproval, approval.id == id else { return }
        if approved, approval.isQuestion {
            guard let answer, !answer.isEmpty, answer.utf8.count <= 8_000 else { return }
        }
        let isTurnPending = requestID.map { agent.hasPendingRequest($0.uuidString) } ?? false
        let interrupted = interrupted || stopRequested || !isTurnPending
        let shouldExecute = approved && !interrupted
        integrationApproval = nil
        approvalTimeout?.cancel()
        approvalTimeout = nil
        let continuation = approvalContinuation
        approvalContinuation = nil
        continuation?.resume(returning: shouldExecute ? (answer ?? "") : nil)
    }

    func stopByUser() { stop(reason: .user) }
    func stop() { stop(reason: .automatic) }

    private func stop(reason: StopReason) {
        guard let requestID, stopReason == nil else { return }
        stopReason = reason
        hostToolTask?.cancel()
        if let approval = integrationApproval { resolveIntegration(approval.id, approved: false) }
        responseModel?.cancelWait(requestID)
        agent.cancel(requestID.uuidString)
    }

    func finish() async {
        stop()
        computerWindow = nil
        attachmentTask?.cancel()
        await responseTask?.value
        _ = await savePreferences()
    }

    func clear() async {
        await finish()
        do {
            try await repository.clear(threadID)
            loadGeneration += 1
            historyEdits = ContextHistoryEdits()
            nestedInstructions = []
            setLatest([])
            workRevision += 1
            storageFailure = false
            error = nil
            responseTokens = nil
            lastContextUsage = nil
        } catch { self.error = error.localizedDescription }
    }

    func older() async {
        guard hasOlder, let cursor = messages.first?.sequence else { return }
        await page(before: cursor)
    }

    func newer() async {
        guard hasNewer, let cursor = messages.last?.sequence else { return }
        await page(after: cursor)
    }

    func latest() async {
        loadGeneration += 1
        let generation = loadGeneration
        do {
            let page = try await repository.transcript(threadID)
            guard generation == loadGeneration else { return }
            setLatest(page)
            publishActive()
        } catch { self.error = error.localizedDescription }
    }

    func reveal(_ source: ChatWork.Source) async -> Bool {
        guard !isPaging else { return false }
        if messages.contains(where: { $0.id == source.id }) { return true }
        isPaging = true
        defer { isPaging = false }
        loadGeneration += 1
        let generation = loadGeneration
        do {
            let earlier = try await repository.transcript(threadID, before: source.sequence)
            let later = try await repository.transcript(threadID, after: source.sequence - 1)
            guard generation == loadGeneration, !Task.isCancelled, later.first?.id == source.id else { return false }
            let size = ChatRepository.transcriptPageSize
            messages = Array(earlier.prefix(size).reversed()) + later.prefix(size)
            hasOlder = earlier.count > size
            hasNewer = later.count > size
            publishActive()
            windowRevision += 1
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func page(before: Int64? = nil, after: Int64? = nil) async {
        guard !isPaging else { return }
        isPaging = true
        defer { isPaging = false }
        let generation = loadGeneration
        let size = ChatRepository.transcriptPageSize
        do {
            let page = try await repository.transcript(threadID, before: before, after: after)
            guard generation == loadGeneration, !Task.isCancelled else { return }
            let windowSize = size * 3
            if before != nil {
                messages.insert(contentsOf: page.prefix(size).reversed(), at: 0)
                hasOlder = page.count > size
                if messages.count > windowSize {
                    messages.removeLast(messages.count - windowSize)
                    hasNewer = true
                }
            } else {
                messages.append(contentsOf: page.prefix(size))
                hasNewer = page.count > size
                trimFromStart()
            }
            publishActive()
            windowRevision += 1
        } catch { self.error = error.localizedDescription }
    }

    private func setLatest(_ page: [ChatMessage]) {
        let size = ChatRepository.transcriptPageSize
        messages = Array(page.prefix(size).reversed())
        hasOlder = page.count > size
        hasNewer = false
        windowRevision += 1
    }

    private func trimFromStart() {
        let cap = ChatRepository.transcriptPageSize * 3
        if messages.count > cap {
            messages.removeFirst(messages.count - cap)
            hasOlder = true
        }
    }

    private func handle(_ event: AgentEvent, data: Data, turn: UUID, model: ChatModelOption) async throws {
        switch event.type {
        case "delta":
            guard let text = event.text else { return }
            if activity != nil, text.contains(where: { !$0.isWhitespace }) { activity = nil }
            pendingText += text
            if let current = activeMessage, !current.hasMoreBody {
                let room = ChatRepository.previewBytes - current.content.utf8.count
                let visible = ChatRepository.prefix(text, bytes: max(room, 0))
                activeMessage?.content += visible
                activeMessage?.hasMoreBody = visible.utf8.count < text.utf8.count
                publishActive()
            }
            if pendingText.utf8.count >= ChatRepository.bodyChunkBytes {
                try await drainScheduledFlush(turn: turn)
            } else if flushTask == nil {
                flushTask = Task {
                    do {
                        try await Task.sleep(for: .milliseconds(500))
                        if !stopRequested { try await flush(turn: turn) }
                    } catch is CancellationError {
                    } catch {
                        self.error = "Could not save the response: \(error.localizedDescription)"
                        stop()
                    }
                    flushTask = nil
                }
            }
        case "activity":
            if let run = responseModel, let memory = event.modelMemory {
                localChat.record(memory, for: run)
            }
            activity = event.message.map(ChatTurnActivity.status)
        case "model_wait":
            activity = .waiting(since: .now)
        case "tool_start", "tool_end":
            guard let id = event.toolCallId, let name = event.name else { return }
            let current = activeTools.first { $0.id == id }
            var tool: ChatToolActivity
            if event.type == "tool_start" {
                tool = ChatToolActivity(id: id, name: name, summary: event.summary ?? name,
                                        arguments: event.historyDetails ?? event.details ?? "")
            } else {
                var record = try await repository.tool(turn, callID: id)
                    ?? ChatToolActivity(id: id, name: name, summary: current?.summary ?? name)
                record.result = event.historyDetails ?? event.details
                record.success = event.success
                record.outcome = event.workerOutcome.flatMap(ExecutionEvent.Outcome.init(rawValue:))
                record.corrected = event.corrected
                tool = record
            }
            try await drainScheduledFlush(turn: turn, tool: tool)
            if event.type == "tool_start", tool.displaySummary.workerEvent?.plan != nil, let turnStarted {
                // The plan arrives once, so ordinary replies never write this event.
                try await repository.recordEvent(ExecutionEvent(date: turnStarted, callID: id, kind: .turnStarted), turn: turn)
            }
            if tool.displaySummary.workerEvent != nil {
                tool.events = try await repository.executionEvents(turn).filter { $0.callID == id }
            }
            activeTools.updateLiveActivity(tool)
            workRevision += 1
            if event.type == "tool_start" { activity = nil }
            activeMessage?.toolCount += event.type == "tool_start" ? 1 : 0
            publishActive()
        case "usage":
            if let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let usage = object["usage"] as? [String: Any] {
                let provider = (object["provider"] as? String).flatMap(AIProviderKind.init(rawValue:))
                let call = ChatUsageCall(provider: provider ?? model.provider, rawUsage: usage,
                                         routedModelID: object["modelId"] as? String)
                responseUsage.append(call)
                if object["executionCallId"] == nil, (provider ?? model.provider) == .fritz,
                   call.routedModel == nil || call.routedModel?.modelID == model.modelID {
                    responseModel?.recordUsage(call, timing: usage["local_timing"] as? [String: Any])
                }
                if let id = object["executionCallId"] as? String,
                   activeTools.contains(where: { $0.id == id && $0.workerEvent != nil && $0.success == nil }) {
                    let summary = modelCatalog.summary(usage: ChatUsage(calls: [call]), provider: model.provider,
                        modelID: model.modelID, modelName: model.displayName, speed: speed)
                    let kind = ExecutionEvent.Kind.usage(model: object["modelId"] as? String ?? model.modelID,
                        tokens: call.reported ? call.totalTokens : nil, costUSD: summary.costUSD)
                    let usageEvent = ExecutionEvent(callID: id, kind: kind)
                    try await repository.recordEvent(usageEvent, turn: turn)
                    if let index = activeTools.firstIndex(where: { $0.id == id }) {
                        activeTools[index].events.append(usageEvent)
                        publishActive()
                    }
                }
                responseTokens = Int(clamping: responseUsage.knownTokens)
                if activeTools.contains(where: { $0.workerEvent != nil }) {
                    activeMessage?.usageSummary = modelCatalog.summary(usage: responseUsage, provider: model.provider,
                        modelID: model.modelID, modelName: model.displayName, speed: speed)
                    publishActive()
                }
            }
        default:
            break
        }
    }

    private func drainScheduledFlush(turn: UUID, tool: ChatToolActivity? = nil) async throws {
        flushTask?.cancel()
        if let flushTask { await flushTask.value }
        try await flush(turn: turn, tool: tool)
    }

    private func flush(turn: UUID, tool: ChatToolActivity? = nil, terminal: TurnMetadata? = nil) async throws {
        let text = pendingText
        pendingText = ""
        do { try await repository.checkpoint(turn: turn, text: text, tool: tool, terminal: terminal) }
        catch {
            pendingText = text + pendingText
            throw error
        }
    }

    private func publishActive() {
        if let activeMessage, let index = messages.lastIndex(where: { $0.id == activeMessage.id }) {
            messages[index] = activeMessage
        }
    }

    var newChatPreferences: ChatPreferences {
        ChatPreferences(connectionID: loadedPreferences.connectionID, modelID: loadedPreferences.modelID,
                        effort: effort, speed: speed)
    }

    private var preferences: ChatPreferences {
        ChatPreferences(draft: draft, mentionDraft: mentionDraft.references.isEmpty ? nil : mentionDraft,
                        attachments: attachments.isEmpty ? nil : attachments,
                        connectionID: loadedPreferences.connectionID, modelID: loadedPreferences.modelID,
                        effort: effort, speed: speed)
    }

    private func schedulePreferences() {
        guard isReady, !isStartingTurn else { return }
        preferenceTask?.cancel()
        preferenceTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(300))
                _ = await writePreferences()
            } catch {}
        }
    }

    @discardableResult func savePreferences() async -> Bool {
        preferenceTask?.cancel()
        if let preferenceTask { await preferenceTask.value }
        if isStartingTurn { return true } // The in-flight send owns this draft until commit.
        return await writePreferences()
    }

    private func writePreferences() async -> Bool {
        guard isReady, !isStartingTurn else { return true }
        let value = preferences
        guard value != savedPreferences else { return true }
        do {
            try await repository.save(preferences: value, for: threadID)
            savedPreferences = value
            return true
        } catch {
            self.error = "Could not save thread settings: \(error.localizedDescription)"
            return false
        }
    }
}

enum FritzPaths {
    @MainActor static var data: URL { LegacyProfiles.shared.current.directory(in: root) }

    // An explicit data override always isolates both stores, including tests.
    static var configurationRoot: URL? {
        guard ProcessInfo.processInfo.environment["FRITZ_DATA_DIR"] == nil,
              let path = Bundle.main.object(forInfoDictionaryKey: "FritzConfigurationDirectory") as? String
        else { return nil }
        return URL(fileURLWithPath: NSString(string: path).expandingTildeInPath)
    }

    static var root: URL {
        if let configured = ProcessInfo.processInfo.environment["FRITZ_DATA_DIR"]
            ?? Bundle.main.object(forInfoDictionaryKey: "FritzDataDirectory") as? String {
            return URL(fileURLWithPath: NSString(string: configured).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Fritz/Data")
    }
}
