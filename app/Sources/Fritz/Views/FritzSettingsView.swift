import FritzUpdates
import Fritz
import FritzUI
import SettingsUI
import SwiftUI
import ToastUI

private let settingsRowFontSize: CGFloat = 14
private let settingsRowFont = Font.system(size: settingsRowFontSize)

enum FritzSettingsTab: String, Identifiable {
    case general
    case workspaces
    case harness
    case decision
    case memory
    case calendar
    case whatsapp
    case telegram
    case integrations
    case tools
    case service
    case openUI
    case debug

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .general: "General"
        case .workspaces: "Workspaces"
        case .openUI: "OpenUI"
        case .harness: "Harness"
        case .decision: "Decision"
        case .memory: "Memory"
        case .calendar: "Calendar"
        case .whatsapp: "WhatsApp"
        case .telegram: "Telegram"
        case .integrations: "Connected Apps"
        case .tools: "Tools"
        case .service: "Service"
        case .debug: "Debug"
        }
    }

    var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .workspaces: "square.stack.3d.up"
        case .openUI: "rectangle.3.group"
        case .harness: "slider.horizontal.3"
        case .decision: "checkmark.circle"
        case .memory: "brain"
        case .calendar: "calendar"
        case .whatsapp: "phone.bubble"
        case .telegram: "paperplane"
        case .integrations: "app.connected.to.app.below.fill"
        case .tools: "wrench.and.screwdriver"
        case .service: "gearshape.2"
        case .debug: "ladybug"
        }
    }
}

struct FritzSettingsView: View {
    @Bindable var state: FritzState
    @ObservedObject var updater: AppUpdater
    @Environment(\.colorScheme) private var colorScheme
    @State private var toasts = ToastCenter()

    var body: some View {
        SettingsSplitView(
            selection: selection,
            sidebarWidth: (min: 180, ideal: 190, max: 245),
            sidebarBackground: FritzWindowStyle.workspaceBackground,
            detailBackground: detailBackground
        ) {
            settingsRows([.general, .workspaces])

            Section("Chat") {
                settingsRows([.harness, .decision, .memory, .tools])
            }
            Section("Integrations") {
                settingsRows([.integrations, .calendar, .whatsapp, .telegram])
            }
            Section("Advanced") {
                settingsRows([.service, .openUI, .debug])
            }
        } detail: {
            settingsPage
                .font(settingsRowFont)
        }
        // Keep a toolbar host so the unified titlebar retains the sidebar outline.
        .toolbar {
            if state.settingsTab != .memory {
                settingsToolbarHost
            }
        }
        .onChange(of: state.providers.modelStorage.settingsRequestID, initial: true) { _, request in
            if request != nil { state.selectSettings(.general) }
        }
        .fritzWindowBackground(resizable: true)
        .frame(minWidth: 800, minHeight: 500)
        .toastHost(toasts)
    }

    private var detailBackground: Color {
        let background = FritzWindowStyle.contentBackground
        return colorScheme == .dark ? background.mix(with: .indigo, by: 0.08, in: .device) : background
    }

    private func settingsRows(_ tabs: [FritzSettingsTab]) -> some View {
        ForEach(tabs) { tab in
            SettingsSidebarRow(tab.title, systemImage: tab.systemImage, value: tab)
        }
    }

    @ViewBuilder
    private var settingsPage: some View {
        switch state.settingsTab {
        case .workspaces:
            WorkspaceSettingsView()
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
        case .service:
            FritzServiceSettingsView(agent: state.agent, localModels: state.localModels)
        case .debug:
            SettingsForm {
                Section("Toasts") {
                    Button("Add Test Toasts", action: addTestToasts)
                }
            }
        }
    }

    private func addTestToasts() {
        toasts.show(String(localized: "Test info: Settings are up to date."))
        toasts.show(String(localized: "Test warning: The sample connection is taking longer than expected."),
                    severity: .warning)
        toasts.show(String(localized: """
            Test error: The server closed the sample connection before returning a response.
            Check the connection and retry when the service is available.
            """), severity: .error)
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
                SettingsForm {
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
                        if inventory.models.isEmpty {
                            Text(inventory.installGuidance)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            modelWindowLink("Open Local Models", location: .local)
                            modelWindowLink("Open Remote Models", location: .remote)
                        }
                        .padding(.top, 4)
                    }
                }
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

    private func modelWindowLink(_ title: LocalizedStringKey, location: ModelsLocation) -> some View {
        Button {
            openModels(location)
        } label: {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "arrow.up.right")
                    .font(.caption)
                    .accessibilityHidden(true)
            }
            .font(settingsRowFont)
        }
        .buttonStyle(.link)
        .accessibilityRemoveTraits(.isButton)
        .accessibilityAddTraits(.isLink)
    }

    private func openModels(_ location: ModelsLocation) {
        requestDecisionFilter(location)
        openWindow(id: location == .local ? "local-models" : "remote-models")
    }
}

enum MemoryRequest: Identifiable {
    case list
    case add(String)
    case forget(String)

    var id: String {
        switch self {
        case .list: "list"
        case .add: "add"
        case .forget: "forget"
        }
    }

    static func parse(_ input: String) -> Self? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        if ["/memories", "show memories", "show my memories", "what do you remember about me?"].contains(lower) {
            return .list
        }
        for prefix in ["/remember ", "remember that ", "remember: ", "/forget ", "forget that ", "forget: "] {
            guard lower.hasPrefix(prefix) else { continue }
            let value = String(text.dropFirst(prefix.count))
            return prefix.contains("forget") ? .forget(value) : .add(value)
        }
        return nil
    }
}

struct FritzMemorySettingsView: View {
    struct Entry: Decodable, Identifiable {
        var id = UUID()
        let text: String
    }

    struct MemoryList: Decodable {
        let entries: [Entry]
    }

    let agent: AgentClient
    var request: MemoryRequest? = nil
    @State private var handledRequest = false
    @State private var pendingAddition = ""
    @State private var entries: [Entry]?
    @State private var selection: UUID?
    @State private var loading = false
    @State private var deletingEntry = false
    @State private var editing: Entry?
    @State private var deleting: Entry?
    @State private var error: String?

    private var canEdit: Bool { agent.isRunning && entries != nil && !loading && !deletingEntry }

    @State private var search = ""
    private var visibleEntries: [Entry] {
        (entries ?? []).filter { search.isEmpty || $0.text.localizedCaseInsensitiveContains(search) }
    }
    private var selectedEntry: Entry? { visibleEntries.first { $0.id == selection } }
    private var usedBytes: Int { (entries ?? []).reduce(0) { $0 + $1.text.utf8.count } }
    private static let entryLimit = 24
    private static let storageLimit = 4096
    private static let sharingNotice = "Fritz sends all saved memories with every message, even to remote models."

    private var capacityWarning: String? {
        if (entries?.count ?? 0) >= Self.entryLimit { return "Delete a memory to add another." }
        if usedBytes >= Self.storageLimit { return "Shorten or delete a memory to make room." }
        return nil
    }

    var body: some View {
        VStack(spacing: 12) {
            if !agent.isRunning {
                ContentUnavailableView("Memories Unavailable", systemImage: "brain",
                                       description: Text(agent.startupError ?? "The Fritz agent is stopped."))
            } else if let entries {
                if entries.isEmpty {
                    ContentUnavailableView {
                        Label {
                            Text("No Saved Memories")
                        } icon: {
                            Image(systemName: "brain").foregroundStyle(.tint)
                        }
                    } description: {
                        Text("Try “Remember that I prefer metric units” in chat.")
                    } actions: {
                        addButton.buttonStyle(.borderedProminent)
                    }
                } else {
                    HStack(spacing: 12) {
                        FritzSearchField("Search memories", text: $search)
                        if request != nil { addButton }
                    }
                    memoryList
                    usage(count: entries.count)
                }
                if let error {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                } else if case .forget(let text) = request, search == text, visibleEntries.count > 1 {
                    Text("Multiple matches. Choose a memory to delete.").font(.callout)
                }
                Text(Self.sharingNotice)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let error, !loading {
                ContentUnavailableView {
                    Label("Couldn’t Load Memories", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error).textSelection(.enabled)
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
            } else {
                ProgressView("Loading Memories").controlSize(.small)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .toolbar {
            if request == nil {
                if #available(macOS 26.0, *) {
                    ToolbarSpacer(.flexible, placement: .primaryAction)
                }
                ToolbarItem(placement: .primaryAction) { addButton }
            }
        }
        .task(id: agent.isRunning) {
            if agent.isRunning { await load() }
            else { entries = nil }
        }
        .sheet(item: $editing) { entry in
            let original = entries?.first { $0.id == entry.id }
            let available = Self.storageLimit - usedBytes + (original?.text.utf8.count ?? 0)
            ChatInstructionsSheet(title: original == nil ? "Add Memory" : "Edit Memory",
                                  instructions: entry.text, resetValue: nil,
                                  footer: Self.sharingNotice, byteLimit: min(1024, available),
                                  prompt: "What should Fritz remember?") { text in
                let saved: MemoryList = try await agent.request("memory.save", params: [
                    "id": entry.id.uuidString, "text": text,
                ])
                entries = saved.entries
                search = ""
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
        } message: { entry in
            Text(entry.text)
        }
    }

    private var addButton: some View {
        Button("Add Memory…", systemImage: "plus") {
            editing = Entry(text: pendingAddition)
            pendingAddition = ""
        }
        .help(capacityWarning ?? "Add Memory…")
        .disabled(!canEdit || capacityWarning != nil)
    }

    private var memoryList: some View {
        List(visibleEntries, selection: $selection) { entry in
            HStack(spacing: 12) {
                Text(entry.text)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Menu("Memory Actions", systemImage: "ellipsis") { actions(for: entry) }
                    .labelStyle(.iconOnly)
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Memory Actions")
            }
            .padding(.vertical, 7)
            .frame(minHeight: 34)
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel("Saved Memories")
        .onDeleteCommand { if canEdit { deleting = selectedEntry } }
        .disabled(!canEdit)
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let id = ids.first, let entry = entries?.first(where: { $0.id == id }) {
                actions(for: entry)
            }
        } primaryAction: { ids in
            if let id = ids.first { editing = entries?.first { $0.id == id } }
        }
        .overlay {
            if visibleEntries.isEmpty { ContentUnavailableView.search(text: search) }
        }
    }

    @ViewBuilder private func actions(for entry: Entry) -> some View {
        Button("Edit…", systemImage: "pencil") { editing = entry }
        Button("Delete…", systemImage: "trash", role: .destructive) { deleting = entry }
    }

    private func usage(count: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("\(count) of \(Self.entryLimit) memories")
                Spacer()
                let fraction = Double(usedBytes) / Double(Self.storageLimit)
                Text("Storage")
                    .accessibilityHidden(true)
                ProgressView(value: fraction)
                    .frame(width: 80)
                    .accessibilityLabel("Memory storage")
                    .accessibilityValue("\(usedBytes) of \(Self.storageLimit) bytes")
                    .help("\(usedBytes) of \(Self.storageLimit) bytes")
            }
            .foregroundStyle(.secondary)
            .monospacedDigit()
            if let capacityWarning {
                Label(capacityWarning, systemImage: "exclamationmark.triangle")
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
            guard !handledRequest else { return }
            handledRequest = true
            switch request ?? .list {
            case .list: break
            case .add(let text):
                if capacityWarning == nil { editing = Entry(text: text) }
                else { pendingAddition = text }
            case .forget(let text):
                let matches = list.entries.filter { $0.text.localizedCaseInsensitiveContains(text) }
                if matches.count == 1 {
                    selection = matches[0].id
                    deleting = matches[0]
                } else {
                    search = text
                }
            }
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
        SettingsForm {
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
        .sheet(isPresented: $editingInstructions) {
            ChatInstructionsSheet(title: "Default Chat Instructions", instructions: settings.defaultInstructions,
                                  resetValue: AppSettings.builtInInstructions, footer: "Changes apply to the next message.") {
                try settings.setDefaultInstructions($0)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let error = settings.error {
                Text(error).foregroundStyle(.orange).textSelection(.enabled).padding()
            }
        }
    }

    private func tokenPicker(_ title: LocalizedStringKey, selection: Binding<Int>, options: [Int]) -> some View {
        SettingsPicker(title, selection: selection) {
            Text("Automatic").font(settingsRowFont).tag(0)
            ForEach(options, id: \.self) { value in
                Text(value, format: .number).font(settingsRowFont).tag(value)
            }
        }
    }
}

private struct FritzOpenUISettingsView: View {
    @Bindable var settings: AppSettings
    @State private var editingInstructions = false

    var body: some View {
        SettingsForm {
            Section {
                Toggle("Enable OpenUI", isOn: $settings.isOpenUIEnabled)
                LabeledContent("Prompt to Include") {
                    Button("Edit…") { editingInstructions = true }
                        .accessibilityLabel("Edit OpenUI Prompt")
                }
                .disabled(!settings.isOpenUIEnabled)
            }
        }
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
            SettingsForm {
                Section("Interface") {
                    SettingsPicker("Appearance", selection: $settings.appearance) {
                        ForEach(AppAppearance.allCases) { option in
                            Text(option.title).font(settingsRowFont).tag(option.rawValue)
                        }
                    }
                    Toggle("Show Fritz in Menu Bar", isOn: $settings.showsMenuBarExtra)
                }
                Section("Web Search") {
                    SettingsPicker("Search Engine", selection: $settings.webSearchEngine) {
                        ForEach(WebSearchEngine.allCases, id: \.self) { engine in
                            Text(engine.rawValue).font(settingsRowFont).tag(engine)
                        }
                    }
                }
                Section("Downloads") {
                    ModelStorageLocation(storage: modelStorage, pathFontSize: settingsRowFontSize)
                        .id("model-storage")
                }
                Section {
                    SettingsPicker("Update Channel", selection: $settings.updateChannel) {
                        ForEach(AppUpdateChannel.allCases) { option in
                            Text(option.title).font(settingsRowFont).tag(option.rawValue)
                        }
                    }
                    LabeledContent("Fritz Command Line") {
                        Button("Install Command Line") {
                            installResult = CommandLineInstaller().install()
                        }
                    }
                } header: {
                    Text("Maintenance")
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
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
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

private struct FritzToolsSettingsView: View {
    private struct Tool: Decodable, Identifiable {
        let name: String
        let description: String
        var id: String { name }
    }

    private struct Catalog: Decodable {
        let browser: [Tool]
        let decision: [Tool]
        let integrations: [Tool]
    }

    let agent: AgentClient
    @State private var catalog: Catalog?
    @State private var catalogError: String?

    var body: some View {
        Group {
            if let catalog {
                SettingsForm {
                    toolSection("Decision", tools: catalog.decision, availability: "Available to tool-capable chat models when a decision model is installed or configured.")
                    toolSection("Integrations", tools: catalog.integrations, availability: "Chat history and web search are available in desktop chat. Connected apps and channels require setup in Settings.")
                    toolSection("Browser", tools: catalog.browser, availability: "Available when the sent message references an open tab with @.")
                }
            } else if let catalogError {
                ContentUnavailableView("Tools Unavailable", systemImage: "wrench.and.screwdriver",
                                       description: Text(catalogError))
            } else {
                ProgressView("Loading Tools")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                    Text(tool.name).font(.system(size: settingsRowFontSize, design: .monospaced))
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
        SettingsForm {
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
    var byteLimit: Int? = nil
    var prompt: String? = nil
    private var byteCount: Int { instructions.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count }
    private var invalid: Bool { byteLimit.map { byteCount == 0 || byteCount > $0 } ?? false }
    let save: (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var editorFocused: Bool
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        FritzDialog(title) {
            VStack(alignment: .leading, spacing: 10) {
                let editor = TextEditor(text: $instructions)
                    .font(.body)
                    .accessibilityLabel(title)
                if let prompt {
                    editor
                        .focused($editorFocused)
                        .scrollContentBackground(.hidden)
                        .frame(height: 96)
                        .overlay(alignment: .topLeading) {
                            if instructions.isEmpty {
                                Text(prompt)
                                    .font(.body)
                                    .foregroundStyle(.secondary)
                                    .padding(.leading, 5)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(10)
                        .background(.background, in: RoundedRectangle(cornerRadius: 8))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(editorFocused ? Color.accentColor : .secondary.opacity(0.3))
                                .allowsHitTesting(false)
                        }
                        .onAppear { editorFocused = true }
                } else {
                    editor.frame(height: 160).border(.quaternary)
                }
                if let footer { Text(footer).font(.callout).foregroundStyle(.secondary) }
                if let error { Text(error).foregroundStyle(.orange) }
            }
            .padding(.horizontal, 24)
            .disabled(saving)
        } actions: {
            if let byteLimit {
                Text("\(byteCount) of \(byteLimit) bytes")
                    .font(.callout).monospacedDigit()
                    .foregroundStyle(byteCount > byteLimit ? Color.red : Color.secondary)
            }
            if let resetValue {
                Button(resetValue.isEmpty ? "Clear" : "Restore Default") { instructions = resetValue }
                    .disabled(saving || instructions == resetValue)
            }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
            Button("Save", action: commit).keyboardShortcut(.defaultAction).disabled(saving || invalid)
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
