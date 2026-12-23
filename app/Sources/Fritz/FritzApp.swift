import AppKit
import Combine
import FritzUI
import FritzUpdates
import Fritz
import SwiftUI
import ToastUI

@MainActor @Observable final class FritzState {
    static let shared = FritzState(profile: LegacyProfiles.shared.current, root: FritzPaths.root,
                                   configurationRoot: FritzPaths.configurationRoot)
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
        let environment = profile.environment(in: root, configurationRoot: configurationRoot)
        let executable = Bundle.main.resourceURL?.appendingPathComponent("fritz")
        let agent = AgentClient(executableURL: executable, environment: environment)
        self.agent = agent
        let modelSlot = LocalModelSlot()
        localChat = LocalChatRuntime(agent: agent, slot: modelSlot, shareLocalAPI: true)
        workspace = WorkspaceStore(agent: agent, dataDirectory: profile.directory(in: root),
                                   configurationDirectory: profile.isPrimary ? configurationRoot : nil, localChat: localChat)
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
        settings.workerModels = {
            let installed = providers.installedLocalModelIDs
            return providers.pickerModels.filter {
                $0.connectionID != nil && $0.status != .retired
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

    private let preferences = LegacyProfiles.shared.current.preferencesSuite
        .flatMap(UserDefaults.init(suiteName:)) ?? .standard
    @NSApplicationDelegateAdaptor(FritzAppDelegate.self) private var delegate
    @State private var state = FritzState.shared
    @StateObject private var updater = AppUpdater(updateChannel: AppUpdateChannel(rawValue: FritzState.shared.settings.updateChannel) ?? .release)
    @Environment(\.openWindow) private var openWindow

    init() {
        (AppAppearance(rawValue: FritzState.shared.settings.appearance) ?? .system).apply(to: NSApplication.shared)
    }

    var body: some Scene {
        @Bindable var settings = state.settings

        Window("Fritz", id: "main") {
            FritzWorkspaceView(state: state)
                .task {
                    // The first SwiftUI task can run before the app delegate's launch callback.
                    state.agent.start()
                    state.localModels.startService()
                    await state.providers.refresh()
                    await state.localModels.refresh()
                }
        }
        .defaultAppStorage(preferences)
        .defaultSize(width: 960, height: 760)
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
            CommandGroup(replacing: .newItem) {
                Button("New Chat") {
                    openWindow(id: "main")
                    Task { await state.workspace.switchChat() }
                }
                .keyboardShortcut("n")
                .disabled(!state.workspace.canStartChat || state.projectEditor != nil)
                Button("New Project…") {
                    openWindow(id: "main")
                    state.projectEditor = ProjectEditorRequest(newProjectWith: state.settings)
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(!state.workspace.canEditProjects || state.projectEditor != nil)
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
                Divider()
                Button("New Local Model") { openWindow(id: "local-models") }
                Button("New Remote Model") { openWindow(id: "remote-models") }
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

        Window("Browser", id: "browser") {
            BrowserPanel(tabs: state.browserTabs)
                .onChange(of: state.browserTabs.selectedTab?.id, initial: true) {
                    state.browserTabs.selectedTab?.activate()
                }
                .onChange(of: state.browserTabs.session) { state.browserTabs.saveSession() }
                .clipShape(.rect(cornerRadius: FritzWindowStyle.cornerRadius))
                .padding(8)
                .frame(minWidth: 520, minHeight: 360)
                .fritzWindowBackground()
        }
        .defaultSize(width: 960, height: 720)
        .defaultLaunchBehavior(.suppressed)
        .fritzWindowStyle()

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

        Window("Web Research", id: "research") {
            ResearchWindow(workspace: state.workspace)
                .fritzWindowBackground()
        }
        .defaultSize(width: 1000, height: 800)
        .defaultLaunchBehavior(.suppressed)
        .fritzWindowStyle()

        Window("Local Models", id: "local-models") {
            @Bindable var settings = state.settings
            let chat = state.workspace.selectedChat
            ModelsCatalogView(store: state.providers, runtime: state.localModels, location: .local,
                              automaticContextFits: state.localChat.automaticContextFits,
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
            .frame(minWidth: 860, minHeight: 400)
        }
        .defaultAppStorage(preferences)
        .defaultSize(width: 900, height: 620)
        .defaultLaunchBehavior(.suppressed)
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: true))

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
            Button("Show Fritz") { showWindow("main") }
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
        showWindow("browser")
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
    @State private var showsHistory = false
    @State private var showsWork = false
    @State private var memories: MemoryRequest?
    @State private var selectedModelStatus: LocalModelStatus?
    @State private var evaluatingDecisionID: String?

    var body: some View {
        content
            .fritzWindowBackground()
            .toastHost(state.workspace.errorToasts)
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
                                      activeStatus: {
                    activeLocalModels(localModelInstances).first { $0.id == model.id }?.title
                }, canStopChats: {
                    state.localChat.current.map { $0.status.id == model.id && $0.status.phase != .stopping } ?? false
                }, stopChats: {
                    state.localChat.stop(model.id)
                })
            }
    }

    @ViewBuilder private var content: some View {
        if let request = state.projectEditor, request.creating {
            ProjectEditor(state: state, request: request)
                .background(FritzWindowStyle.contentBackground, in: .rect(cornerRadius: FritzWindowStyle.cornerRadius))
                .padding(8)
                .frame(minWidth: ChatVisualStyle.minimumWindowWidth, minHeight: 440)
        } else {
            ProjectsSplitView(workspace: state.workspace, editor: $state.projectEditor) { workspace }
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
                Button("New Project", systemImage: "folder.badge.plus") {
                    state.projectEditor = ProjectEditorRequest(newProjectWith: state.settings, suggestedName: "First Project")
                }
                .buttonStyle(FritzButtonStyle(.floating))
                .disabled(!state.workspace.canEditProjects)
            } else {
                ContentUnavailableView("Chat Unavailable", systemImage: "exclamationmark.triangle",
                                       description: Text(state.workspace.error ?? "Could not open the conversation."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(.rect(cornerRadius: FritzWindowStyle.cornerRadius))
        .padding([.horizontal, .bottom], 8)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button("New Chat", systemImage: "square.and.pencil") {
                    Task { await state.workspace.switchChat() }
                }
                .help("New Chat (⌘N)")
                .disabled(!state.workspace.canStartChat)
                Button("Previous Chats", systemImage: "clock.arrow.circlepath") { showsHistory.toggle() }
                    .help("Previous Chats")
                    .disabled(!state.workspace.canSwitchChat)
                    .popover(isPresented: $showsHistory) { ChatHistory(workspace: state.workspace) }
                let usage = state.workspace.selectedChat?.contextUsage?.tokenDescription
                Button("Context", systemImage: "brain") { openWindow(id: "chat-context") }
                    .help(usage.map { "Context · " + $0 } ?? "Context")
                    .accessibilityValue(usage ?? "")
                    .disabled(state.workspace.selectedChat?.isReady != true || state.workspace.isEditing)
                Button("Browser", systemImage: "safari") { openWindow(id: "browser") }
                    .help("Browser")
            }
            if let chat = state.workspace.selectedChat, let project = chat.project {
                let title = ToolbarItem(placement: .principal) {
                    HStack(spacing: 5) {
                        if let folder = chat.contextFolder {
                            Image(systemName: "folder")
                                .accessibilityLabel("Read-only folder: \(folder.path)")
                        }
                        Text(project.name)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .accessibilityAddTraits(.isHeader)
                    }
                    .frame(maxWidth: 240)
                    .help([project.name, chat.contextFolder?.path].compactMap { $0 }.joined(separator: "\n"))
                }
                if #available(macOS 26.0, *) {
                    title.sharedBackgroundVisibility(.hidden)
                } else {
                    title
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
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
                                  modelWeights: modelWeightBytes(instances), openModels: openModels,
                                  configureOrchestration: configureOrchestration) {
                    selectedModelStatus = $0
                }
            }
        }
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

    var toolbarName: String {
        name.prefix { $0 != "(" }.split(whereSeparator: \.isWhitespace).prefix(2).joined(separator: " ")
    }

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

private struct ModelStatusButton: View {
    @State private var showingDetails = false
    let models: [LocalModelStatus]
    let chatModel: LocalModelStatus?
    let modelWeights: UInt64?
    let openModels: (ModelsLocation) -> Void
    let configureOrchestration: (() -> Void)?
    let selectModel: (LocalModelStatus) -> Void
    @State private var freeMemory: UInt64?
    private let totalMemory = ProcessInfo.processInfo.physicalMemory

    var body: some View {
        let percentFree = freeMemory.map {
            (Double($0) / Double(totalMemory)).formatted(.percent.precision(.fractionLength(0)))
        }
        let free = freeMemory.map { "\(gibibytes($0))G" } ?? "—"
        let weights = modelWeights.flatMap { $0 > 0 ? gibibytes($0) : nil }
        let total = gibibytes(totalMemory)
        let spokenFree = if let freeMemory, let percentFree {
            "\(percentFree) free (\(gibibytes(freeMemory)) GiB)"
        } else {
            "Free memory unavailable"
        }
        let spokenMemory = "\(spokenFree), \(total) GiB total" + (weights.map { ", \($0) GiB estimated model weights" } ?? "")
        let active = models.contains { $0.phase == .loaded || $0.phase == .running }
        let status = models.map { "\($0.statusName) · \($0.title)" }.joined(separator: "\n")
        let summary = models.isEmpty ? "No local model running" : status

        Button {
            showingDetails.toggle()
        } label: {
            HStack(spacing: 6) {
                if let model = chatModel ?? models.first {
                    Image(systemName: active ? "circle.fill" : "clock.fill")
                        .font(.caption)
                        .foregroundStyle(active ? Color.green : Color.orange)
                    Text(model.toolbarName)
                        .lineLimit(1)
                        .frame(maxWidth: 110)
                    if models.count > 1 { Text("+\(models.count - 1)") }
                    Text("·")
                } else {
                    Image(systemName: "memorychip")
                }
                Text(percentFree.map { "\($0) free" } ?? "—")
            }
            .font(.callout.monospacedDigit())
            .fixedSize()
            .padding(.horizontal, 8)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Model Status")
        .accessibilityValue("\(summary), \(spokenMemory)")
        .help("\(summary)\n\(spokenMemory)")
        .popover(isPresented: $showingDetails, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                if models.isEmpty {
                    Text(summary).foregroundStyle(.secondary)
                } else {
                    ForEach(models) { model in
                        Button {
                            showingDetails = false
                            selectModel(model)
                        } label: {
                            HStack {
                                Text(model.statusName)
                                Spacer()
                                Text(model.title).foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.caption)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens Model Status")
                    }
                }
                Divider()
                LabeledContent("Free memory", value: "\(free) / \(total)G")
                if let weights {
                    LabeledContent("Model weights", value: "\(weights)G")
                }
                Divider()
                VStack(spacing: 4) {
                    shortcut("Local Models", systemImage: "cpu") { openModels(.local) }
                    shortcut("Remote Models", systemImage: "cloud") { openModels(.remote) }
                    if let configureOrchestration {
                        shortcut("Orchestration", systemImage: OrchestrationButton.systemImage, action: configureOrchestration)
                            .accessibilityHint("Opens Project Settings")
                    }
                }
            }
            .monospacedDigit()
            .frame(minWidth: 270, idealWidth: 320, maxWidth: 380)
            .padding()
        }
        .task {
            while !Task.isCancelled {
                freeMemory = ModelsLocalRuntime.usedMemoryBytes.map { totalMemory - $0 }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func shortcut(_ title: LocalizedStringKey, systemImage: String, action: @escaping () -> Void) -> some View {
        Button {
            showingDetails = false
            action()
        } label: {
            Label(title, systemImage: systemImage)
                .labelStyle(.titleAndIcon)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(FritzButtonStyle(.panel))
    }

    private func gibibytes(_ bytes: UInt64) -> String {
        (Double(bytes) / 1_073_741_824).formatted(.number.precision(.fractionLength(0...1)))
    }
}
