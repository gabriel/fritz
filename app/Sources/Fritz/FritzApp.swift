import AppKit
import Combine
import FritzUI
import FritzUpdates
import Fritz
import SwiftUI
import ToastUI
import UserNotifications

@MainActor @Observable final class FritzState {
    static let shared = FritzState()
    let agent: AgentClient
    let providers: ProviderStore
    let workspace: WorkspaceStore
    let localChat: LocalChatRuntime
    let localModels: LocalModelRuntimeStore
    let settings: AppSettings
    let calendar: CalendarAccess
    let browserTabs: BrowserTabs
    @ObservationIgnored lazy var inboxConditions = InboxConditionRunner(state: self)
    let linear: LinearStore
    let github: GitHubIntegration
    let integrations: DesktopIntegrations
    var settingsTab: FritzSettingsTab {
        FritzSettingsTab(rawValue: settings.selectedTab) ?? .general
    }
    var localDecisionCatalogRequest: UUID?
    var remoteDecisionCatalogRequest: UUID?
    var isBrowserPresented = false
    var isCreatingProject = false

    init() {
        let agent = AgentClient()
        self.agent = agent
        let modelSlot = LocalModelSlot()
        localChat = LocalChatRuntime(agent: agent, slot: modelSlot, shareLocalAPI: true)
        workspace = WorkspaceStore(agent: agent, localChat: localChat)
        providers = ProviderStore(agent: agent, database: workspace.database, modelCatalog: workspace.modelCatalog)
        settings = workspace.appSettings
        github = GitHubIntegration(database: workspace.database, inbox: workspace.inbox)
        browserTabs = BrowserTabs(database: workspace.database)
        calendar = CalendarAccess(database: workspace.database)
        linear = LinearStore(agent: agent, database: workspace.database)
        integrations = DesktopIntegrations(database: workspace.database, agent: agent, linear: linear)
        let runtime = localChat
        let settings = settings
        let providers = providers
        runtime.confirmSwitch = Self.confirmModelSwitch
        localModels = LocalModelRuntimeStore(agent: agent, modelSlot: modelSlot, sharedChat: .init(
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
    var inboxModels: [ChatModelOption] {
        providers.models.filter { model in
            model.category == .llm && providers.connections.contains(where: { $0.id == model.connectionID })
                && (model.provider != .fritz || providers.installedLocalModelIDs.contains(model.modelID))
        }
    }

    var inboxDefaultModel: ChatModelOption? {
        if let id = settings.inboxModelID { return inboxModels.first { $0.id == id } }
        guard let connection = providers.connections.first(where: { $0.id == providers.registry.defaultConnectionId }) else {
            return nil
        }
        return inboxModels.first { $0.connectionID == connection.id && $0.modelID == connection.modelID }
    }

    func newThread() {
        guard workspace.canSave, !workspace.isEditing else { return }
        if let project = workspace.selectedProject ?? workspace.projects.first(where: { workspace.isAvailable($0) }) {
            Task {
                await workspace.createThread(in: project.id) {
                    guard let model = runningChatModel else { return nil }
                    if model.connectionID != nil { return model }
                    let prepared = try await providers.prepareLocalModel(model)
                    return runningChatModel?.modelID == model.modelID ? prepared : nil
                }
            }
        } else { isCreatingProject = true }
    }

    private var runningChatModel: ChatModelOption? {
        let residentID = localChat.current.flatMap { $0.isLoaded ? $0.status.id : nil }
        return providers.availableModels.first { model in
            guard model.provider == .fritz else { return false }
            if let residentID { return model.modelID == residentID }
            return localModels.sessions[model.modelID]?.status == .running
        }
    }

    func selectSettings(_ tab: FritzSettingsTab) {
        settings.selectedTab = tab.rawValue
    }

}

@MainActor final class FritzAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        await MainActor.run { FritzState.shared.workspace.showInbox() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        let state = FritzState.shared
        let agent = state.agent
        agent.start()
        Task {
            await state.linear.restore()
            state.linear.startListening()
        }
        state.integrations.start(agent: agent)
        // Use the original silhouette where AppKit lets the running app set its own icon.
        if #available(macOS 26.0, *),
           let iconURL = Bundle.main.url(forResource: "FritzRaven", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = icon
        }

        NotificationCenter.default.addObserver(
            self, selector: #selector(windowDidBecomeKey(_:)),
            name: NSWindow.didBecomeKeyNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowWillBeginSheet(_:)),
            name: NSWindow.willBeginSheetNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowDidUpdate(_:)),
            name: NSWindow.didUpdateNotification, object: nil
        )
        for window in NSApp.windows {
            window.preventsApplicationTerminationWhenModal = false
        }
    }

    @objc private func windowDidBecomeKey(_ notification: Notification) {
        (notification.object as? NSWindow)?.preventsApplicationTerminationWhenModal = false
    }

    @objc private func windowWillBeginSheet(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        window.preventsApplicationTerminationWhenModal = false
        // The sheet is attached after this notification is sent.
        DispatchQueue.main.async {
            window.attachedSheet?.preventsApplicationTerminationWhenModal = false
        }
    }

    @objc private func windowDidUpdate(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window.isSheet, window.preventsApplicationTerminationWhenModal else { return }
        // SwiftUI can finalize a fitted sheet's modal policy after it becomes key.
        DispatchQueue.main.async { [weak window] in
            guard let window, window.isSheet, window.preventsApplicationTerminationWhenModal else { return }
            window.preventsApplicationTerminationWhenModal = false
        }
    }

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
        FritzState.shared.inboxConditions.shutdown()
        FritzState.shared.github.stop()
        FritzState.shared.linear.stopListening()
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
        // A nested AppKit termination loop can suspend Chromium's message pump
        // while browser close callbacks are still pending.
        return .terminateCancel
    }

    private func terminateAfterShutdown(_ sender: NSApplication) {
        termination = .ready
        sender.terminate(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        FritzState.shared.localModels.stopAll()
        FritzState.shared.agent.stop()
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
        _ = FritzChromiumApplication.startBrowser(dataDirectory: directory)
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

    private let preferences = (Bundle.main.object(forInfoDictionaryKey: "FritzPreferencesSuite") as? String)
        .flatMap(UserDefaults.init(suiteName:)) ?? .standard
    @NSApplicationDelegateAdaptor(FritzAppDelegate.self) private var delegate
    @State private var state = FritzState.shared
    @StateObject private var updater = AppUpdater(updateChannel: AppUpdateChannel(rawValue: FritzState.shared.settings.updateChannel) ?? .release)
    @Environment(\.openWindow) private var openWindow

    init() {
        (AppAppearance(rawValue: FritzState.shared.settings.appearance) ?? .system).apply(to: NSApplication.shared)
    }

    var body: some Scene {
        @Bindable var state = state
        @Bindable var settings = state.settings

        Window("Fritz", id: "main") {
            FritzWorkspaceView(state: state)
                .task {
                    // The first SwiftUI task can run before the app delegate's launch callback.
                    state.agent.start()
                    state.localModels.startService()
                    state.github.start()
                    await state.providers.refresh()
                    state.inboxConditions.start()
                    await state.localModels.refresh()
                }
        }
        .defaultAppStorage(preferences)
        .defaultSize(width: 1080, height: 760)
        .fritzWindowStyle()
        .commands {
            SidebarCommands()
            CommandGroup(replacing: .appInfo) {
                let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Fritz"
                Button("About \(appName)") {
                    guard let icon = NSApp.applicationIconImage.copy() as? NSImage else { return }
                    icon.isTemplate = true
                    NSApp.orderFrontStandardAboutPanel(options: [.applicationIcon: icon])
                }
                CheckForUpdatesCommand(updater: updater)
            }
            CommandGroup(replacing: .newItem) {
                Button("New Project…") { state.isCreatingProject = true; openWindow(id: "main") }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("New Chat", action: newChat)
                    .keyboardShortcut("n")
                    .disabled(!canStartChat)
                Divider()
                Button("New Local Model") { openWindow(id: "local-models") }
                Button("New Remote Model") { openWindow(id: "remote-models") }
            }
            CommandGroup(after: .toolbar) {
                Button(state.settings.showsStatusBar ? "Hide Status Bar" : "Show Status Bar") {
                    state.settings.showsStatusBar.toggle()
                }
            }
            CommandMenu("Chat") {
                Button("Show Chat") { openWindow(id: "main") }.keyboardShortcut("1")
                Button("Stop Response") { state.workspace.selectedChat?.stopByUser() }.keyboardShortcut(".")
                    .disabled(state.workspace.selectedChat?.isResponding != true)
            }
            CommandMenu("Models") {
                Button("Local Models…") { openWindow(id: "local-models") }
                Button("Remote Models…") { openWindow(id: "remote-models") }
            }
        }
        .commands {
            BrowserCommands(showBrowser: showBrowser)
        }

        Window("Local Models", id: "local-models") {
            @Bindable var settings = state.settings
            let chat = state.workspace.selectedChat
            ModelsCatalogView(store: state.providers, runtime: state.localModels, location: .local,
                              decisionFilterRequest: $state.localDecisionCatalogRequest,
                              automaticContextFits: state.localChat.automaticContextFits,
                              quantizedKVCacheModelIDs: $settings.quantizedKVCacheModelIDs,
                              modelSettingsError: settings.error) { [weak chat] model in
                guard let chat, chat.isReady, !chat.isResponding, state.workspace.selectedChat === chat,
                      state.workspace.selectedThread?.isArchived == false,
                      let project = state.workspace.selectedProject, state.workspace.isAvailable(project) else { return }
                chat.select(model)
                state.providers.record(model)
            }
            .frame(minWidth: 860, minHeight: 400)
        }
        .defaultAppStorage(preferences)
        .defaultSize(width: 900, height: 620)
        .defaultLaunchBehavior(.suppressed)
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: true))

        Window("Remote Models", id: "remote-models") {
            ModelsCatalogView(store: state.providers, runtime: state.localModels, location: .remote,
                              decisionFilterRequest: $state.remoteDecisionCatalogRequest)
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
            Button("Show Fritz") { showWindow("main") }
            Button("New Chat", action: newChat)
                .disabled(!canStartChat)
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

    private var canStartChat: Bool {
        let workspace = state.workspace
        return workspace.canSave && !workspace.isEditing &&
            (workspace.projects.isEmpty || workspace.canCreateThread)
    }

    private func newChat() {
        state.newThread()
        showWindow("main")
    }

    private func showBrowser() {
        state.isBrowserPresented = true
        showWindow("main")
    }

    private func showWindow(_ id: String) {
        NSApp.activate()
        openWindow(id: id)
    }
}

private struct FritzWorkspaceView: View {
    @Bindable var state: FritzState
    @Environment(\.openWindow) private var openWindow
    private var browserTabs: BrowserTabs { state.browserTabs }
    @State private var browserOpeningID = 0
    @State private var workspaceWidth: CGFloat = 900
    @State private var chatHeaderFrame: CGRect = .zero
    @State private var selectedModelStatus: LocalModelStatus?

    var body: some View {
        VStack(spacing: 0) {
            workspace
            if state.settings.showsStatusBar {
                let instances = localModelInstances
                FritzStatusBar(models: activeLocalModels(instances), modelWeights: modelWeightBytes(instances),
                               contextUsage: state.workspace.selectedChat?.contextUsage) {
                    selectedModelStatus = $0
                }
            }
        }
        .fritzWindowBackground()
        .frame(minWidth: 900, minHeight: 620)
        .toastHost(state.workspace.errorToasts)
        .task { await state.workspace.restore() }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            state.workspace.inbox.wakeDueRequests()
            state.linear.wakeDueSnoozes()
            Task { await state.workspace.refreshAvailability() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await state.workspace.refreshAvailability() }
        }
        .onChange(of: state.github.account?.id) { _, accountID in
            if accountID == nil, state.workspace.destination == .github { state.workspace.showInbox() }
        }
        .onChange(of: browserTabs.session) { browserTabs.saveSession() }
        .onChange(of: state.isBrowserPresented ? browserTabs.selectedTab?.id : nil, initial: true) {
            if state.isBrowserPresented { browserTabs.selectedTab?.activate() }
        }
        .onChange(of: browserTabs.mentionItems, initial: true) { _, items in
            browserTabs.updateMentionRegistry(items)
        }
        .sheet(isPresented: $state.isCreatingProject) { NewProjectSheet(workspace: state.workspace) }
        .sheet(item: $selectedModelStatus) { model in
            LocalModelStatusSheet(store: state.providers, runtime: state.localModels,
                                  modelID: model.id, name: model.name,
                                  activeStatus: {
                activeLocalModels(localModelInstances).first { $0.id == model.id }?.title
            }, canStopChats: {
                state.localChat.current.map { $0.status.id == model.id && $0.status.phase != .stopping } ?? false
            }, stopChats: {
                state.localChat.stop(model.id)
            })
        }
    }

    private var workspace: some View {
        NavigationSplitView {
            ProjectsSidebar(workspace: state.workspace, linear: state.linear, github: state.github)
                .frame(minWidth: 240, idealWidth: 280, maxWidth: 360)
                .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 360)
        } detail: {
            let trailingInset: CGFloat = 8
            VStack(spacing: 0) {
                if state.workspace.destination == .linear, state.linear.connection != nil {
                    LinearBrowserView(state: state)
                } else if state.workspace.destination == .github, let account = state.github.account {
                    GitHubWorkspaceView(state: state)
                        .id(account.id)
                } else if state.workspace.destination != .chat {
                    InboxView(state: state) { location in
                        openWindow(id: location == .local ? "local-models" : "remote-models")
                    }
                } else if let project = state.workspace.selectedProject,
                   let thread = state.workspace.selectedThread, let chat = state.workspace.selectedChat {
                    let chatView = ChatView(store: chat, providers: state.providers,
                                            localModels: state.localModels,
                                            openModels: { openWindow(id: $0 == .local ? "local-models" : "remote-models") },
                                            headerFrame: chatHeaderFrame,
                                            contentTrailingInset: state.isBrowserPresented ? 0 : trailingInset,
                                            isProjectFolderAvailable: state.workspace.isAvailable(project),
                                            isArchived: thread.isArchived,
                                            browserTabs: browserTabs,
                                            calendar: state.calendar, integrations: state.integrations,
                                            openPastChat: { source in
                                                Task { await state.workspace.openPastChat(source, from: thread.id) }
                                            },
                                            saveToInbox: { message in
                                                guard state.inboxDefaultModel != nil, state.agent.isRunning else {
                                                    state.workspace.showInbox()
                                                    state.workspace.error = "Choose an available default chat model in New Request before saving messages to Inbox."
                                                    return
                                                }
                                                let projectID = project.id == ProjectRepository.standaloneID ? nil : project.id
                                                Task {
                                                    await state.workspace.captureChatMessage(
                                                        message, projectID: projectID, threadID: thread.id)
                                                }
                                            })
                        .task { await state.calendar.refresh() }
                        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                            Task { await state.calendar.refresh() }
                        }
                        .id(thread.id)
                    Group {
                        if #available(macOS 26.0, *) {
                            GeometryReader { geometry in
                                // Extend real transcript content behind the toolbar;
                                // reserve its inset for the sharp foreground title.
                                chatView
                                    .safeAreaInset(edge: .top, spacing: 0) {
                                        chatHeader(projectName: project.name,
                                                   threadTitle: thread.title)
                                            .padding(.top, geometry.safeAreaInsets.top)
                                            .onGeometryChange(for: CGRect.self) {
                                                $0.frame(in: .global)
                                            } action: { chatHeaderFrame = $0 }
                                    }
                                    .scrollEdgeEffectHidden(for: .top)
                                    .clipShape(RoundedRectangle(cornerRadius: FritzWindowStyle.cornerRadius, style: .continuous))
                                    .ignoresSafeArea(.container, edges: .top)
                            }
                        } else {
                            chatView
                                .safeAreaInset(edge: .top, spacing: 0) {
                                    chatHeader(projectName: project.name,
                                               threadTitle: thread.title)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: FritzWindowStyle.cornerRadius, style: .continuous))
                        }
                    }
                    .background(FritzWindowStyle.workspaceBackground)
                } else {
                    FritzWindowStyle.workspaceBackground
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.leading, 4)
            .padding(.trailing, state.isBrowserPresented ? trailingInset : 0)
            .padding(.bottom, 8)
            .background { FritzWorkspaceBackground().ignoresSafeArea() }
        }
        .navigationSplitViewStyle(.prominentDetail)
        .onChange(of: state.isBrowserPresented, initial: true) { _, isPresented in
            if isPresented {
                browserOpeningID += 1
            }
        }
        .inspector(isPresented: $state.isBrowserPresented) {
            WorkspaceRightPanel(tabs: browserTabs)
                .background(BrowserInspectorSizing(openingID: browserOpeningID))
                .inspectorColumnWidth(min: 320, ideal: 320, max: max(320, workspaceWidth))
        }
        .transaction(value: state.isBrowserPresented) { transaction in
            transaction.disablesAnimations = true
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
            workspaceWidth = $0
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                WindowNewItemMenu(canCreateThread: state.workspace.canCreateThread,
                                  createProject: { state.isCreatingProject = true },
                                  createThread: state.newThread,
                                  createRemoteModel: { openWindow(id: "remote-models") },
                                  createLocalModel: { openWindow(id: "local-models") })
                newThreadToolbarButton
            }
            ToolbarItemGroup(placement: .principal) {
                Button("Local Models", systemImage: "cpu") { openWindow(id: "local-models") }
                    .labelStyle(.iconOnly)
                    .buttonStyle(FritzButtonStyle(.toolbar))
                    .help("Local Models")
                Button("Remote Models", systemImage: "cloud") { openWindow(id: "remote-models") }
                    .labelStyle(.iconOnly)
                    .buttonStyle(FritzButtonStyle(.toolbar))
                    .help("Remote Models")
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Toggle Browser", systemImage: "safari") {
                    state.isBrowserPresented.toggle()
                }
                .labelStyle(.iconOnly)
                .help(state.isBrowserPresented ? "Hide Browser" : "Show Browser")
                .accessibilityValue(state.isBrowserPresented ? "Shown" : "Hidden")
            }
        }
    }

    private func chatHeader(projectName: String, threadTitle: String) -> some View {
        HStack(spacing: 8) {
            Text(projectName).foregroundStyle(.secondary)
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
            Text(threadTitle).lineLimit(1).truncationMode(.tail)
            Spacer()
        }
        .font(.callout)
        .padding(.horizontal, 20).padding(.vertical, 14)
    }

    private var newThreadToolbarButton: some View {
        Button("New Chat", systemImage: "square.and.pencil", action: state.newThread)
            .labelStyle(.iconOnly).help("New Chat (⌘N)")
            .disabled(!state.workspace.canCreateThread)
    }

    private var localModelInstances: [LocalModelStatus] {
        let chatModel = state.localChat.current?.status
        let resident = state.localModels.sessions.compactMap { id, session in
            guard id != chatModel?.id else { return nil as LocalModelStatus? }
            return LocalModelStatus(id: id, session: session,
                                    name: state.providers.nativeModelCatalog.first { $0.id == id }?.name)
        }
        if let chatModel { return resident + [chatModel] }
        return resident
    }

    private func modelWeightBytes(_ instances: [LocalModelStatus]) -> UInt64? {
        var total: UInt64 = 0
        for instance in instances {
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

struct LocalModelStatus: Identifiable {
    enum Phase: Int {
        case loaded, running, stopping, starting

        var title: String {
            switch self {
            case .loaded: "Loaded"
            case .starting: "Starting"
            case .running: "Running"
            case .stopping: "Stopping"
            }
        }
    }

    let id: String
    let name: String
    var phase: Phase
    var loadProgress: Double?

    init(id: String, name: String, phase: Phase, loadProgress: Double? = nil) {
        self.id = id
        self.name = name
        self.phase = phase
        self.loadProgress = loadProgress
    }

    var title: String {
        guard phase == .starting else { return phase.title }
        return ModelsRuntimeSession.startupTitle(loadProgress: loadProgress)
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

private struct FritzStatusBar: View {
    let models: [LocalModelStatus]
    let modelWeights: UInt64?
    let contextUsage: ChatContextUsage?
    let selectModel: (LocalModelStatus) -> Void
    @State private var freeMemory: UInt64?
    private let totalMemory = ProcessInfo.processInfo.physicalMemory

    var body: some View {
        let free = freeMemory.map { "\(gibibytes($0))G" } ?? "—"
        let weights = modelWeights.flatMap { $0 > 0 ? gibibytes($0) : nil }
        let total = gibibytes(totalMemory)
        let memorySummary = "\(free) / \(total)G (free)" + (weights.map { " · \($0)G weights" } ?? "")
        let spokenFree = freeMemory.map { "\(gibibytes($0)) GiB free" } ?? "Free memory unavailable"
        let spokenMemory = "\(spokenFree), \(total) GiB total" + (weights.map { ", \($0) GiB estimated model weights" } ?? "")
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 16) {
                if models.isEmpty {
                    Spacer(minLength: 8)
                } else {
                    ScrollView(.horizontal) {
                        HStack(spacing: 16) {
                            ForEach(models) { model in
                                let summary = "\(model.name) · \(model.title)"
                                Button {
                                    selectModel(model)
                                } label: {
                                    Label(summary, systemImage: "cpu").lineLimit(1)
                                }
                                .buttonStyle(.link)
                                .help(summary)
                                .accessibilityHint("Opens Model Status")
                            }
                        }
                    }
                    .scrollIndicators(.never)
                }
                if let contextUsage {
                    let used = ModelContext.compactTokenCount(contextUsage.used)
                    let total = ModelContext.compactTokenCount(UInt64(contextUsage.total))
                    let estimate = contextUsage.estimated ? "≈" : ""
                    let details = "\(contextUsage.estimated ? "About " : "")\(contextUsage.used.formatted()) of \(contextUsage.total.formatted()) tokens"
                    Text("Context \(estimate)\(used) / \(total)")
                        .monospacedDigit()
                        .fixedSize()
                        .help(details)
                        .accessibilityLabel("Chat context")
                        .accessibilityValue(details)
                }
                Text(memorySummary)
                    .monospacedDigit()
                    .fixedSize()
                    .help(spokenMemory)
                    .accessibilityLabel("System memory")
                    .accessibilityValue(spokenMemory)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(height: 16)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Status Bar")
        .task {
            while !Task.isCancelled {
                freeMemory = ModelsLocalRuntime.usedMemoryBytes.map { totalMemory - $0 }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func gibibytes(_ bytes: UInt64) -> String {
        (Double(bytes) / 1_073_741_824).formatted(.number.precision(.fractionLength(0...1)))
    }
}
