import FritzUI
import Fritz
import SwiftUI

struct ChatView: View {
    let store: ChatStore
    let providers: ProviderStore
    let localModels: LocalModelRuntimeStore
    let openModels: (ModelsLocation) -> Void
    let browserTabs: BrowserTabs
    let calendar: CalendarAccess
    let integrations: DesktopIntegrations
    let showMemories: (MemoryRequest) -> Void
    @State private var showsContext = false
    @State private var calendarLink: CalendarLink?

    private struct CalendarLink: Identifiable { let id: UUID }
    @State private var setupModel: ChatModelOption?
    @State private var selectionTask: Task<Void, Never>?
    @State private var isPreparingModel = false
    @FocusState private var isFocused: Bool
    @State private var composerHeight: CGFloat = 0
    @State private var scrollState = ChatScrollState()
    @State private var scrollPosition = ScrollPosition(idType: UUID.self, edge: .bottom)
    @State private var isScrollingTranscript = false
    @State private var bodyEntry: ChatMessage?
    @State private var viewportHeight: CGFloat = 0
    @State private var rowFrames: [UUID: CGRect] = [:]
    @State private var historyAnchor: HistoryAnchor?

    private var selectedLocalModel: ChatModelOption? {
        guard store.selectedModel?.provider == .fritz else { return nil }
        return store.selectedModel
    }

    private var selectedLocalSession: ModelsRuntimeSession? {
        selectedLocalModel.flatMap { localModels.sessions[$0.modelID] }
    }

    private var localModelControlStatus: ModelsRuntimeSession.Status? {
        guard let model = selectedLocalModel else { return nil }
        switch store.localModelStatus?.phase {
        case .starting: return .starting
        case .loaded, .running: return .running
        case .stopping: return .stopping
        case nil:
            if let status = localAPIControlStatus { return status }
            return localModels.installedIDs.contains(model.modelID) ? .stopped : nil
        }
    }

    private var localAPIControlStatus: ModelsRuntimeSession.Status? {
        guard store.localModelStatus == nil, let status = selectedLocalSession?.status else { return nil }
        switch status {
        case .running, .starting, .stopping: return status
        case .stopped, .failed: return nil
        }
    }

    private var canToggleLocalModel: Bool {
        !isPreparingModel && store.agent.isRunning && localModelControlStatus != .stopping
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            // Mount the scroll view with its restored rows so the initial bottom
            // anchor positions the Markdown text and its selection views together.
            if store.isReady || store.error != nil {
                transcript
            }

            VStack(alignment: .trailing, spacing: 8) {
                WebPreview(chat: store, tabs: browserTabs)
                if let approval = store.integrationApproval {
                    IntegrationApprovalView(approval: approval, answer: {
                        store.resolveIntegration(approval.id, approved: true, answer: $0)
                    }) { store.resolveIntegration(approval.id, approved: $0) }
                    .id(approval.id)
                }
                composer.disabled(!store.isReady)
            }
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
            .padding(.horizontal, 6)
            .padding(.top, 12)
            .padding(.bottom, 6)
        }
        .background(ChatVisualStyle.pageBackground)
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == "fritz" else { return .systemAction }
            guard url.pathComponents.count == 2,
                  let source = UUID(uuidString: url.lastPathComponent) else { return .discarded }
            switch url.host {
            case "calendar-event": calendarLink = CalendarLink(id: source)
            default: return .discarded
            }
            return .handled
        })
        .alert("Low Memory for Local Model", isPresented: Binding(
            get: { store.localMemoryWarning != nil },
            set: { if !$0 { store.localMemoryWarning = nil } }
        ), presenting: store.localMemoryWarning) { warning in
            if warning.canUse8BitKVCache {
                Button("Use 8-bit KV Cache") { retryLocalModel(warning, use8BitKVCache: true) }
            }
            Button("Load Anyway") { retryLocalModel(warning, use8BitKVCache: false) }
            Button("Cancel", role: .cancel) {}
        } message: { warning in
            Text(warning.message)
        }
        .onExitCommand(perform: store.stopByUser)
        .defaultFocus($isFocused, true)
        .task {
            // Let the previous thread release its field before focusing this one.
            await Task.yield()
            guard !Task.isCancelled, store.isReady else { return }
            isFocused = true
        }
        .sheet(isPresented: $showsContext) { ChatContextView(chat: store, tabs: browserTabs) }
        .sheet(item: $calendarLink) { link in
            CalendarSourceView(calendar: calendar, source: link.id)
        }
        .sheet(item: $setupModel) { model in
            ModelsProviderEditor(store: providers, localModels: localModels,
                                 existing: providers.setupConnection(for: model), initialModel: model) { connection in
                let selected = ChatModelOption(connection: connection,
                    model: DiscoveredAIModel(id: connection.modelID, displayName: model.displayName))
                store.select(selected)
                providers.record(selected)
            }
        }
        .onAppear(perform: synchronizeModel)
        .onDisappear { selectionTask?.cancel() }
        .onChange(of: providers.models) { _, _ in synchronizeModel() }
        .onChange(of: providers.hasLoadedModels) { _, _ in synchronizeModel() }
        .onChange(of: store.isReady) { _, ready in
            if ready {
                synchronizeModel()
                isFocused = true
            }
        }
        .sheet(item: $bodyEntry) { entry in
            ChatStoredBody(entry: entry, repository: store.repository)
        }
        .onChange(of: store.isResponding) { _, responding in if !responding { synchronizeModel() } }
    }

    private func retryLocalModel(_ warning: ChatStore.LocalMemoryWarning, use8BitKVCache: Bool) {
        guard !isPreparingModel else { return }
        store.retryLocalModel(warning, use8BitKVCache: use8BitKVCache, resolveMentions: browserTabs.chatScope,
                              calendar: calendar, integrations: integrations)
    }

    private var composer: ChatComposer {
        ChatComposer(
            draft: Binding(get: { store.mentionDraft }, set: store.editDraft),
            mentionRegistry: browserTabs.mentionRegistry,
            placeholder: store.messages.isEmpty ? "Ask Fritz anything" : "Ask for follow-up changes",
            canSend: (store.canSend || store.canSubmitMemoryRequest) && !isPreparingModel,
            isPreparingModel: isPreparingModel,
            localModelStatus: localModelControlStatus,
            controlsLocalAPI: localAPIControlStatus != nil,
            canToggleLocalModel: canToggleLocalModel,
            toggleLocalModel: toggleLocalModel,
            isResponding: store.isResponding,
            isFocused: $isFocused,
            providers: providers,
            selectedModel: store.selectedModel,
            selectedEffort: store.effort,
            selectedSpeed: store.speed,
            selectModel: chooseModel,
            selectEffort: { store.effort = $0 },
            selectSpeed: { store.speed = $0 },
            configureModels: { openModels(.remote) },
            configureLocalModels: { openModels(.local) },
            contextUsage: store.contextUsage,
            showContext: { showsContext = true },
            send: {
                if store.canSubmitMemoryRequest, let request = MemoryRequest.parse(store.draft) {
                    showMemories(request)
                    store.draft = ""
                    return
                }
                guard !isPreparingModel, store.canSend else { return }
                if let model = store.selectedModel { providers.record(model) }
                store.send(resolveMentions: browserTabs.chatScope, calendar: calendar, integrations: integrations)
            },
            stop: store.stopByUser,
            attachments: store.attachments,
            isImportingAttachments: store.isImportingAttachments,
            addAttachments: store.addAttachments,
            removeAttachment: store.removeAttachment
        )
    }

    private var transcript: some View {
        let scroller = ScrollView {
            transcriptContent
        }
        // AppKit draws the scrollbar thumb 3 points inside its trailing edge.
        .contentMargins(.trailing, -3, for: .scrollIndicators)
        // Keep the thumb above the rounded lower corner of the chat pane.
        .contentMargins(.bottom, FritzWindowStyle.cornerRadius, for: .scrollIndicators)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(scrollState.followsLatest ? .bottom : nil, for: .sizeChanges)
        .scrollPosition($scrollPosition)
        let messageObserved = scroller
            .onChange(of: store.messages.last?.content) { _, _ in scrollToLatestIfFollowing() }
            .onChange(of: store.messages.last?.id) { _, _ in scrollToLatestIfFollowing() }
            .onChange(of: store.windowRevision) { _, _ in scrollToLatestIfFollowing() }
        let historyObserved = messageObserved.onChange(of: historyAnchor) { _, anchor in
            guard let anchor else { return }
            // The updated scroll targets are registered after this view update.
            DispatchQueue.main.async {
                guard historyAnchor == anchor else { return }
                scrollPosition.scrollTo(id: anchor.id, anchor: UnitPoint(x: 0.5, y: anchor.offset))
                historyAnchor = nil
            }
        }
        let activityObserved = historyObserved
            .onChange(of: store.activity) { _, _ in scrollToLatestIfFollowing() }
            .onChange(of: store.activeTools.last?.id) { _, _ in scrollToLatestIfFollowing() }
            .onChange(of: store.error) { _, _ in scrollToLatestIfFollowing() }
            .onChange(of: store.agent.startupError) { _, _ in scrollToLatestIfFollowing() }
            .onChange(of: composerHeight) { _, _ in scrollToLatestIfFollowing() }
        let responseObserved = activityObserved.onChange(of: store.isResponding) { _, responding in
            if responding { scrollState = ChatScrollState() }
            scrollToLatestIfFollowing()
        }
        let phaseObserved = responseObserved.onScrollPhaseChange { _, phase in
            isScrollingTranscript = phase == .interacting || phase == .decelerating
        }
        let geometryObserved = phaseObserved.onScrollGeometryChange(for: ChatScrollState.Geometry.self) { geometry in
            ChatScrollState.Geometry(
                contentHeight: geometry.contentSize.height,
                viewportHeight: geometry.containerSize.height,
                visibleBottom: geometry.visibleRect.maxY
            )
        } action: { old, new in
            handleTranscriptGeometryChange(old: old, new: new)
        }
        return geometryObserved.overlay(alignment: .bottom) { jumpToLatestButton }
    }

    @ViewBuilder
    private var jumpToLatestButton: some View {
        if !scrollState.followsLatest {
            Button {
                historyAnchor = nil
                Task {
                    await store.latest()
                    scrollState = ChatScrollState()
                    scrollPosition.scrollTo(edge: .bottom)
                }
            } label: {
                Label("Jump", systemImage: "arrow.down")
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .foregroundStyle(.primary)
                    .contentShape(Capsule())
            }
            .buttonStyle(FritzButtonStyle(.floating))
            .padding(.bottom, composerHeight + 24)
        }
    }

    private var transcriptContent: some View {
        // ChatStore bounds this window. Measure Markdown rows so paging can
        // restore the reading position using their actual heights.
        let firstMessageID = store.messages.first?.id
        let lastMessageID = store.messages.last?.id
        return VStack(alignment: .leading, spacing: ChatVisualStyle.transcriptSpacing) {
            if store.hasOlder {
                Button("Load Older Messages") { loadHistory(older: true) }
                    .disabled(store.isPaging)
            }
            ForEach(store.messages) { message in
                let isActive = store.activeEntryID == message.id
                let isEdge = message.id == firstMessageID || message.id == lastMessageID
                ChatMessageRow(
                    message: message,
                    isActive: isActive,
                    isOpenUIEnabled: store.isOpenUIEnabled,
                    activity: isActive ? store.activity : nil,
                    activeTools: isActive ? store.activeTools : [],
                    repository: store.repository,
                    openBody: { bodyEntry = message },
                    copyResponse: { await copyResponse(message, isStreaming: isActive) },
                    addFollowUp: { message in
                        store.draft = store.draft.isEmpty ? message : store.draft + "\n\n" + message
                        isFocused = true
                    }
                )
                .contextMenu {
                    if !message.content.isEmpty && !isActive {
                        Button("Remember…", systemImage: "brain") { showMemories(.add(message.content)) }
                    }
                }
                .onGeometryChange(for: CGRect?.self) { proxy in
                    isEdge ? proxy.frame(in: .scrollView) : nil
                } action: { frame in
                    rowFrames[message.id] = frame
                }
                .onDisappear { rowFrames.removeValue(forKey: message.id) }
            }
            if store.hasNewer {
                Button("Load Newer Messages") { loadHistory(older: false) }
                    .disabled(store.isPaging)
            }
            if let activity = store.startupActivity {
                ChatTurnStatus(activity: activity)
            }
            if let error = store.error ?? store.agent.startupError {
                VStack(alignment: .leading, spacing: 8) {
                    ChatErrorMessage(
                        content: error,
                        onDismiss: store.agent.isRunning ? { store.error = nil } : nil
                    )
                    if !store.agent.isRunning {
                        Button("Restart") { store.agent.restart(); Task { await providers.refresh() } }
                    }
                }
            }
            Color.clear
                .frame(height: max(1, composerHeight + 8))
        }
        .scrollTargetLayout()
        .frame(maxWidth: ChatVisualStyle.contentMaxWidth)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, ChatVisualStyle.horizontalPadding)
        .padding(.top, 28)
    }

    private func scrollToLatestIfFollowing() {
        guard scrollState.followsLatest, !isScrollingTranscript, !store.hasNewer else { return }
        scrollPosition.scrollTo(edge: .bottom)
    }

    private func handleTranscriptGeometryChange(old: ChatScrollState.Geometry, new: ChatScrollState.Geometry) {
        viewportHeight = new.viewportHeight
        if !store.hasNewer { scrollState.update(to: new, isUserScrolling: isScrollingTranscript) }
        if isScrollingTranscript && new.visibleBottom < new.viewportHeight + 96 && store.hasOlder {
            loadHistory(older: true)
        }
        if old.contentHeight != new.contentHeight || old.viewportHeight != new.viewportHeight {
            scrollToLatestIfFollowing()
        }
    }

    private func copyResponse(_ message: ChatMessage, isStreaming: Bool) async -> Bool {
        do {
            return try await ChatResponseClipboard.copy(message, from: store.repository, isStreaming: isStreaming)
        } catch is CancellationError {
            return false
        } catch {
            store.error = "Could not copy the response: \(error.localizedDescription)"
            return false
        }
    }

    private func chooseModel(_ model: ChatModelOption) {
        guard model.id != store.selectedModel?.id, !store.isResponding, selectionTask == nil else { return }
        guard model.provider == .fritz else {
            if model.connectionID != nil { store.select(model); providers.record(model) }
            else { setupModel = model }
            return
        }
        isPreparingModel = true
        selectionTask = Task {
            defer { isPreparingModel = false; selectionTask = nil }
            do {
                if let ready = try await providers.prepareLocalModel(model) {
                    try Task.checkCancellation()
                    store.select(ready); providers.record(ready)
                } else {
                    try Task.checkCancellation()
                    setupModel = model
                }
            } catch is CancellationError {
            } catch { store.error = error.localizedDescription }
        }
    }

    private func toggleLocalModel() {
        guard canToggleLocalModel, let model = selectedLocalModel,
              let status = localModelControlStatus else { return }
        switch status {
        case .starting, .running:
            if localAPIControlStatus != nil { localModels.stop(model.modelID) }
            else { store.stopLocalModel() }
        case .stopped, .failed:
            store.startLocalModel()
        case .stopping:
            break
        }
    }

    private func loadHistory(older: Bool) {
        guard !store.isPaging else { return }
        scrollState = ChatScrollState(followsLatest: false)
        // Loading is triggered at a transcript edge. Keep the old edge
        // message visible, with its measured offset when it was on screen.
        guard let id = (older ? store.messages.first : store.messages.last)?.id else { return }
        let frame = rowFrames[id]
        let distance = viewportHeight - (frame?.height ?? 0)
        let offset = abs(distance) > 1 ? (frame?.minY ?? 0) / distance : 0
        Task {
            let revision = store.windowRevision
            if older { await store.older() } else { await store.newer() }
            guard store.windowRevision != revision, store.messages.contains(where: { $0.id == id }) else { return }
            historyAnchor = HistoryAnchor(id: id, offset: offset)
        }
    }

    private struct HistoryAnchor: Equatable {
        let id: UUID
        let offset: CGFloat
    }

    private func synchronizeModel() {
        guard store.isReady, providers.hasLoadedModels, !store.isResponding, !isPreparingModel else { return }
        store.synchronizeModel(models: providers.models)
    }
}

struct ChatContextView: View {
    private struct PreviewID: Equatable {
        let isResponding: Bool
        let memoryRevision: UUID?
    }

    let chat: ChatStore
    let tabs: BrowserTabs
    @Environment(\.dismiss) private var dismiss
    @State private var memories: [FritzMemorySettingsView.Entry] = []
    @State private var managingMemories = false
    @State private var history: [ContextMessage] = []
    @State private var draft: String?
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let usage = chat.contextUsage {
                        VStack(spacing: 6) {
                            HStack {
                                heading("Context usage")
                                Spacer()
                                Text(usage.tokenDescription).monospacedDigit().foregroundStyle(.secondary)
                            }
                            ProgressView(value: min(Double(usage.used) / Double(usage.total), 1))
                                .accessibilityHidden(true)
                        }
                        Divider()
                    }
                    if loading {
                        ProgressView().controlSize(.small).accessibilityLabel("Loading context")
                    } else {
                        memorySection
                        if let error {
                            Text(error).foregroundStyle(.orange)
                        } else if chat.selectedModel == nil {
                            Text("Select a model to preview history.").foregroundStyle(.secondary)
                        }
                        if let draft {
                            contextSection("Draft") { Text(draft) }
                        }
                        if !history.isEmpty {
                            contextSection("Conversation") { conversation }
                        }
                    }
                    if let instructions = chat.chatInstructions, !instructions.isEmpty {
                        contextSection("Chat instructions") { Text(instructions) }
                    }
                    if let prompt = chat.openUIInstructions, !prompt.isEmpty {
                        contextSection("OpenUI prompt") { Text(prompt) }
                    }
                    Text("Fritz may summarize the conversation and add tool instructions before sending.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            .navigationTitle("Chat Context")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .navigationDestination(isPresented: $managingMemories) {
                FritzMemorySettingsView(agent: chat.agent, generation: chat.memoryGeneration)
                    .navigationTitle("Memories")
            }
        }
        .frame(width: 560, height: 420)
        .task(id: managingMemories ? nil : PreviewID(isResponding: chat.isResponding,
                                                      memoryRevision: chat.memoryGeneration?.revision)) {
            if !managingMemories { await load() }
        }
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func contextSection(_ title: LocalizedStringKey, @ViewBuilder content: () -> some View) -> some View {
        Divider()
        VStack(alignment: .leading, spacing: 8) {
            heading(title)
            content().textSelection(.enabled)
        }
    }

    private var memorySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                heading("Memories")
                Spacer()
                Button("Manage") { managingMemories = true }
                    .buttonStyle(.link)
                    .accessibilityLabel("Manage Memories")
            }
            ForEach(memories) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("•").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(entry.text).textSelection(.enabled)
                }
            }
        }
    }

    private var conversation: some View {
        LazyVStack(alignment: .leading, spacing: 16) {
            ForEach(history.indices, id: \.self) { index in
                let message = history[index]
                VStack(alignment: .leading, spacing: 4) {
                    Text(message.contextTitle).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    if !message.content.isEmpty { Text(message.content) }
                    ForEach(message.tools, id: \.id) { tool in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(tool.name).font(.subheadline.weight(.semibold))
                            if !tool.arguments.isEmpty {
                                Text("Arguments").font(.caption).foregroundStyle(.secondary)
                                Text(tool.arguments).monospaced()
                            }
                            if !tool.result.isEmpty {
                                Text("Result").font(.caption).foregroundStyle(.secondary)
                                Text(tool.result).monospaced()
                            }
                        }
                        .padding(.leading, 12)
                        .padding(.top, 4)
                    }
                }
            }
        }
    }

    private func load() async {
        loading = true
        memories = []
        defer { if !Task.isCancelled { loading = false } }
        do {
            let list: FritzMemorySettingsView.MemoryList = try await chat.agent.request("memory.list")
            guard !Task.isCancelled else { return }
            memories = list.entries
            let prompt = tabs.chatScope(chat.mentionDraft).prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasDraft = !prompt.isEmpty || !chat.attachments.isEmpty
            var messages = try await chat.previewContext(prompt: prompt)
            guard !Task.isCancelled else { return }
            draft = hasDraft ? messages.popLast()?.content : nil
            history = messages
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            draft = nil
            history = []
            self.error = error.localizedDescription
        }
    }
}
