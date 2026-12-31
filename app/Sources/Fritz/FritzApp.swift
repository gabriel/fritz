import AppKit
import Combine
import FritzModelsRuntime
import FritzUI
import FritzUpdateUI
import FritzUpdates
import Fritz
import SwiftUI
import ToastUI

@MainActor @Observable final class FritzState {
    static let shared = FritzState(profile: LegacyProfiles.shared.current, root: FritzPaths.root,
                                   configurationRoot: FritzPaths.configurationRoot)
    let preferences: UserDefaults
    let sidebarAutosaveName: String
    let agent: AgentClient
    let providers: ProviderStore
    let workspace: WorkspaceStore
    let localChat: LocalChatRuntime
    let localModels: LocalModelRuntimeStore
    let settings: AppSettings
    let calendar: CalendarAccess
    let browserTabs: BrowserTabs
    let integrations: DesktopIntegrations
    var settingsTab: FritzSettingsTab {
        FritzSettingsTab(rawValue: settings.selectedTab) ?? .general
    }
    var projectEditor: ProjectEditorRequest?
    private var checkedInitialProject = false

    func offerFirstProject() {
        guard !checkedInitialProject, workspace.canEditProjects else { return }
        checkedInitialProject = true
        if workspace.projects.isEmpty, projectEditor == nil {
            projectEditor = ProjectEditorRequest(newProjectWith: settings, suggestedName: "First Project")
        }
    }

    init(profile: DataProfile, root: URL, configurationRoot: URL? = nil) {
        preferences = profile.preferencesSuite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
        sidebarAutosaveName = "Fritz.Projects.\(profile.id)"
        let environment = profile.environment(in: root, configurationRoot: configurationRoot)
        let executable = Bundle.main.resourceURL?.appendingPathComponent("fritz")
        let agent = AgentClient(executableURL: executable, environment: environment)
        self.agent = agent
        let modelSlot = LocalModelSlot()
        localChat = LocalChatRuntime(agent: agent, slot: modelSlot, shareLocalAPI: true)
        workspace = WorkspaceStore(agent: agent, dataDirectory: profile.directory(in: root),
                                   configurationDirectory: profile.isPrimary ? configurationRoot : nil,
                                   localChat: localChat, liveCatalog: true)
        providers = ProviderStore(agent: agent, preferences: workspace.configuration, keychainService: profile.keychainService,
                                  modelCatalog: workspace.modelCatalog)
        settings = workspace.appSettings
        browserTabs = BrowserTabs(database: workspace.database)
        calendar = CalendarAccess(database: workspace.database)
        integrations = DesktopIntegrations(database: workspace.database, agent: agent)
        let runtime = localChat
        let settings = settings
        let providers = providers
        workspace.defaultChatModel = { providers.defaultChatModel }
        settings.hanchoModel = {
            providers.hanchoModel.map { ($0.id, providers.hanchoSupportsTools) }
        }
        settings.workerModels = {
            let installed = providers.installedLocalModelIDs
            let hanchoID = providers.hanchoModel?.id
            return providers.pickerModels.filter {
                $0.connectionID != nil && $0.status != .retired
                    && $0.id != hanchoID
                    && (!$0.provider.isNative || installed.contains($0.modelID))
            }
        }
        runtime.confirmSwitch = Self.confirmModelSwitch
        localModels = LocalModelRuntimeStore(agent: agent, executableURL: executable, environment: environment,
                                             modelSlot: modelSlot, sharedChat: .init(
            confirm: { id, start in
                let name = providers.nativeModelCatalog.first { $0.id == id }?.name ?? id
                runtime.confirmStart(id, name: name, start: start)
            },
            start: { id in
                let name = providers.nativeModelCatalog.first { $0.id == id }?.name ?? id
                let model = ChatModelOption(id: id, displayName: name, provider: .fritz, modelID: id)
                let run = runtime.start(model, connectionID: nil, harness: settings.harness,
                                        quantized: settings.quantizedKVCacheModelIDs.contains(id))
                return run.localAPIEndpoint
            },
            stop: runtime.stop
        ))
        runtime.sharedChatStopped = { [weak localModels] id in localModels?.sharedChatStopped(id) }
    }

    private static func confirmModelSwitch(from current: String, to next: String, reply: @escaping (Bool) -> Void) {
        guard let window = NSApp.keyWindow else { reply(false); return }
        let alert = NSAlert()
        alert.messageText = "Switch Running Model?"
        alert.informativeText = "Switching will stop \(current), including any active requests, and start \(next)."
        alert.addButton(withTitle: "Switch Model")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { response in
            Task { @MainActor in reply(response == .alertFirstButtonReturn) }
        }
    }
    func selectSettings(_ tab: FritzSettingsTab) {
        settings.selectedTab = tab.rawValue
    }

}

@MainActor final class FritzAppDelegate: NSObject, NSApplicationDelegate {
    let workspaceActions = WorkspaceWindowActions()
    private var workspaceWindow: WorkspaceWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let state = FritzState.shared
        let agent = state.agent
        agent.start()
        state.integrations.start(agent: agent)
        // Use the original silhouette where AppKit lets the running app set its own icon.
        if #available(macOS 26.0, *),
           let iconURL = Bundle.main.url(forResource: "FritzRaven", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = icon
        }

        FritzSheetTermination.install()
        showWorkspace()
    }

    func showWorkspace() {
        guard termination == .idle else { return }
        if workspaceWindow == nil {
            let state = FritzState.shared
            let controller = WorkspaceWindowController(preferences: state.preferences,
                                                       browser: state.browserTabs.sidebar,
                                                       actions: workspaceActions) {
                FritzWorkspaceView(state: state, actions: workspaceActions)
                    .task {
                        state.localModels.startService()
                        await state.providers.refresh()
                        guard !Task.isCancelled else { return }
                        await state.localModels.refresh()
                        while !Task.isCancelled {
                            do { try await Task.sleep(for: .seconds(6 * 60 * 60)) }
                            catch { return }
                            await state.workspace.modelCatalog.refresh()
                        }
                    }
                    .onChange(of: state.workspace.modelCatalog.catalogVersion) {
                        Task {
                            await state.providers.refreshConnections()
                            await state.localModels.refresh()
                        }
                    }
            }
            controller.onClose = { [weak self] in self?.workspaceWindow = nil }
            workspaceWindow = controller
        }
        if let window = workspaceWindow?.window, window.isMiniaturized { window.deminiaturize(nil) }
        workspaceWindow?.showWindow(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWorkspace()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private enum Termination {
        case idle, shuttingDown, ready
    }

    private var termination = Termination.idle

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        switch termination {
        case .ready: return .terminateNow
        case .shuttingDown: return .terminateCancel
        case .idle: termination = .shuttingDown
        }
        FritzState.shared.integrations.stop()
        NotificationCenter.default.post(name: .closeFritzBrowser, object: nil)
        FritzState.shared.browserTabs.shutDown()
        Task {
            await FritzState.shared.workspace.shutdown()
            #if FRITZ_CHROMIUM
            if !FritzChromiumApplication.finishBrowserShutdown({
                self.terminateAfterShutdown(sender)
            }) { return }
            #endif
            terminateAfterShutdown(sender)
        }
        #if FRITZ_CHROMIUM
        // A nested AppKit termination loop can suspend Chromium's message pump
        // while browser close callbacks are still pending.
        return .terminateCancel
        #else
        // Keep the original Quit request pending so its sender sees a successful exit.
        return .terminateLater
        #endif
    }

    private func terminateAfterShutdown(_ sender: NSApplication) {
        termination = .ready
        #if FRITZ_CHROMIUM
        sender.terminate(nil)
        #else
        sender.reply(toApplicationShouldTerminate: true)
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        workspaceWindow?.saveFrame()
        FritzState.shared.localModels.stopAll()
        FritzState.shared.agent.stop()
        LegacyProfiles.shared.reopenIfNeeded()
    }
}

@main
@MainActor
enum FritzMain {
    static func main() {
        guard replaceRunningDebugApp() else { exit(EXIT_FAILURE) }
        #if FRITZ_CHROMIUM
        FritzChromiumApplication.prepare()
        let directory = FritzPaths.data.appendingPathComponent("Chromium", isDirectory: true)
        let profile = LegacyProfiles.shared.current
        _ = FritzChromiumApplication.startBrowser(dataDirectory: directory, workspace: profile.isPrimary ? nil : profile.id)
        #endif
        FritzApp.main()
    }

    private static func replaceRunningDebugApp() -> Bool {
        let bundle = Bundle.main
        guard bundle.object(forInfoDictionaryKey: "FritzReplacesRunningDebugApp") as? Bool == true,
              let identifier = bundle.bundleIdentifier else { return true }

        let current = NSRunningApplication.current
        let stagingDirectory = bundle.bundleURL.resolvingSymlinksInPath().deletingLastPathComponent()
        var previous = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter { app in
            guard app != current, !app.isTerminated,
                  let url = app.bundleURL?.resolvingSymlinksInPath(),
                  url.pathExtension == "app", url.deletingLastPathComponent() == stagingDirectory else { return false }
            // Concurrent launches only replace older instances, so they cannot wait on each other.
            if let launched = app.launchDate, let started = current.launchDate, launched != started {
                return launched < started
            }
            return app.processIdentifier < current.processIdentifier
        }

        let deadline = ProcessInfo.processInfo.systemUptime + 10
        var requested = Set<NSRunningApplication>()
        while !previous.isEmpty {
            for app in previous where app.isFinishedLaunching && !requested.contains(app) {
                if app.terminate() { requested.insert(app) }
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
            previous.removeAll { $0.isTerminated }
            if ProcessInfo.processInfo.systemUptime >= deadline, !previous.isEmpty {
                let alert = NSAlert()
                alert.messageText = "Couldn’t Restart Fritz"
                alert.informativeText = "Close the previous debug instance of Fritz, then open this app again."
                alert.alertStyle = .warning
                NSApplication.shared.activate()
                alert.runModal()
                return false
            }
        }
        return true
    }
}

struct FritzApp: App {
    private static let menuBarIcon: NSImage? = {
        guard let url = Bundle.main.url(forResource: "FritzMark", withExtension: "svg"),
              let image = NSImage(contentsOf: url) else { return nil }
        let height: CGFloat = 18
        image.size = NSSize(width: height * image.size.width / image.size.height, height: height)
        image.isTemplate = true
        image.accessibilityDescription = "Fritz"
        return image
    }()

    private var preferences: UserDefaults { state.preferences }
    @NSApplicationDelegateAdaptor(FritzAppDelegate.self) private var delegate
    @State private var state = FritzState.shared
    @StateObject private var updater = AppUpdater(updateChannel: AppUpdateChannel(rawValue: FritzState.shared.settings.updateChannel) ?? .release)
    @Environment(\.openWindow) private var openWindow

    init() {
        (AppAppearance(rawValue: FritzState.shared.settings.appearance) ?? .system).apply(to: NSApplication.shared)
    }

    var body: some Scene {
        @Bindable var settings = state.settings

        Window("Chat Context", id: "chat-context") {
            Group {
                if let chat = state.workspace.selectedChat {
                    ChatContextView(chat: chat, settings: state.settings, tabs: state.browserTabs,
                                    calendar: state.calendar, integrations: state.integrations)
                        .id(chat.threadID)
                        .disabled(state.workspace.isEditing)
                } else if state.workspace.isLoading {
                    ProgressView("Opening Chat")
                } else {
                    ContentUnavailableView("Chat Unavailable", systemImage: "exclamationmark.triangle",
                                           description: Text(state.workspace.error ?? "Open a chat to see its context."))
                }
            }
            .frame(minWidth: 780, minHeight: 500)
            .fritzWindowBackground(resizable: true)
        }
        .defaultAppStorage(preferences)
        .defaultSize(width: 900, height: 640)
        .defaultLaunchBehavior(.suppressed)
        .windowResizability(.contentMinSize)
        .fritzWindowStyle()
        .commands {
            CommandGroup(replacing: .appInfo) {
                let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Fritz"
                Button("About \(appName)") {
                    guard let icon = NSApp.applicationIconImage.copy() as? NSImage else { return }
                    icon.isTemplate = true
                    NSApp.orderFrontStandardAboutPanel(options: [.applicationIcon: icon])
                }
                CheckForUpdatesCommand(updater: updater)
            }
            ChatWorkspaceCommands(
                canStartChat: state.workspace.canStartChat && state.projectEditor == nil,
                canCreateProject: state.workspace.canEditProjects && state.projectEditor == nil,
                canStop: state.workspace.selectedChat?.isResponding == true,
                newChat: { Task { await state.workspace.switchChat() } },
                newProject: { state.projectEditor = ProjectEditorRequest(newProjectWith: state.settings) },
                stop: { state.workspace.selectedChat?.stopByUser() },
                showWorkspace: delegate.showWorkspace
            ) {
                if LegacyProfiles.shared.all.count > 1 {
                    Menu("Open Legacy Data") {
                        ForEach(LegacyProfiles.shared.all) { profile in
                            Button(profile.name) {
                                let profiles = LegacyProfiles.shared
                                profiles.perform { try profiles.select(profile.id) }
                            }
                            .disabled(profile == LegacyProfiles.shared.current)
                        }
                    }
                }
            } fileActions: {
                Button("New Remote Model") { openWindow(id: "remote-models") }
            } modelActions: {
                Button("Remote Models…") { openWindow(id: "remote-models") }
            }
        }
        .commands {
            CommandGroup(after: .sidebar) {
                Button("Toggle Sidebar", action: delegate.workspaceActions.toggleSidebar)
                    .keyboardShortcut("s", modifiers: [.control, .command])
                    .disabled(!delegate.workspaceActions.isKey || state.projectEditor?.creating == true)
            }
            CommandGroup(before: .singleWindowList) {
                if !delegate.workspaceActions.isOpen {
                    Button("Fritz", action: delegate.showWorkspace)
                }
            }
            BrowserCommands(sidebar: state.browserTabs.sidebar, showBrowser: showBrowser, actions: delegate.workspaceActions)
        }

        Window("Web Research", id: "research") {
            ResearchWindow(workspace: state.workspace)
                .fritzWindowBackground()
        }
        .defaultSize(width: 1000, height: 800)
        .defaultLaunchBehavior(.suppressed)
        .fritzWindowStyle()

        LocalModelsWindow {
            @Bindable var settings = state.settings
            let chat = state.workspace.selectedChat
            ModelsCatalogView(store: state.providers, runtime: state.localModels, location: .local,
                              automaticContextFits: state.localChat.automaticContextFits,
                              chatModel: state.localChat.current?.status,
                              quantizedKVCacheModelIDs: $settings.quantizedKVCacheModelIDs,
                              modelSettingsError: settings.error) { [weak chat] model in
                guard let chat, chat.isReady, !chat.isResponding, state.workspace.selectedChat === chat else { return }
                if let editor = state.projectEditor, editor.composerPlan?.threadID == chat.threadID {
                    editor.composerPlan?.select(model)
                } else {
                    chat.select(model)
                    state.providers.record(model)
                }
            }
        }
        .defaultAppStorage(preferences)

        Window("Remote Models", id: "remote-models") {
            RemoteModelsView(state: state)
                .frame(minWidth: 800, minHeight: 520)
        }
        .defaultAppStorage(preferences)
        .defaultSize(width: 900, height: 620)
        .defaultLaunchBehavior(.suppressed)
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: true))

        Settings {
            FritzSettingsView(state: state, updater: updater)
        }
        .defaultAppStorage(preferences)
        .defaultSize(width: 840, height: 560)
        .windowResizability(.contentMinSize)
        .fritzWindowStyle()

        MenuBarExtra(isInserted: $settings.showsMenuBarExtra) {
            Button("Show Fritz", action: showWorkspace)
            Button("Show Browser", action: showBrowser)

            Divider()

            Button("Local Models") { showWindow("local-models") }
            Button("Remote Models") { showWindow("remote-models") }
            SettingsLink {
                Text("Settings…")
            }

            Divider()

            Button("Quit Fritz") { NSApp.terminate(nil) }
        } label: {
            if let icon = Self.menuBarIcon {
                Image(nsImage: icon)
            } else {
                Text("Fritz")
            }
        }
        .menuBarExtraStyle(.menu)
    }

    private func showBrowser() {
        state.browserTabs.sidebar.show()
        showWorkspace()
    }

    private func showWorkspace() {
        NSApp.activate()
        delegate.showWorkspace()
    }

    private func showWindow(_ id: String) {
        NSApp.activate()
        openWindow(id: id)
    }
}

private struct ChatScrollEdge: ViewModifier {
    @State private var scrolled = false

    func body(content: Content) -> some View {
        GeometryReader { geometry in
            // Inset the first row, but let the rounded surface extend behind the toolbar.
            let top = geometry.safeAreaInsets.top
            content
                .onScrollGeometryChange(for: Bool.self) {
                    $0.contentOffset.y + $0.contentInsets.top > 0
                } action: { _, value in scrolled = value }
                .safeAreaPadding(.top, top)
                .chatDetailSurface()
                .overlay(alignment: .top) {
                    if scrolled && top > 0 {
                        Rectangle()
                            .fill(.ultraThinMaterial)
                            .mask(LinearGradient(colors: [.black, .black, .clear],
                                                 startPoint: .top, endPoint: .bottom))
                            .frame(height: top + 12)
                            .allowsHitTesting(false)
                    }
                }
                .ignoresSafeArea(.container, edges: .top)
        }
    }
}

struct FritzWorkspaceView: View {
    @Bindable var state: FritzState
    let actions: WorkspaceWindowActions
    @Environment(\.openWindow) private var openWindow
    private var browserTabs: BrowserTabs { state.browserTabs }
    @State private var showsHistory = false
    @State private var showsWork = false
    @State private var memories: MemoryRequest?
    @State private var selectedModelStatus: LocalModelStatus?
    @State private var evaluatingDecisionID: String?

    var body: some View {
        BrowserWorkspace(tabs: browserTabs, actions: actions) { width in
            content(width: width).toastHost(state.workspace.errorToasts)
        }
            .task {
                await state.workspace.restoreConversation()
                state.offerFirstProject()
            }
            .task(id: state.agent.isRunning) { await watchLocalDecisions() }
            .task { await state.calendar.refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await state.calendar.refresh() }
            }
            .onChange(of: browserTabs.mentionItems, initial: true) { _, items in
                browserTabs.updateMentionRegistry(items)
            }
            .sheet(item: $memories) { request in
                FritzMemorySettingsView(agent: state.agent, generation: state.settings.memoryGeneration, request: request)
            }
            .sheet(item: $selectedModelStatus) { model in
                LocalModelStatusSheet(store: state.providers, runtime: state.localModels,
                                      modelID: model.id, name: model.name,
                                      activeModel: {
                    activeLocalModels(localModelInstances).first { $0.id == model.id }
                }, canStopChats: {
                    state.localChat.current.map { $0.status.id == model.id && $0.status.phase != .stopping } ?? false
                }, stopChats: {
                    state.localChat.stop(model.id)
                })
            }
    }

    @ViewBuilder private func content(width: CGFloat) -> some View {
        if let request = state.projectEditor, request.creating {
            ProjectEditor(state: state, request: request)
        } else {
            ProjectsSplitView(state: state, actions: actions, width: width) {
                ProjectsSidebar(workspace: state.workspace, editor: $state.projectEditor)
                    .defaultAppStorage(state.preferences)
            } detail: {
                workspace.defaultAppStorage(state.preferences)
                    .modifier(ChatScrollEdge())
            }
            // The split supplies the full-height sidebar material. Its child
            // hosting controllers keep their own safe areas for rows and chat.
            .ignoresSafeArea(.container, edges: .top)
            .toolbar { workspaceToolbar }
            .sheet(item: $state.projectEditor) { request in
                ProjectEditor(state: state, request: request)
            }
        }
    }

    private func openModels(_ location: ModelsLocation) {
        openWindow(id: location == .local ? "local-models" : "remote-models")
    }

    private var configureOrchestration: (() -> Void)? {
        guard let project = state.workspace.selectedChat?.project else { return nil }
        return { state.projectEditor = ProjectEditorRequest(project: project) }
    }

    private var workspace: some View {
        Group {
            if let chat = state.workspace.selectedChat {
                ChatView(store: chat, providers: state.providers, localModels: state.localModels,
                         openModels: openModels, configureOrchestration: {
                             state.projectEditor = ProjectEditorRequest(composer: chat)
                         },
                         browserTabs: browserTabs, calendar: state.calendar, integrations: state.integrations,
                         showMemories: { memories = $0 })
                    .id(chat.threadID)
                    .disabled(state.workspace.isEditing)
            } else if state.workspace.isLoading {
                ProgressView("Opening Chat")
            } else if state.workspace.projects.isEmpty, state.workspace.canSave {
                ChatNewProjectButton {
                    state.projectEditor = ProjectEditorRequest(newProjectWith: state.settings, suggestedName: "First Project")
                }
                .disabled(!state.workspace.canEditProjects)
            } else {
                ContentUnavailableView("Chat Unavailable", systemImage: "exclamationmark.triangle",
                                       description: Text(state.workspace.error ?? "Could not open the conversation."))
            }
        }
    }

    // Publish chat items from the window's root hosting controller. A child
    // hosting controller inside an AppKit split has no SwiftUI toolbar parent.
    @ToolbarContentBuilder private var workspaceToolbar: some ToolbarContent {
        ChatWorkspaceToolbar(
            projectName: state.workspace.selectedChat?.project?.name, folder: state.workspace.selectedChat?.contextFolder,
            canStart: state.workspace.canStartChat, canSwitch: state.workspace.canSwitchChat,
            newChat: { Task { await state.workspace.switchChat() } }, showsHistory: $showsHistory
        ) {
            ChatHistory(workspace: state.workspace)
        } navigation: {
            let usage = state.workspace.selectedChat?.contextUsage?.tokenDescription
            Button("Context", systemImage: "brain") { openWindow(id: "chat-context") }
                .help(usage.map { "Context · " + $0 } ?? "Context")
                .accessibilityValue(usage ?? "")
                .disabled(state.workspace.selectedChat?.isReady != true || state.workspace.isEditing)
            let browserTitle = browserTabs.sidebar.isPresented ? "Hide Browser" : "Show Browser"
            Button(browserTitle, systemImage: "safari") { browserTabs.sidebar.toggle() }
                .help(browserTitle + " (⌘2)")
        } actions: {
            Button("Tasks and Artifacts", systemImage: "checklist") { showsWork.toggle() }
                .help(showsWork ? "Hide Tasks and Artifacts" : "Show Tasks and Artifacts")
                .disabled(state.workspace.selectedChat?.isReady != true || state.workspace.isEditing)
                .popover(isPresented: $showsWork, arrowEdge: .bottom) {
                    if let chat = state.workspace.selectedChat {
                        ChatWorkPopover(store: chat).id(chat.threadID)
                    }
                }
            let instances = localModelInstances
            ModelStatusButton(models: activeLocalModels(instances), chatModel: state.localChat.current?.status,
                              modelWeights: modelWeightBytes(instances), statusName: \.statusName,
                              openLocalModels: { openModels(.local) }, additionalActions: modelActions) {
                selectedModelStatus = $0
            }
        }
    }

    private var modelActions: [ModelStatusButton.Shortcut] {
        var actions = [ModelStatusButton.Shortcut("Remote Models", systemImage: "cloud") { openModels(.remote) }]
        if let configureOrchestration {
            actions.append(.init("Orchestration", systemImage: OrchestrationButton.systemImage,
                                 hint: "Opens Project Settings", action: configureOrchestration))
        }
        return actions
    }

    private func watchLocalDecisions() async {
        let agent = state.agent
        evaluatingDecisionID = nil
        guard agent.isRunning else { return }
        let id = UUID().uuidString
        defer {
            if agent.hasPendingRequest(id) { agent.cancel(id) }
        }
        struct Activity: Decodable { let modelId: String? }
        do {
            for try await data in agent.stream(method: "decisions.watchLocal", id: id) {
                try Task.checkCancellation()
                evaluatingDecisionID = try JSONDecoder().decode(Activity.self, from: data).modelId
            }
        } catch {
            guard !Task.isCancelled else { return }
            evaluatingDecisionID = nil
            if agent.isRunning {
                state.workspace.errorToasts.show("Local decision status unavailable: \(error.localizedDescription)", severity: .error)
            }
        }
    }

    private var localModelInstances: [LocalModelStatus] {
        let chatModel = state.localChat.current?.status
        var models = state.localModels.sessions.compactMap { id, session in
            guard id != chatModel?.id else { return nil as LocalModelStatus? }
            return LocalModelStatus(id: id, session: session,
                                    name: state.providers.nativeModelCatalog.first { $0.id == id }?.name)
        }
        if let chatModel { models.append(chatModel) }
        if let id = evaluatingDecisionID {
            if let index = models.firstIndex(where: { $0.id == id }) {
                if models[index].phase == .loaded { models[index].phase = .running }
            } else {
                let name = NativeModelDescriptor.decisionCatalog.first { $0.id == id }?.name ?? id
                models.append(LocalModelStatus(id: id, name: name, phase: .running))
            }
        }
        return models
    }

    private func modelWeightBytes(_ instances: [LocalModelStatus]) -> UInt64? {
        var total: UInt64 = 0
        for instance in instances where instance.memory == nil {
            guard instance.phase != .starting,
                  let weights = state.providers.nativeModelCatalog.first(where: { $0.id == instance.id })?.residentWeightBytes else { return nil }
            total += weights
        }
        return total
    }

    private func activeLocalModels(_ instances: [LocalModelStatus]) -> [LocalModelStatus] {
        var models: [String: LocalModelStatus] = [:]
        for var model in instances {
            if let current = models[model.id] {
                if (current.phase.rawValue, current.loadProgress ?? -1) >=
                   (model.phase.rawValue, model.loadProgress ?? -1) {
                    model = current
                }
            }
            models[model.id] = model
        }
        return models.values.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }
}

extension LocalModelStatus {
    var statusName: String {
        NativeModelDescriptor.decisionCatalog.contains { $0.id == id } ? "\(name) (Decision)" : name
    }

    init?(id: String, session: ModelsRuntimeSession, name: String?) {
        let phase: Phase
        switch session.status {
        case .starting: phase = .starting
        case .running: phase = .loaded
        case .stopping: phase = .stopping
        case .stopped, .failed: return nil
        }
        self.init(id: id, name: name ?? id,
                  phase: phase, loadProgress: session.loadProgress)
    }
}
