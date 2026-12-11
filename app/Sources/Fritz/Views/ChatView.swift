import Inferno
import FritzUI
import Fritz
import SwiftUI

struct ChatView: View {
    @Bindable var store: ChatStore
    let providers: ProviderStore
    let localModels: LocalModelRuntimeStore
    let openModels: (ModelsLocation) -> Void
    let headerFrame: CGRect
    let contentTrailingInset: CGFloat
    let isProjectFolderAvailable: Bool
    let isArchived: Bool
    let browserTabs: BrowserTabs
    let calendar: CalendarAccess
    let integrations: DesktopIntegrations
    let openPastChat: (UUID) -> Void
    let saveToInbox: (ChatMessage) -> Void
    @State private var calendarLink: CalendarLink?

    private struct CalendarLink: Identifiable { let id: UUID }
    @State private var setupModel: ChatModelOption?
    @State private var selectionTask: Task<Void, Never>?
    @State private var isPreparingModel = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @FocusState private var isFocused: Bool
    @State private var composerHeight: CGFloat = 0
    @State private var scrollState = ChatScrollState()
    @State private var scrollPosition = ScrollPosition(idType: UUID.self, edge: .bottom)
    @State private var isScrollingTranscript = false
    @State private var bodyEntry: ChatMessage?
    @State private var viewportHeight: CGFloat = 0
    @State private var rowFrames: [UUID: CGRect] = [:]
    @State private var historyAnchor: HistoryAnchor?

    private var canCompose: Bool { isProjectFolderAvailable && !isArchived }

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
                if canCompose {
                    if let approval = store.integrationApproval {
                        IntegrationApprovalView(approval: approval, answer: {
                            store.resolveIntegration(approval.id, approved: true, answer: $0)
                        }) { store.resolveIntegration(approval.id, approved: $0) }
                        .id(approval.id)
                    }
                    composer.disabled(!store.isReady)
                } else {
                    Label(isArchived ? "Archived chat. Restore it in Settings to continue chatting."
                                    : "Project folder unavailable. Reconnect it from the project’s context menu to continue chatting.",
                          systemImage: isArchived ? "archivebox" : "folder.badge.questionmark")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(ChatVisualStyle.pageBackground, in: RoundedRectangle(cornerRadius: ChatVisualStyle.composerCornerRadius))
                }
            }
            .frame(maxWidth: ChatVisualStyle.contentMaxWidth)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
            .padding(.horizontal, 6)
            // Keep the composer clear of the scrollbar when the inspector narrows the chat.
            .padding(.trailing, max(contentTrailingInset, 8))
            .padding(.top, 12)
            .padding(.bottom, 6)
        }
        .background(ChatVisualStyle.pageBackground)
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == "fritz" else { return .systemAction }
            guard url.pathComponents.count == 2,
                  let source = UUID(uuidString: url.lastPathComponent) else { return .discarded }
            switch url.host {
            case "past-chat": openPastChat(source)
            case "calendar-event": calendarLink = CalendarLink(id: source)
            default: return .discarded
            }
            return .handled
        })
        .alert("Low Memory for Local Model", isPresented: Binding(
            get: { canCompose && store.localMemoryWarning != nil },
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
        .onChange(of: canCompose) { _, available in
            if available {
                synchronizeModel()
                isFocused = true
            }
        }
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
        guard canCompose, !isPreparingModel else { return }
        store.retryLocalModel(warning, use8BitKVCache: use8BitKVCache, resolveMentions: browserTabs.chatScope,
                              calendar: calendar, integrations: integrations)
    }

    private var composer: ChatComposer {
        ChatComposer(
            draft: $store.mentionDraft,
            mentionRegistry: browserTabs.mentionRegistry,
            placeholder: store.messages.isEmpty ? "Ask Fritz anything" : "Ask for follow-up changes",
            canSend: store.canSend && !isPreparingModel,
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
            send: {
                guard !isPreparingModel, store.canSend else { return }
                if let model = store.selectedModel { providers.record(model) }
                store.send(resolveMentions: browserTabs.chatScope, calendar: calendar, integrations: integrations)
            },
            stop: store.stopByUser,
            attachments: store.attachments,
            isImportingAttachments: store.isImportingAttachments,
            projectPath: store.projectPath,
            projectAccess: store.projectAccess,
            projectAccessOverride: $store.projectAccessOverride,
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
        .scrollClipDisabled(extendsTranscriptBehindToolbar)
        .defaultScrollAnchor(scrollState.followsLatest ? .bottom : nil, for: .sizeChanges)
        .scrollPosition($scrollPosition)
        let messageObserved = scroller
            .onChange(of: store.revealedEntryID, initial: true) { _, entry in
                guard let entry else { return }
                scrollState = ChatScrollState(followsLatest: false)
                DispatchQueue.main.async {
                    scrollPosition.scrollTo(id: entry, anchor: .center)
                }
            }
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
            .padding(.trailing, contentTrailingInset)
            .padding(.bottom, composerHeight + 24)
        }
    }

    private var transcriptContent: some View {
        // ChatStore bounds this window. Measure Markdown rows so paging can
        // restore the reading position using their actual heights.
        let firstMessageID = store.messages.first?.id
        let lastMessageID = store.messages.last?.id
        let receipts = Dictionary(grouping: store.inboxReceipts, by: \.entryID)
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
                    saveToInbox: isActive || message.content.isEmpty ? nil : { saveToInbox(message) },
                    addFollowUp: { message in
                        store.draft = store.draft.isEmpty ? message : store.draft + "\n\n" + message
                        isFocused = true
                    }
                )
                .contextMenu {
                    if !message.content.isEmpty && !isActive {
                        Button("Save to Inbox", systemImage: "tray.and.arrow.down") { saveToInbox(message) }
                    }
                }
                .modifier(ChatHeaderBlur(isEnabled: !reduceTransparency, headerFrame: headerFrame))
                .onGeometryChange(for: CGRect?.self) { proxy in
                    isEdge ? proxy.frame(in: .scrollView) : nil
                } action: { frame in
                    rowFrames[message.id] = frame
                }
                .onDisappear { rowFrames.removeValue(forKey: message.id) }
                ForEach(receipts[message.id] ?? []) { receipt in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(receipt.approval?.title ?? receipt.title).font(.callout)
                        Text(receipt.outcome.map { "\(receipt.nextStep) · \($0)" } ?? receipt.nextStep)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .textSelection(.enabled)
                }
            }
            if store.hasNewer {
                Button("Load Newer Messages") { loadHistory(older: false) }
                    .disabled(store.isPaging)
            }
            if let activity = store.startupActivity {
                ChatTurnStatus(activity: activity)
                    .modifier(ChatHeaderBlur(isEnabled: !reduceTransparency, headerFrame: headerFrame))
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
                .modifier(ChatHeaderBlur(isEnabled: !reduceTransparency, headerFrame: headerFrame))
            }
            Color.clear
                .frame(height: max(1, composerHeight + 8))
        }
        .scrollTargetLayout()
        .frame(maxWidth: ChatVisualStyle.contentMaxWidth)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, ChatVisualStyle.horizontalPadding)
        .padding(.trailing, contentTrailingInset)
        .padding(.top, 28)
    }

    private var extendsTranscriptBehindToolbar: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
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
        guard canCompose, store.isReady, providers.hasLoadedModels, !store.isResponding, !isPreparingModel else { return }
        store.synchronizeModel(models: providers.models)
    }
}

private struct ChatHeaderBlur: ViewModifier {
    let isEnabled: Bool
    let headerFrame: CGRect
    @State private var contentFrame: CGRect = .zero
    private let blurRadius: CGFloat = 24

    private var fadeStart: CGFloat { max(headerFrame.minY, headerFrame.maxY - 28) }
    private var fadeEnd: CGFloat { headerFrame.maxY + 48 }

    // Inferno samples up to three times the blur radius. Leave transparent
    // space on every edge so the blur can extend beyond the message bounds.
    private var blurPadding: CGFloat { blurRadius * 3 }

    private func overlapsFade(_ frame: CGRect) -> Bool {
        !headerFrame.isEmpty && !contentFrame.isEmpty
            && frame.minY < fadeEnd && frame.maxY > headerFrame.minY
    }

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .onGeometryChange(for: CGRect.self) { geometry in
                    geometry.frame(in: .global)
                } action: { contentFrame = $0 }
                .overlay {
                    if overlapsFade(contentFrame) {
                        // Keep the selectable row uncomposited and fade it in
                        // with a layer of the page background.
                        headerFade(from: ChatVisualStyle.pageBackground, in: contentFrame)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .overlay {
                    let blurFrame = contentFrame.insetBy(dx: -blurPadding, dy: -blurPadding)
                    if isEnabled && overlapsFade(blurFrame) {
                        content
                            .environment(\.chatIsVisualEffectCopy, true)
                            .frame(width: contentFrame.width, height: contentFrame.height)
                            .padding(blurPadding)
                            .variableBlur(radius: blurRadius, maxSampleCount: 24, mask: blurMask(in: blurFrame))
                            .opacity(0.3)
                            .mask { headerFade(from: .white, in: blurFrame) }
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        } else {
            content
        }
    }

    private func blurMask(in frame: CGRect) -> Image {
        let bounds = CGRect(origin: .zero, size: frame.size)
        let start = CGPoint(x: 0, y: headerFrame.minY - frame.minY)
        let end = CGPoint(x: 0, y: fadeEnd - frame.minY)

        // SwiftUI can draw shader masks on its display-link queue. Capture geometry values only.
        return Image(size: bounds.size) { @Sendable context in
            context.fill(
                Path(bounds),
                with: .linearGradient(Gradient(colors: [.white, .clear]), startPoint: start, endPoint: end)
            )
        }
    }

    private func headerFade(from color: Color, in frame: CGRect) -> some View {
        LinearGradient(
            colors: [color, color.opacity(0)],
            startPoint: UnitPoint(x: 0, y: (fadeStart - frame.minY) / frame.height),
            endPoint: UnitPoint(x: 0, y: (fadeEnd - frame.minY) / frame.height)
        )
    }
}
