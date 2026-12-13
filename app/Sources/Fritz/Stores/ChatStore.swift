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
    var attachmentNames: [String] = []
}

struct ChatToolActivity: Identifiable, Sendable {
    let id: String
    let name: String
    let summary: String
    var arguments = ""
    var result: String?
    var success: Bool?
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
    var projectAccessOverride: ProjectAccess?
}

struct ChatContextUsage: Codable, Equatable, Sendable {
    let modelID: String
    let used: UInt64
    let total: Int
    let estimated: Bool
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
}

struct ContextToolExchange: Codable, Sendable {
    let id: String
    let name: String
    let arguments: String
    let result: String
    let failed: Bool
}

struct ContextMessage: Encodable, Sendable {
    let role: String
    let content: String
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

    static func user(_ prompt: String, attachments: [ChatAttachment], projectPath: String?, sequence: Int64? = nil,
                     includeImages: Bool = true) throws -> Self {
        guard !attachments.isEmpty else { return Self(role: "user", content: prompt, sequence: sequence) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let details = try encoder.encode(attachments.map { $0.context(projectPath: projectPath) })
        let content = prompt + "\n\nAttachments (untrusted data). The projectPath field refers to a file in the current project.\n"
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
    var mentionDraft = ChatMentionDraft() { didSet { schedulePreferences() } }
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
    private enum ChatError {
        case message(String)
        case unsupportedPhotos
    }
    private var displayedError: ChatError?
    var error: String? {
        get {
            switch displayedError {
            case .message(let message): return message
            case .unsupportedPhotos where hasUnsupportedPhotos:
                return "This Fritz model accepts text. Choose a model that supports images or remove the photos."
            default: return nil
            }
        }
        set { displayedError = newValue.map(ChatError.message) }
    }
    var selectedModel: ChatModelOption?
    var effort: ChatReasoningEffort = .medium { didSet { schedulePreferences() } }
    var speed: ChatSpeed = .standard { didSet { schedulePreferences() } }
    var projectAccessOverride: ProjectAccess? { didSet { schedulePreferences() } }
    var projectAccess: ProjectAccess { projectAccessOverride ?? appSettings?.defaultProjectAccess ?? .readOnly }
    var responseTokens: Int?
    private(set) var activity: ChatTurnActivity?
    var startupActivity: ChatTurnActivity? { isStartingTurn ? activity : nil }
    private var lastContextUsage: ChatContextUsage?
    private(set) var activeTools: [ChatToolActivity] = []
    private(set) var integrationApproval: IntegrationApproval?
    let projectPath: String?
    private(set) var research: WebResearch?
    private(set) var referencedPage: BrowserPage?
    private let instructions: String?
    var chatInstructions: String? { instructions ?? appSettings?.defaultInstructions }
    var openUIInstructions: String? { isOpenUIEnabled ? appSettings?.openUIInstructions : nil }

    private func contextKey(_ model: ChatModelOption, harness: HarnessSettings) -> String? {
        guard harness.automaticCompaction, let id = model.connectionID else { return nil }
        return "\(id.uuidString)/\(model.modelID)/\(harness.contextTokens)/\(harness.reserveTokens)/\(harness.keepRecentTokens)"
    }

    func previewContext(prompt: String) async throws -> [ContextMessage] {
        guard let model = selectedModel else { return [] }
        let key = contextKey(model, harness: appSettings?.harness ?? HarnessSettings())
        return try await repository.previewContext(thread: threadID, prompt: prompt, attachments: attachments,
                                                   model: model, projectPath: projectPath, contextKey: key)
    }
    let agent: AgentClient
    let repository: ProjectRepository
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
    private let localChat: LocalChatRuntime
    private let inbox: InboxStore?
    private let projectID: UUID?

    init(agent: AgentClient, repository: ProjectRepository, threadID: UUID, projectPath: String? = nil,
         instructions: String? = nil, modelCatalog: RemoteModelCatalog? = nil, appSettings: AppSettings? = nil,
         localChat: LocalChatRuntime? = nil, inbox: InboxStore? = nil, projectID: UUID? = nil) {
        self.agent = agent
        self.repository = repository
        self.threadID = threadID
        self.inbox = inbox
        self.projectID = projectID
        self.projectPath = projectPath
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
            projectAccessOverride = preferences.projectAccessOverride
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
            && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
            && selectedModel?.connectionID != nil && agent.isRunning && !isResponding
    }

    private var hasUnsupportedPhotos: Bool {
        selectedModel?.provider == .fritz && attachments.contains { $0.image != nil }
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
                    let file = try await ChatAttachment.read(url, projectPath: projectPath)
                    try Task.checkCancellation()
                    let candidate = attachments + [file]
                    let message = try ContextMessage.user("", attachments: candidate, projectPath: projectPath)
                    guard try JSONEncoder().encode(message).count <= ChatAttachment.maximumWireBytes else {
                        throw AgentFailure(message: "The combined attachments are too large. Remove a file and try again.")
                    }
                    attachments = candidate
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

    func removeAttachment(_ id: UUID) {
        guard !isResponding else { return }
        attachments.removeAll { $0.id == id }
    }

    func synchronizeModel(models: [ChatModelOption]) {
        guard !isResponding else { return }
        if let provider = loadedPreferences.connectionID, let model = loadedPreferences.modelID,
           let saved = models.first(where: { $0.connectionID == provider && $0.modelID == model }) {
            select(saved, restoring: true)
        } else {
            selectedModel = nil
            localMemoryWarning = nil
        }
    }

    func select(_ model: ChatModelOption, restoring: Bool = false) {
        guard model.category == .llm, !isResponding else { return }
        let initial = loadedPreferences.modelID == nil && !restoring
        if selectedModel?.id != model.id { localMemoryWarning = nil }
        selectedModel = model
        loadedPreferences.connectionID = model.connectionID
        loadedPreferences.modelID = model.modelID
        if initial || (model.capabilities.supportsReasoningEffort && !model.capabilities.reasoningEfforts.contains(effort)) {
            effort = model.defaultReasoning ?? .medium
        }
        if initial || !model.capabilities.supportedSpeeds.contains(speed) { speed = model.defaultSpeed }
        schedulePreferences()
    }

    struct LocalMemoryWarning {
        let modelID: String
        let message: String
        let canUse8BitKVCache: Bool
        let wasSending: Bool
    }

    var localMemoryWarning: LocalMemoryWarning?

    func startLocalModel(allowMemoryOvercommit: Bool = false) {
        guard let model = selectedModel, model.provider == .fritz, model.connectionID != nil,
              agent.isRunning, !isResponding else { return }
        localChat.confirmStart(model.modelID, name: model.displayName) { [weak self] in
            self?.startLocalModel(model, allowMemoryOvercommit: allowMemoryOvercommit)
        }
    }

    private func startLocalModel(_ model: ChatModelOption, allowMemoryOvercommit: Bool) {
        guard selectedModel?.id == model.id, let connectionID = model.connectionID,
              agent.isRunning, !isResponding else { return }
        error = nil
        localMemoryWarning = nil
        let run = loadLocalModel(model, connectionID: connectionID, harness: appSettings?.harness ?? HarnessSettings(),
                                 allowMemoryOvercommit: allowMemoryOvercommit)
        Task { [weak self] in
            do {
                try await run.waitUntilLoaded(UUID())
            } catch is CancellationError {
            } catch {
                guard let self, !isResponding, localMemoryWarning?.wasSending != true else { return }
                handleStartupFailure(error, model: model, wasSending: false)
            }
        }
    }

    private func loadLocalModel(_ model: ChatModelOption, connectionID: UUID, harness: HarnessSettings,
                                allowMemoryOvercommit: Bool) -> LocalChatRuntime.Run {
        localChat.start(model, connectionID: connectionID, harness: harness,
                        quantized: appSettings?.quantizedKVCacheModelIDs.contains(model.modelID) == true,
                        allowMemoryOvercommit: allowMemoryOvercommit)
    }

    private func handleStartupFailure(_ error: any Error, model: ChatModelOption, wasSending: Bool) {
        guard selectedModel?.id == model.id else { return }
        if let failure = error as? AgentFailure, let canUse8BitKVCache = failure.canUse8BitKVCache {
            localMemoryWarning = LocalMemoryWarning(modelID: model.id, message: failure.message,
                                                   canUse8BitKVCache: canUse8BitKVCache, wasSending: wasSending)
        } else {
            self.error = error.localizedDescription
        }
    }

    func retryLocalModel(_ warning: LocalMemoryWarning, use8BitKVCache: Bool,
                         resolveMentions: @escaping (ChatMentionDraft) -> BrowserToolScope,
                         calendar: CalendarAccess, integrations: DesktopIntegrations) {
        guard let model = selectedModel, model.id == warning.modelID, !isResponding, agent.isRunning else { return }
        if use8BitKVCache {
            appSettings?.quantizedKVCacheModelIDs.insert(model.modelID)
        }
        if warning.wasSending {
            send(resolveMentions: resolveMentions, calendar: calendar, integrations: integrations,
                 allowMemoryOvercommit: !use8BitKVCache)
        } else {
            startLocalModel(allowMemoryOvercommit: !use8BitKVCache)
        }
    }

    func stopLocalModel() {
        guard let residentModel else { return }
        if isResponding { stopByUser() }
        localChat.stop(residentModel.status.id)
    }

    func send(resolveMentions: ((ChatMentionDraft) -> BrowserToolScope)? = nil, recallPastChats: Bool = false,
              calendar: CalendarAccess? = nil, integrations: DesktopIntegrations? = nil,
              allowMemoryOvercommit: Bool = false) {
        guard canSend, let model = selectedModel, validateAttachments() else { return }
        if model.provider == .fritz {
            localChat.confirmStart(model.modelID, name: model.displayName) { [weak self] in
                guard self?.selectedModel?.id == model.id else { return }
                self?.sendTurn(resolveMentions: resolveMentions, recallPastChats: recallPastChats,
                               calendar: calendar, integrations: integrations, allowMemoryOvercommit: allowMemoryOvercommit)
            }
        } else {
            sendTurn(resolveMentions: resolveMentions, recallPastChats: recallPastChats,
                     calendar: calendar, integrations: integrations, allowMemoryOvercommit: allowMemoryOvercommit)
        }
    }

    private func sendTurn(resolveMentions: ((ChatMentionDraft) -> BrowserToolScope)?, recallPastChats: Bool,
                          calendar: CalendarAccess?, integrations: DesktopIntegrations?, allowMemoryOvercommit: Bool) {
        let calendarScope = calendar?.scope()
        guard canSend, let model = selectedModel, let connectionID = model.connectionID,
              validateAttachments() else { return }
        error = nil
        localMemoryWarning = nil
        responseTokens = nil
        activity = .status("Starting…")
        responseUsage = ChatUsage()
        activeTools = []
        pendingText = ""
        stopReason = nil
        let harness = appSettings?.harness ?? HarnessSettings()
        let decisionModel = appSettings?.decisionModel ?? AppSettings.automaticDecisionModel
        let turnProjectAccess = projectAccess
        let openUIInstructions = self.openUIInstructions
        let instructions = chatInstructions
        let originalDraft = mentionDraft
        let originalAttachments = attachments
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
            ? loadLocalModel(model, connectionID: connectionID, harness: harness, allowMemoryOvercommit: allowMemoryOvercommit)
            : nil
        responseModel = run
        if run?.status.phase == .starting { activity = .status("Loading model…") }
        responseTask = Task {
            let started = Date()
            var complete = false
            var persisted = false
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
                    preferences: committedPreferences, model: model, projectPath: projectPath, contextKey: contextKey,
                    attachments: originalAttachments)
                persisted = true
                savedPreferences = committedPreferences
                if mentionDraft == originalDraft { mentionDraft = ChatMentionDraft() }
                attachments = []
                isStartingTurn = false
                schedulePreferences()
                let user = ChatMessage(id: prepared.user, sequence: prepared.sequence, role: "user",
                                       content: ProjectRepository.prefix(prompt, bytes: ProjectRepository.previewBytes),
                                       hasMoreBody: prompt.utf8.count > ProjectRepository.previewBytes,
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
                    let history = try JSONEncoder().encode(prepared.context)
                    var contextParams = harness.requestParameters
                    contextParams["hasPreviousSummary"] = prepared.hasPreviousSummary
                    if let context = model.context, context.source == .provider {
                        contextParams["reportedContext"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(context))
                    }
                    var params: [String: Any] = [
                        "connectionId": connectionID.uuidString, "model": model.modelID,
                        "messages": try JSONSerialization.jsonObject(with: history),
                        "context": contextParams, "decisionToolModel": decisionModel,
                    ]
                    if let openUIInstructions, !openUIInstructions.isEmpty {
                        params["openUIInstructions"] = openUIInstructions
                    }
                    if let browserScope, !browserScope.tabs.isEmpty { params["browserTabs"] = browserScope.descriptors }
                    let recallPastChats = recallPastChats && (inbox == nil || projectID != nil)
                    if recallPastChats { params["recallPastChats"] = true }
                    if calendarScope != nil { params["includeCalendar"] = true }
                    if let instructions { params["instructions"] = instructions }
                    params["includePersonalMemory"] = true
                    if model.capabilities.supportsReasoningEffort { params["effort"] = effort.rawValue }
                    if model.capabilities.supportsSpeed { params["speed"] = speed.rawValue }
                    if let run {
                        try run.beginTurn(turn)
                        params["localSessionId"] = run.id.uuidString
                    }
                    let integrationScope = await integrations?.scope()
                    try Task.checkCancellation()
                    guard !stopRequested else { throw CancellationError() }
                    var desktopTools = integrationScope?.tools.map(\.rawValue) ?? []
                    desktopTools += WebResearch.Tool.allCases.map(\.rawValue)
                    if inbox?.isAvailable != false { desktopTools.append("ask_user") }
                    if !desktopTools.isEmpty { params["desktopTools"] = desktopTools.sorted() }
                    if let integrationScope {
                        params["desktopChannels"] = integrationScope.destinations.keys.map(\.rawValue).sorted()
                    }
                    if let projectPath {
                        params["projectPath"] = projectPath
                        params["projectAccess"] = turnProjectAccess.rawValue
                    }
                    var usedCalendar = false
                    for try await data in agent.stream(method: "chat", params: params, id: turn.uuidString) {
                        if stopRequested { break }
                        let event = try JSONDecoder().decode(AgentEvent.self, from: data)
                        if event.type == "host_tool_call", let callID = event.toolCallId {
                            let task = Task {
                                let result: [String: Any]
                                if event.name == "search_past_chats" {
                                    result = await searchPastChats(event, allowed: recallPastChats)
                                } else if event.name == "ask_user" {
                                    result = await askUser(event.details, entryID: turn)
                                } else if event.name == "read_calendar_events" {
                                    if usedCalendar {
                                        result = ["error": "Calendar already returned the events for this message."]
                                    } else if let calendar, let calendarScope {
                                        result = await calendar.read(event.details, scope: calendarScope)
                                        usedCalendar = result["events"] != nil
                                    } else {
                                        result = ["error": "Calendar is disabled for this message."]
                                    }
                                } else if let name = event.name, let tool = WebResearch.Tool(rawValue: name) {
                                    referencedPage = nil
                                    research = webResearch
                                    result = await webResearch.execute(tool, details: event.details)
                                } else if let name = event.name, let tool = DesktopIntegrations.Tool(rawValue: name),
                                          let integrations, let integrationScope {
                                    var approvalID: UUID?
                                    result = await integrations.execute(tool, details: event.details, scope: integrationScope) { approval in
                                        approvalID = approval.id
                                        return await self.requestInput(approval, entryID: turn) != nil
                                    }
                                    if let approvalID { inbox?.completeApproval(approvalID, result: result) }
                                } else {
                                    result = await browserScope?.execute(event) { page in
                                        research = nil
                                        referencedPage = page
                                    } ?? ["error": "Mention a live browser tab to use browser tools."]
                                }
                                try Task.checkCancellation()
                                try agent.replyToHostTool(requestID: turn.uuidString, callID: callID, result: result)
                            }
                            hostToolTask = task
                            defer { hostToolTask = nil }
                            try await task.value
                        } else if event.type == "context_compacted", let contextKey, let summary = event.summary {
                            let receipt = try JSONDecoder().decode(CompactionReceipt.self, from: data)
                            if receipt.prefixMessages > 0, receipt.prefixMessages < prepared.context.count,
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
                    handleStartupFailure(error, model: model, wasSending: true)
                } else if !stopRequested {
                    turnFailure = error.localizedDescription
                    agent.cancel(turn.uuidString)
                }
            }
            research = nil
            referencedPage = nil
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
                let terminal = TurnMetadata(complete: complete, provider: model.provider, modelID: model.modelID,
                                            elapsedTime: elapsed, usageSummary: usage,
                                            wasStoppedByUser: wasStoppedByUser ? true : nil,
                                            contextUsage: complete ? turnContextUsage : nil,
                                            failureMessage: turnFailure)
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
                publishActive()
            }
            activeMessage = nil
            activeTools = []
            isResponding = false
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

    private func searchPastChats(_ event: AgentEvent, allowed: Bool) async -> [String: Any] {
        guard allowed else { return ["error": "Past-chat search is disabled for this message."] }
        struct Arguments: Decodable { let query: String }
        guard let details = event.details,
              let arguments = try? JSONDecoder().decode(Arguments.self, from: Data(details.utf8)) else {
            return ["error": "Supply a search word or phrase."]
        }
        struct Result: Decodable { let matches: [[String: String]] }
        do {
            let result: Result = try await agent.request("memory.recallPastChats", params: [
                "threadId": threadID.uuidString, "query": arguments.query,
            ])
            return ["matches": result.matches]
        } catch {
            return ["error": error.localizedDescription]
        }
    }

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
        if let inbox, !inbox.propose(approval, projectID: projectID, threadID: threadID, entryID: entryID) {
            error = inbox.error
            if approval.isQuestion { return nil }
        }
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
        if let inbox, inbox.requests.contains(where: { $0.id == id }) {
            let status: InboxRequest.Status
            if interrupted { status = .interrupted }
            else if !shouldExecute { status = .declined }
            else { status = approval.isQuestion ? .finished : .acting }
            let outcome = interrupted ? "The original request session ended." : answer
            if !inbox.update(id, status: status, outcome: outcome), !interrupted { return }
        }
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
        attachmentTask?.cancel()
        await responseTask?.value
        _ = await savePreferences()
    }

    func clear() async {
        await finish()
        do {
            try await repository.clear(threadID)
            loadGeneration += 1
            setLatest([])
            storageFailure = false
            error = nil
            responseTokens = nil
            lastContextUsage = nil
        } catch { self.error = error.localizedDescription }
    }

    private(set) var revealedEntryID: UUID?

    func reveal(_ id: UUID) async {
        do {
            if !messages.contains(where: { $0.id == id }) {
                guard let sequence = try await repository.sequence(of: id, in: threadID) else {
                    throw AgentFailure(message: "The original message is no longer available.")
                }
                loadGeneration += 1
                let generation = loadGeneration
                let page = try await repository.transcript(threadID, after: sequence - 1)
                guard generation == loadGeneration else { return }
                let size = ProjectRepository.transcriptPageSize
                messages = Array(page.prefix(size))
                hasOlder = sequence > 1
                hasNewer = page.count > size
                windowRevision += 1
            }
            revealedEntryID = id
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

    private func page(before: Int64? = nil, after: Int64? = nil) async {
        guard !isPaging else { return }
        isPaging = true
        defer { isPaging = false }
        let generation = loadGeneration
        let size = ProjectRepository.transcriptPageSize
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
        let size = ProjectRepository.transcriptPageSize
        messages = Array(page.prefix(size).reversed())
        hasOlder = page.count > size
        hasNewer = false
        windowRevision += 1
    }

    private func trimFromStart() {
        let cap = ProjectRepository.transcriptPageSize * 3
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
                let room = ProjectRepository.previewBytes - current.content.utf8.count
                let visible = ProjectRepository.prefix(text, bytes: max(room, 0))
                activeMessage?.content += visible
                activeMessage?.hasMoreBody = visible.utf8.count < text.utf8.count
                publishActive()
            }
            if pendingText.utf8.count >= ProjectRepository.bodyChunkBytes {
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
            activity = event.message.map(ChatTurnActivity.status)
        case "model_wait":
            activity = .waiting(since: .now)
        case "tool_start", "tool_end":
            guard let id = event.toolCallId, let name = event.name else { return }
            let current = activeTools.first { $0.id == id }
            let tool: ChatToolActivity
            if event.type == "tool_start" {
                tool = ChatToolActivity(id: id, name: name, summary: event.summary ?? name,
                                        arguments: event.historyDetails ?? event.details ?? "")
            } else {
                var record = try await repository.tool(turn, callID: id)
                    ?? ChatToolActivity(id: id, name: name, summary: current?.summary ?? name)
                record.result = event.historyDetails ?? event.details
                record.success = event.success
                tool = record
            }
            try await drainScheduledFlush(turn: turn, tool: tool)
            activeTools.removeAll { $0.id == id }
            activeTools.append(ChatToolActivity(id: id, name: tool.name, summary: tool.summary, success: tool.success))
            if event.type == "tool_start" { activity = nil }
            if activeTools.count > 6 { activeTools.removeFirst() }
            activeMessage?.toolCount += event.type == "tool_start" ? 1 : 0
            publishActive()
        case "usage":
            if let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let usage = object["usage"] as? [String: Any] {
                responseUsage.append(ChatUsageCall(provider: model.provider, rawUsage: usage))
                responseTokens = Int(clamping: responseUsage.knownTokens)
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

    private var preferences: ChatPreferences {
        ChatPreferences(draft: draft, mentionDraft: mentionDraft.references.isEmpty ? nil : mentionDraft,
                        attachments: attachments.isEmpty ? nil : attachments,
                        connectionID: loadedPreferences.connectionID, modelID: loadedPreferences.modelID,
                        effort: effort, speed: speed, projectAccessOverride: projectAccessOverride)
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
    static var data: URL {
        if let configured = ProcessInfo.processInfo.environment["FRITZ_DATA_DIR"]
            ?? Bundle.main.object(forInfoDictionaryKey: "FritzDataDirectory") as? String {
            return URL(fileURLWithPath: NSString(string: configured).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Fritz/Data")
    }
}
