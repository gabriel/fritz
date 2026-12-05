import FritzUpdates
import Fritz
import FritzUI
import SwiftUI

enum FritzSettingsTab: String, Identifiable {
    case general
    case harness
    case decision
    case memory
    case calendar
    case whatsapp
    case telegram
    case integrations
    case tools
    case permissions
    case service
    case archivedChats
    case openUI

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .general: "General"
        case .openUI: "OpenUI"
        case .harness: "Harness"
        case .decision: "Decision"
        case .memory: "Memory"
        case .calendar: "Calendar"
        case .whatsapp: "WhatsApp"
        case .telegram: "Telegram"
        case .integrations: "Connected Apps"
        case .tools: "Tools"
        case .permissions: "Permissions"
        case .service: "Service"
        case .archivedChats: "Archived Chats"
        }
    }

    var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .openUI: "rectangle.3.group"
        case .harness: "slider.horizontal.3"
        case .decision: "checkmark.circle"
        case .memory: "text.book.closed"
        case .calendar: "calendar"
        case .whatsapp: "phone.bubble"
        case .telegram: "paperplane"
        case .integrations: "app.connected.to.app.below.fill"
        case .tools: "wrench.and.screwdriver"
        case .permissions: "lock.shield"
        case .service: "gearshape.2"
        case .archivedChats: "archivebox"
        }
    }
}

struct FritzSettingsView: View {
    @Bindable var state: FritzState
    @ObservedObject var updater: AppUpdater

    var body: some View {
        GeometryReader { geometry in
            NavigationSplitView(columnVisibility: .constant(.all)) {
                List(selection: selection) {
                    settingsRows([.general])

                    Section("Chat") {
                        settingsRows([.harness, .decision, .memory, .tools, .permissions, .archivedChats])
                    }
                    Section("Integrations") {
                        settingsRows([.integrations, .calendar, .whatsapp, .telegram])
                    }
                    Section("Advanced") {
                        settingsRows([.service, .openUI])
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
                .background(FritzWindowStyle.workspaceBackground)
                .frame(minWidth: 190, idealWidth: 205, maxWidth: 280)
                .navigationSplitViewColumnWidth(min: 190, ideal: 205, max: 280)
                .toolbar(removing: .sidebarToggle)
            } detail: {
                VStack(spacing: 0) {
                    Text(state.settingsTab.title)
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 14)

                    settingsPage
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                // Bound scrolling content to the window while reserving the bottom inset.
                .frame(height: max(0, geometry.size.height - 8))
                .background(FritzWindowStyle.contentBackground)
                .clipShape(.rect(cornerRadius: FritzWindowStyle.cornerRadius))
                .padding(.leading, 4).padding(.trailing, 8).padding(.bottom, 8)
            }
            .navigationSplitViewStyle(.prominentDetail)
            // Keep a toolbar host so the unified titlebar retains the sidebar outline.
            .toolbar {
                if state.settingsTab != .memory {
                    settingsToolbarHost
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .onChange(of: state.providers.modelStorage.settingsRequestID, initial: true) { _, request in
            if request != nil { state.selectSettings(.general) }
        }
        .fritzWindowBackground()
        .frame(minWidth: 800, minHeight: 500)
    }

    private func settingsRows(_ tabs: [FritzSettingsTab]) -> some View {
        ForEach(tabs) { tab in
            Label(tab.title, systemImage: tab.systemImage).tag(tab)
        }
    }

    @ViewBuilder
    private var settingsPage: some View {
        switch state.settingsTab {
        case .memory:
            FritzMemorySettingsView(agent: state.agent)
        case .whatsapp:
            WhatsAppSettingsView(
                client: IntegrationClient(transport: state.agent), appName: "Fritz",
                capabilities: "Send /fritz followed by a message from the linked account. While Fritz is open, your default API-based chat model answers in the selected group.",
                contentBackground: .clear,
                testNotification: "This is a test notification from Fritz.",
                showsPageTitle: false
            )
            .fritzSettingsScrollIndicators()
        case .general:
            FritzGeneralSettingsView(updater: updater, settings: state.settings, modelStorage: state.providers.modelStorage)
        case .openUI:
            FritzOpenUISettingsView(settings: state.settings)
        case .harness:
            FritzHarnessSettingsView(settings: state.settings)
        case .decision:
            FritzDecisionSettingsView(agent: state.agent, settings: state.settings) { location in
                switch location {
                case .local: state.localDecisionCatalogRequest = UUID()
                case .remote: state.remoteDecisionCatalogRequest = UUID()
                }
            }
        case .calendar:
            CalendarSettingsView(calendar: state.calendar)
        case .telegram:
            TelegramSettingsView(channel: state.integrations.telegram)
        case .integrations:
            PersonalIntegrationsSettingsView(integrations: state.integrations)
        case .tools:
            FritzToolsSettingsView(agent: state.agent)
        case .permissions:
            FritzPermissionsSettingsView(settings: state.settings)
        case .service:
            FritzServiceSettingsView(agent: state.agent, localModels: state.localModels)
        case .archivedChats:
            FritzArchivedChatsView(workspace: state.workspace)
        }
    }

    @ToolbarContentBuilder
    private var settingsToolbarHost: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .automatic) {
                Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .automatic) {
                Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
            }
        }
    }

    private var selection: Binding<FritzSettingsTab?> {
        Binding(
            get: { state.settingsTab },
            set: { if let tab = $0 { state.selectSettings(tab) } }
        )
    }
}

private struct FritzDecisionSettingsView: View {
    private struct Inventory: Decodable {
        struct Model: Decodable, Identifiable {
            let id: String
            let name: String
            let modelId: String

            var pickerItem: ModelPickerItem<String> {
                let isLocal = id.hasPrefix("local:")
                let provider = isLocal ? PickerProvider(.ollaya)
                    : PickerProvider(id: "remote-decision", displayName: "Remote Decision Models", groupID: "remote-decision")
                return .init(id: id, value: id, displayName: isLocal ? name : "\(name) (\(modelId))",
                             modelID: modelId, provider: provider, isInstalled: isLocal)
            }
        }

        let models: [Model]
        let installGuidance: String
    }

    let agent: AgentClient
    @Bindable var settings: AppSettings
    let requestDecisionFilter: (ModelsLocation) -> Void
    @Environment(\.openWindow) private var openWindow
    @State private var inventory: Inventory?
    @State private var error: String?
    @State private var refresh = UUID()

    var body: some View {
        Group {
            if let error {
                ContentUnavailableView {
                    Label("Decision Models Unavailable", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Retry") { refresh = UUID() }
                }
            } else if let inventory {
                Form {
                    Section {
                        ModelPickerField(
                            "Decision Model", models: inventory.models.map(\.pickerItem),
                            selectedModelID: settings.decisionModel, placeholder: "Unavailable Model",
                            defaultModel: .init(id: AppSettings.automaticDecisionModel,
                                                value: AppSettings.automaticDecisionModel, displayName: "Automatic",
                                                modelID: AppSettings.automaticDecisionModel, provider: .init(.ollaya)),
                            configureModels: { openModels(.remote) }, configureLocalModels: { openModels(.local) }
                        ) { settings.decisionModel = $0 }
                    } footer: {
                        Text("Automatic uses the running local decision model first, then the smallest installed local model, then the first configured remote decision provider. Remote models receive the evidence used for each judgment.")
                        if let error = settings.error {
                            Text(error).foregroundStyle(.red)
                        }
                    }
                    Section {
                        Button("Open Local Models") { openModels(.local) }
                        Button("Open Remote Models") { openModels(.remote) }
                    } footer: {
                        if inventory.models.isEmpty {
                            Text(inventory.installGuidance)
                        }
                    }
                }
                .fritzSettingsFormStyle()
            } else {
                ProgressView("Loading Decision Models")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refresh = UUID()
        }
        .task(id: agent.isRunning ? refresh : nil) {
            do {
                let result: Inventory = try await agent.request("decisions.models")
                try Task.checkCancellation()
                inventory = result
                error = nil
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
        }
    }

    private func openModels(_ location: ModelsLocation) {
        requestDecisionFilter(location)
        openWindow(id: location == .local ? "local-models" : "remote-models")
    }
}

private struct FritzMemorySettingsView: View {
    struct Entry: Decodable, Identifiable {
        var id = UUID()
        let text: String
    }

    private struct MemoryList: Decodable {
        let entries: [Entry]
    }

    let agent: AgentClient
    @State private var entries: [Entry]?
    @State private var selection: UUID?
    @State private var loading = false
    @State private var deletingEntry = false
    @State private var editing: Entry?
    @State private var deleting: Entry?
    @State private var error: String?

    private var canEdit: Bool { agent.isRunning && entries != nil && !loading && !deletingEntry }

    private var selectedEntry: Entry? { entries?.first { $0.id == selection } }

    var body: some View {
        VStack(spacing: 0) {
            Table(entries ?? [], selection: $selection) {
                TableColumn("Saved Memory") { entry in
                    Text(entry.text).lineLimit(1)
                }
            }
            .accessibilityLabel("Saved Memories")
            .scrollIndicators(.never, axes: .horizontal)
            .fritzSettingsScrollIndicators()
            .disabled(!canEdit)
            .contextMenu(forSelectionType: UUID.self) { ids in
                if let id = ids.first, let entry = entries?.first(where: { $0.id == id }) {
                    Button("Edit…") { editing = entry }
                    Button("Delete", role: .destructive) { deleting = entry }
                }
            } primaryAction: { ids in
                if let id = ids.first { editing = entries?.first { $0.id == id } }
            }
            .overlay {
                if loading {
                    ProgressView("Loading Memories").controlSize(.small)
                } else if entries?.isEmpty == true {
                    Text("No saved memories")
                        .foregroundStyle(.secondary)
                        .allowsHitTesting(false)
                }
            }

            Divider()
            memoryFooter
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
        .toolbar {
            if #available(macOS 26.0, *) {
                ToolbarSpacer(.flexible, placement: .primaryAction)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if agent.isRunning, entries == nil, error != nil {
                    Button("Retry Loading Memories", systemImage: "arrow.clockwise") { Task { await load() } }
                        .help("Retry Loading Memories")
                        .disabled(loading)
                }
                Button("Add Memory…", systemImage: "plus") { editing = Entry(text: "") }
                    .help("Add Memory…")
                    .disabled(!canEdit)
                Button("Edit Selected Memory…", systemImage: "pencil") { editing = selectedEntry }
                    .help("Edit Selected Memory…")
                    .disabled(!canEdit || selectedEntry == nil)
                Button("Delete Selected Memory", systemImage: "trash", role: .destructive) { deleting = selectedEntry }
                    .help("Delete Selected Memory")
                    .disabled(!canEdit || selectedEntry == nil)
            }
        }
        .task(id: agent.isRunning) {
            if agent.isRunning { await load() }
            else { entries = nil }
        }
        .sheet(item: $editing) { entry in
            ChatInstructionsSheet(title: entry.text.isEmpty ? "Add Memory" : "Edit Memory",
                                  instructions: entry.text, resetValue: nil, footer: nil) { text in
                let saved: MemoryList = try await agent.request("memory.save", params: [
                    "id": entry.id.uuidString, "text": text,
                ])
                entries = saved.entries
                selection = entry.id
                error = nil
            }
        }
        .alert("Delete Memory?", isPresented: Binding(
            get: { deleting != nil },
            set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { entry in
            Button("Delete", role: .destructive) {
                deletingEntry = true
                Task { await delete(entry.id) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var memoryFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Fritz shares saved memories with the model selected for each chat, including remote providers.")
                .foregroundStyle(.secondary)
            if !agent.isRunning {
                Text(agent.startupError ?? "Memory is unavailable while the Fritz agent is stopped.")
                    .foregroundStyle(.secondary)
            } else if let error {
                Text(error).foregroundStyle(.orange).textSelection(.enabled)
            }
        }
        .font(.callout)
    }

    private func load() async {
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            let list: MemoryList = try await agent.request("memory.list")
            guard !Task.isCancelled else { return }
            entries = list.entries
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    private func delete(_ id: UUID) async {
        defer { deletingEntry = false }
        do {
            let list: MemoryList = try await agent.request("memory.delete", params: ["id": id.uuidString])
            entries = list.entries
            if selection == id { selection = nil }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct FritzHarnessSettingsView: View {
    @Bindable var settings: AppSettings
    @State private var editingInstructions = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Default Chat Instructions") {
                    Button("Edit…") { editingInstructions = true }
                        .accessibilityLabel("Edit Default Chat Instructions")
                }
            }
            Section {
                tokenPicker("Context Budget", selection: $settings.harness.contextTokens,
                            options: [4_096, 8_192, 16_384, 32_768, 65_536, 131_072, 262_144, 524_288, 1_048_576])
                tokenPicker("Reply Reserve", selection: $settings.harness.reserveTokens,
                            options: [512, 1_024, 2_048, 4_096, 8_192, 16_384, 32_768])
            } footer: {
                Text("For local chat, Automatic leaves Metal memory available for macOS and other apps when sizing the window. A fixed budget requests a specific window. For remote chat, Automatic uses the reported limit or the catalog. The reply reserve leaves room for generated text.")
            }
            Section {
                Toggle("Automatically Compact History", isOn: $settings.harness.automaticCompaction)
                tokenPicker("Recent History to Keep", selection: $settings.harness.keepRecentTokens,
                            options: [512, 1_024, 2_048, 4_096, 8_192, 12_000, 20_000, 32_000, 64_000])
                    .disabled(!settings.harness.automaticCompaction)
            } footer: {
                Text("Compaction uses the selected model to summarize older messages. Remote models can incur an additional request charge. Your full transcript stays in Fritz.")
            }
        }
        .fritzSettingsFormStyle()
        .sheet(isPresented: $editingInstructions) {
            ChatInstructionsSheet(title: "Default Chat Instructions", instructions: settings.defaultInstructions,
                                  resetValue: AppSettings.builtInInstructions, footer: "New chats start with these instructions.") {
                try settings.setDefaultInstructions($0)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let error = settings.error {
                Text(error).foregroundStyle(.orange).textSelection(.enabled).padding()
            }
        }
    }

    private func tokenPicker(_ title: String, selection: Binding<Int>, options: [Int]) -> some View {
        Picker(title, selection: selection) {
            Text("Automatic").tag(0)
            ForEach(options, id: \.self) { value in
                Text(value, format: .number).tag(value)
            }
        }
    }
}

private struct FritzOpenUISettingsView: View {
    @Bindable var settings: AppSettings
    @State private var editingInstructions = false

    var body: some View {
        Form {
            Section {
                Toggle("Enable OpenUI", isOn: $settings.isOpenUIEnabled)
                LabeledContent("Prompt to Include") {
                    Button("Edit…") { editingInstructions = true }
                        .accessibilityLabel("Edit OpenUI Prompt")
                }
                .disabled(!settings.isOpenUIEnabled)
            }
        }
        .fritzSettingsFormStyle()
        .sheet(isPresented: $editingInstructions) {
            ChatInstructionsSheet(title: "OpenUI Prompt", instructions: settings.openUIInstructions,
                                  resetValue: AppSettings.builtInOpenUIInstructions, footer: nil) {
                try settings.setOpenUIInstructions($0)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let error = settings.error {
                Text(error).foregroundStyle(.orange).textSelection(.enabled).padding()
            }
        }
    }
}

private struct FritzGeneralSettingsView: View {
    @ObservedObject var updater: AppUpdater
    @Bindable var settings: AppSettings
    let modelStorage: ModelStorage
    @State private var installResult: CommandLineInstaller.InstallResult?
    @State private var showsLicenses = false

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                Section("Interface") {
                    LabeledContent("Appearance") {
                        Picker("Appearance", selection: $settings.appearance) {
                            ForEach(AppAppearance.allCases) { option in
                                Text(option.title).tag(option.rawValue)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                    Toggle("Show Fritz in Menu Bar", isOn: $settings.showsMenuBarExtra)
                }
                Section("Downloads") {
                    ModelStorageLocation(storage: modelStorage)
                        .id("model-storage")
                }
                Section("Updates") {
                    Picker("Update Channel", selection: $settings.updateChannel) {
                        ForEach(AppUpdateChannel.allCases) { option in
                            Text(option.title).tag(option.rawValue)
                        }
                    }
                }
                Section {
                    LabeledContent("Fritz Command Line") {
                        Button("Install Command Line") {
                            installResult = CommandLineInstaller().install()
                        }
                    }
                } header: {
                    Text("Command Line")
                } footer: {
                    if let installResult {
                        Label(installResult.message, systemImage: installResult.systemImage)
                            .textSelection(.enabled)
                    }
                }
                Section {
                    Button {
                        showsLicenses = true
                    } label: {
                        settingsActionLabel("Licenses", systemImage: "chevron.right")
                            .frame(minHeight: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets())
                }
            }
            .fritzSettingsFormStyle()
            .sheet(isPresented: $showsLicenses) {
                FritzModelLicensesView()
            }
            .safeAreaInset(edge: .bottom) {
                if let error = settings.error { Text(error).foregroundStyle(.orange).textSelection(.enabled).padding() }
            }
            .onChange(of: settings.appearance) { _, value in
                (AppAppearance(rawValue: value) ?? .system).apply(to: NSApplication.shared)
            }
            .onChange(of: settings.updateChannel) { _, value in
                updater.setUpdateChannel(AppUpdateChannel(rawValue: value) ?? .release)
            }
            .task(id: modelStorage.settingsRequestID) {
                if let request = modelStorage.settingsRequestID {
                    await Task.yield()
                    guard !Task.isCancelled, modelStorage.settingsRequestID == request else { return }
                    proxy.scrollTo("model-storage", anchor: .center)
                    modelStorage.settingsRequestID = nil
                }
            }
        }
    }
}

private struct FritzModelLicensesView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        FritzDialog("Licenses", separatesActions: true) {
            List {
                Section("Local Model Licenses") {
                    ForEach(NativeModelDescriptor.catalog + NativeModelDescriptor.decisionCatalog) { model in
                        licenseLink(model.name, destination: model.licenseURL)
                    }
                }
                Section {
                    licenseLink("Ollama Model Library", destination: URL(string: "https://ollama.com/library")!)
                }
            }
            .listStyle(.inset)
            .frame(height: 330)
        } actions: {
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .frame(width: 480)
    }

    private func licenseLink(_ title: String, destination: URL) -> some View {
        Link(destination: destination) {
            settingsActionLabel(title, systemImage: "arrow.up.right")
                .padding(.horizontal, 12)
                .frame(minHeight: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets())
    }
}

private func settingsActionLabel(_ title: String, systemImage: String) -> some View {
    HStack(spacing: 12) {
        Text(title)
        Spacer(minLength: 0)
        Image(systemName: systemImage)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }
}

private struct FritzPermissionsSettingsView: View {
    let settings: AppSettings
    @State private var saveError: String?

    var body: some View {
        Form {
            Section {
                Picker("Default Project Access", selection: defaultProjectAccess) {
                    ForEach(ProjectAccess.allCases, id: \.self) { access in
                        Text(access.title).tag(access)
                    }
                }
            } footer: {
                Text(settings.defaultProjectAccess.detail)
                Text("Used by chats that follow the Settings default.")
                if let saveError {
                    Text(saveError).foregroundStyle(.red)
                }
            }
        }
        .fritzSettingsFormStyle()
    }

    private var defaultProjectAccess: Binding<ProjectAccess> {
        Binding(get: { settings.defaultProjectAccess }) { access in
            do {
                try settings.setDefaultProjectAccess(access)
                saveError = nil
            } catch {
                saveError = error.localizedDescription
            }
        }
    }
}

private struct FritzToolsSettingsView: View {
    private struct Tool: Decodable, Identifiable {
        let name: String
        let description: String
        var id: String { name }
    }

    private struct Catalog: Decodable {
        let project: [Tool]
        let browser: [Tool]
        let decision: [Tool]
        let integrations: [Tool]
    }

    let agent: AgentClient
    @State private var catalog: Catalog?
    @State private var catalogError: String?

    var body: some View {
        Form {
            if let catalog {
                toolSection("Decision", tools: catalog.decision, availability: "Available to tool-capable chat models when a decision model is installed or configured.")
                toolSection("Integrations", tools: catalog.integrations, availability: "Available in desktop chats when the corresponding app or channel is connected in Settings.")
                toolSection("Project", tools: catalog.project, availability: "For chats with an attached folder, choose access in the composer or set a default in Permissions.")
                toolSection("Browser", tools: catalog.browser, availability: "Available when the sent message references an open tab with @.")
            } else if let catalogError {
                ContentUnavailableView("Tools Unavailable", systemImage: "wrench.and.screwdriver",
                                       description: Text(catalogError))
            } else {
                ProgressView("Loading Tools")
            }
        }
        .fritzSettingsFormStyle()
        .task(id: agent.isRunning) {
            do {
                catalog = try await agent.request("tools.list")
                catalogError = nil
            } catch is CancellationError {
            } catch {
                catalogError = error.localizedDescription
            }
        }
    }

    private func toolSection(_ title: String, tools: [Tool], availability: String) -> some View {
        Section {
            ForEach(tools) { tool in
                VStack(alignment: .leading, spacing: 4) {
                    Text(tool.name).font(.system(.body, design: .monospaced))
                    Text(tool.description).foregroundStyle(.secondary)
                }
                .padding(.vertical, 3)
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text(title)
        } footer: {
            Text(availability)
        }
    }
}

private struct FritzServiceSettingsView: View {
    let agent: AgentClient
    let localModels: LocalModelRuntimeStore

    var body: some View {
        Form {
            Section {
                LabeledContent("Status") {
                    Label(agent.isRunning ? "Connected" : "Stopped",
                          systemImage: agent.isRunning ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(agent.isRunning ? .green : .secondary)
                }
                LabeledContent("Connection", value: "Private stdin/stdout pipes")
                LabeledContent("Owner", value: "Fritz.app")
            } header: {
                Text("Agent")
            } footer: {
                if let error = agent.startupError {
                    Text(error).foregroundStyle(.orange).textSelection(.enabled)
                } else {
                    Text("Fritz supervises its bundled agent. Remote turns use separate harness processes. Local turns can share a loaded model.")
                }
            }
            Section {
                let remote = localModels.remoteService
                LabeledContent("Status", value: remote.status.title)
                if let address = remote.address {
                    LabeledContent("Tunnel Target") { Text(address).textSelection(.enabled) }
                }
                if remote.status == .running {
                    Button("Copy Access Key") { localModels.copyRemoteModelKey() }
                    Button("Stop Sharing") { localModels.disableRemoteModels() }
                } else {
                    Button("Share Local Models") { localModels.enableRemoteModels() }
                        .disabled(remote.status == .starting || remote.status == .stopping)
                }
            } header: {
                Text("Remote Model Access")
            } footer: {
                if let error = localModels.remoteService.error {
                    Text(error).foregroundStyle(.orange).textSelection(.enabled)
                }
                Text("Use a private HTTPS tunnel to connect Fritz on iPhone. Stopping sharing or quitting Fritz revokes the access key.")
            }
            Section {
                LabeledContent("Status", value: localModels.service.status.title)
                if let pid = localModels.service.processID { LabeledContent("Process ID", value: String(pid)) }
                if let address = localModels.service.address {
                    LabeledContent("Address") { Text(address).textSelection(.enabled) }
                }
            } header: {
                Text("Local API")
            } footer: {
                if let error = localModels.service.error { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
            }
        }
        .fritzSettingsFormStyle()
    }
}

private struct FritzArchivedChatsView: View {
    let workspace: WorkspaceStore
    @Environment(\.openWindow) private var openWindow
    @State private var chats: [ArchivedChat] = []
    @State private var hasMore = false
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var renaming: RenameItem?
    @State private var deleting: ArchivedChat?

    var body: some View {
        Group {
            if chats.isEmpty {
                if isLoading { ProgressView() }
                else if loadError == nil { ContentUnavailableView("No Archived Chats", systemImage: "archivebox") }
            } else {
                Form {
                    Section {
                        ForEach(chats) { chat in
                            HStack {
                                Button {
                                    Task {
                                        await workspace.select(chat.id)
                                        if workspace.selectedThreadID == chat.id { openWindow(id: "main") }
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(chat.title).lineLimit(1)
                                        Text(chat.projectName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                                Button("Restore") { Task { await workspace.setArchived(chat.id, false) } }
                            }
                            .contextMenu {
                                Button("Rename Thread", systemImage: "pencil") {
                                    renaming = RenameItem(id: chat.id, title: chat.title, isProject: false)
                                }
                                Divider()
                                Button("Delete Thread…", systemImage: "trash", role: .destructive) { deleting = chat }
                            }
                            .disabled(!workspace.canSave || workspace.isEditing)
                        }
                    } footer: {
                        if hasMore {
                            Button("Load More") { Task { await load(before: chats.last) } }
                                .disabled(isLoading)
                        }
                    }
                }
                .fritzSettingsFormStyle()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom) {
            if let error = loadError ?? workspace.error {
                Text(error).foregroundStyle(.orange).textSelection(.enabled).padding()
            }
        }
        .task(id: workspace.archiveRevision) { await load() }
        .sheet(item: $renaming) { item in
            RenameItemSheet(item: item) { name in Task { await workspace.renameThread(item.id, to: name) } }
        }
        .alert("Delete Thread?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { chat in
            Button("Delete Thread", role: .destructive) { Task { await workspace.deleteThread(chat.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { chat in
            Text("“\(chat.title)” and its messages will be permanently deleted.")
        }
    }

    private func load(before cursor: ArchivedChat? = nil) async {
        if cursor != nil, isLoading { return }
        let revision = workspace.archiveRevision
        isLoading = true
        loadError = nil
        defer { if revision == workspace.archiveRevision { isLoading = false } }
        do {
            let page = try await workspace.repository.archivedChats(before: cursor)
            guard revision == workspace.archiveRevision, !Task.isCancelled else { return }
            chats = cursor == nil ? page.rows : chats + page.rows
            hasMore = page.hasMore
        } catch {
            guard revision == workspace.archiveRevision, !Task.isCancelled else { return }
            loadError = error.localizedDescription
        }
    }
}

private extension CommandLineInstaller.InstallResult {
    var message: String {
        switch self {
        case let .installed(url): "Installed fritz at \(url.path)."
        case let .alreadyInstalled(url): "fritz is already installed at \(url.path)."
        case .appNotInstalled: "Install Fritz in /Applications, then try again."
        case .noAvailableDirectory: "No writable folder in PATH is available."
        case let .failed(message): "Could not install fritz: \(message)"
        }
    }

    var systemImage: String {
        switch self {
        case .installed, .alreadyInstalled: "checkmark.circle.fill"
        case .appNotInstalled, .noAvailableDirectory, .failed: "exclamationmark.triangle.fill"
        }
    }
}


struct ChatInstructionsSheet: View {
    let title: String
    @State var instructions: String
    let resetValue: String?
    let footer: String?
    let save: (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        FritzDialog(title) {
            VStack(alignment: .leading, spacing: 10) {
                TextEditor(text: $instructions)
                    .font(.body)
                    .frame(height: 160)
                    .border(.quaternary)
                    .accessibilityLabel(title)
                if let footer { Text(footer).font(.callout).foregroundStyle(.secondary) }
                if let error { Text(error).foregroundStyle(.orange) }
            }
            .padding(.horizontal, 24)
            .disabled(saving)
        } actions: {
            if let resetValue {
                Button(resetValue.isEmpty ? "Clear" : "Restore Default") { instructions = resetValue }
                    .disabled(saving || instructions == resetValue)
            }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
            Button("Save", action: commit).keyboardShortcut(.defaultAction).disabled(saving)
        }
        .padding(.vertical, 12)
        .frame(width: 490)
        .fritzFittedSheet()
    }

    private func commit() {
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                try await save(instructions)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
