import FormsUI
import FritzUpdates
import Fritz
import FritzUI
import SettingsUI
import SwiftUI
import ToastUI

private let settingsRowFontSize: CGFloat = 14
private let settingsRowFont = Font.system(size: settingsRowFontSize)

private struct SettingsActions<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 8) { content }
            .modifier(FritzGlassControlGroup())
            .font(.body)
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

enum FritzSettingsTab: String, Identifiable {
    case general
    case harness
    case memory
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
        case .openUI: "OpenUI"
        case .harness: "Harness"
        case .memory: "Memory"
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
        case .openUI: "rectangle.3.group"
        case .harness: "slider.horizontal.3"
        case .memory: "brain"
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
    // Keep the setup choice when Change opens General → Model Storage.
    @State private var decisionSetup: ChatModelOption?

    var body: some View {
        SettingsSplitView(
            selection: selection,
            sidebarWidth: (min: 180, ideal: 190, max: 245),
            sidebarBackground: FritzWindowStyle.workspaceBackground,
            detailBackground: FritzWindowStyle.settingsBackground(colorScheme)
        ) {
            settingsRows([.general])

            Section("Chat") {
                settingsRows([.harness, .memory, .tools])
            }
            Section("Integrations") {
                settingsRows([.integrations, .whatsapp, .telegram])
            }
            Section("Advanced") {
                settingsRows([.service, .openUI, .debug])
            }
        } detail: {
            settingsPage
                .font(settingsRowFont)
        }
        // Keep a toolbar host so the unified titlebar retains the sidebar outline.
        .toolbar { settingsToolbarHost }
        .onChange(of: state.providers.modelStorage.settingsRequestID, initial: true) { _, request in
            if request != nil { state.selectSettings(.general) }
        }
        .fritzWindowBackground(resizable: true)
        .frame(minWidth: 800, minHeight: 500)
        .toastHost(toasts)
    }

    private func settingsRows(_ tabs: [FritzSettingsTab]) -> some View {
        ForEach(tabs) { tab in
            SettingsSidebarRow(tab.title, systemImage: tab.systemImage, value: tab)
        }
    }

    @ViewBuilder
    private var settingsPage: some View {
        switch state.settingsTab {
        case .memory:
            @Bindable var settings = state.settings
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Automatically Save Memories", isOn: $settings.automaticMemories)
                        .toggleStyle(.switch)
                    Text("When enabled, Fritz sends excerpts from your new messages and saved memories to the model in Settings → Tools. Automatic can use a remote provider.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let error = settings.error { Text(error).foregroundStyle(.orange) }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                FritzMemorySettingsView(agent: state.agent, generation: settings.memoryGeneration)
            }
        case .whatsapp:
            WhatsAppSettingsView(
                client: IntegrationClient(transport: state.agent), appName: "Fritz",
                capabilities: "In groups with Read and Write access, send /fritz followed by a message from the linked account. While Fritz is open, your default API-based chat model replies in the same group.",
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
        case .telegram:
            TelegramSettingsView(channel: state.integrations.telegram)
        case .integrations:
            PersonalIntegrationsSettingsView(integrations: state.integrations, calendar: state.calendar)
        case .tools:
            FritzToolsSettingsView(state: state, settings: state.settings, setup: $decisionSetup)
        case .service:
            FritzServiceSettingsView(agent: state.agent, localModels: state.localModels)
        case .debug:
            FritzButton("Add Test Toasts", action: addTestToasts)
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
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

struct DecisionModelInventory: Decodable {
    struct Model: Decodable {
        let id: String
        let name: String
        let modelId: String
    }

    enum Choice: Equatable {
        case select(String)
        case setup(ChatModelOption)
    }

    let models: [Model]

    // Only the agent can confirm installation or a saved key. Catalog IDs must
    // never become preferences, even if a previously selected model disappears.
    @MainActor var routingItems: [ModelPickerItem<Choice>] {
        pickerItems.filter {
            if case .select = $0.value { return true }
            return false
        }
    }

    @MainActor var pickerItems: [ModelPickerItem<Choice>] {
        ProviderStore.decisionCatalog.flatMap { option -> [ModelPickerItem<Choice>] in
            let local = option.provider.isNative
            let provider = PickerProvider(option.provider == .openAIDecisions ? .openAI : option.provider)
            let ready = models.filter { $0.modelId == option.modelID && $0.id.hasPrefix("local:") == local }
            if ready.isEmpty {
                let action = local ? "Download model" : "Set up provider"
                return [.init(id: option.id, value: .setup(option), displayName: option.displayName,
                              modelID: option.modelID, provider: provider,
                              badge: .init(systemImage: local ? "arrow.down.circle" : "plus.circle",
                                           help: action, accessibilityLabel: action))]
            }
            return ready.map { model in
                let name = local || ready.count == 1 || model.name == option.displayName
                    ? option.displayName : "\(option.displayName) · \(model.name)"
                return .init(id: model.id, value: .select(model.id), displayName: name,
                             modelID: model.modelId, provider: provider, isInstalled: local)
            }
        }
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
    struct Entry: Decodable, Identifiable, Equatable {
        var id = UUID()
        var text: String
        var automatic: Bool?

        var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    struct MemoryList: Decodable {
        let entries: [Entry]
        static let entryLimit = 24
        static let storageLimit = 4096
        var usedBytes: Int { entries.reduce(0) { $0 + $1.text.utf8.count } }

        func warning(for draft: Entry) -> String? {
            let original = entries.first { $0.id == draft.id }
            if original == nil, entries.count >= Self.entryLimit { return "Delete a memory to add another." }
            let available = Self.storageLimit - usedBytes + (original?.text.utf8.count ?? 0)
            if available <= 0 { return "Shorten or delete a memory to make room." }
            let limit = min(1024, available)
            let count = draft.trimmedText.utf8.count
            return count > limit ? "\(count) of \(limit) bytes. Shorten this memory." : nil
        }
    }

    private enum Mutation: Equatable {
        case save(Entry)
        case delete(UUID)
    }

    let agent: AgentClient
    let generation: MemoryGeneration?
    var request: MemoryRequest? = nil
    @Environment(\.dismiss) private var dismiss
    @FocusState private var editorFocused: Bool
    @State private var handledRequest = false
    @State private var addition = Entry(text: "")
    @State private var editing: Entry?
    @State private var deleting: Entry?
    @State private var mutation: Mutation?
    @State private var list: MemoryList?
    @State private var selection: UUID?
    @State private var search = ""
    @State private var loading = false
    @State private var error: String?

    private var draft: Entry { editing ?? addition }
    private var canEdit: Bool { agent.isRunning && list != nil && !loading && mutation == nil }
    private var canSave: Bool { canEdit && !draft.trimmedText.isEmpty && list?.warning(for: draft) == nil }
    private var visibleEntries: [Entry] {
        (list?.entries ?? []).filter { search.isEmpty || $0.text.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        Group {
            if request != nil {
                FritzDialog("Memories") {
                    content.padding(.horizontal, 24)
                } actions: {
                    let editingInPlace = editing != nil && list != nil
                    FritzButton("Done") { dismiss() }
                        .keyboardShortcut(editingInPlace ? nil : .cancelAction)
                        .disabled(mutation != nil || editingInPlace)
                }
                .padding(.vertical, 12)
                .frame(width: 560)
                .fritzFittedSheet()
            } else {
                content
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .task(id: agent.isRunning ? generation?.revision : nil) {
            if agent.isRunning { await load() }
            else { list = nil }
        }
        .task(id: mutation) {
            if let mutation { await apply(mutation) }
        }
        .alert("Delete Memory?", isPresented: Binding(
            get: { deleting != nil },
            set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { entry in
            Button("Delete", role: .destructive) {
                // Do not let a queued message from before the deletion recreate this fact.
                generation?.cancel()
                mutation = .delete(entry.id)
            }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text(entry.text)
        }
    }

    @ViewBuilder private var content: some View {
        if !agent.isRunning {
            ContentUnavailableView("Memories Unavailable", systemImage: "brain",
                                   description: Text(agent.startupError ?? "The Fritz agent is stopped."))
        } else if let list {
            VStack(alignment: .leading, spacing: 12) {
                editor
                if let error {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                } else if case .forget(let text) = request, search == text, visibleEntries.count > 1 {
                    Text("Multiple matches. Choose a memory to delete.").font(.callout)
                } else if let warning = list.warning(for: draft) {
                    Label(warning, systemImage: "exclamationmark.triangle").font(.callout)
                } else if let error = generation?.error {
                    Text(error).foregroundStyle(.orange).textSelection(.enabled)
                } else if generation?.isRunning == true {
                    ProgressView("Checking for new memories").controlSize(.small)
                }
                if !list.entries.isEmpty {
                    HStack(spacing: 12) {
                        let selected = visibleEntries.first { $0.id == selection }
                        FormSearchField("Search memories", text: $search)
                        Text("\(list.entries.count) of \(MemoryList.entryLimit) memories")
                            .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                            .accessibilityValue("\(list.usedBytes) of \(MemoryList.storageLimit) bytes")
                            .help("\(list.usedBytes) of \(MemoryList.storageLimit) bytes")
                        FritzIconMenu("Memory Actions", systemImage: "ellipsis") {
                            if let selected { actions(for: selected) }
                        }
                        .disabled(!canEdit || editing != nil || selected == nil)
                    }
                    memoryList
                        .frame(idealHeight: 220)
                }
                Text("When Memories is on in Context, Fritz includes saved memories in chat requests, even to remote models.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } else if let error, !loading {
            ContentUnavailableView {
                Label("Couldn’t Load Memories", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error).textSelection(.enabled)
            } actions: {
                FritzButton("Try Again") { Task { await load() } }
            }
        } else {
            ProgressView("Loading Memories").controlSize(.small)
        }
    }

    private var editor: some View {
        HStack(spacing: 8) {
            let field = TextField("What should Fritz remember?", text: Binding(
                get: { draft.text },
                set: { text in
                    if editing != nil { editing?.text = text }
                    else { addition.text = text }
                    error = nil
                }
            ), axis: .vertical)
            .textFieldStyle(.plain)
            .lineLimit(1...4)
            .fixedSize(horizontal: false, vertical: true)
            .focused($editorFocused)
            .onSubmit(save)
            .onKeyPress(.return, phases: .down) { key in
                guard key.modifiers.isEmpty else { return .ignored }
                save()
                return .handled
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            if #available(macOS 26.0, *) {
                field.glassEffect(.regular, in: .rect(cornerRadius: 18))
            } else {
                field.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            }
            if editing != nil {
                FritzButton("Cancel") {
                    editing = nil
                    error = nil
                    editorFocused = true
                }
                .controlSize(.large)
                .keyboardShortcut(.cancelAction)
            }
            FritzButton(editing == nil ? "Add" : "Save", isPrimary: true, action: save)
                .controlSize(.large)
                .disabled(!canSave)
        }
        .modifier(FritzGlassControlGroup())
        .disabled(!canEdit)
        .onAppear { editorFocused = search.isEmpty && deleting == nil }
    }

    private var memoryList: some View {
        List(visibleEntries, selection: $selection) { entry in
            HStack(spacing: 12) {
                Text(entry.text)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if entry.automatic == true {
                    Label("Automatic", systemImage: "sparkles")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help("Saved automatically from chat")
                }
            }
            .padding(.vertical, 7)
            .frame(minHeight: 34)
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel("Saved Memories")
        .onDeleteCommand { deleting = visibleEntries.first { $0.id == selection } }
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let entry = visibleEntries.first(where: { ids.contains($0.id) }) {
                actions(for: entry)
            }
        } primaryAction: { ids in
            if let entry = visibleEntries.first(where: { ids.contains($0.id) }) { edit(entry) }
        }
        .disabled(!canEdit || editing != nil)
        .overlay {
            if visibleEntries.isEmpty { ContentUnavailableView.search(text: search) }
        }
    }

    @ViewBuilder private func actions(for entry: Entry) -> some View {
        Button("Edit", systemImage: "pencil") { edit(entry) }
        Button("Delete…", systemImage: "trash", role: .destructive) { deleting = entry }
    }

    private func edit(_ entry: Entry) {
        editing = entry
        selection = entry.id
        error = nil
        editorFocused = true
    }

    private func save() {
        guard canSave else { return }
        mutation = .save(draft)
    }

    private func apply(_ change: Mutation) async {
        defer { mutation = nil }
        do {
            switch change {
            case .save(let entry):
                list = try await agent.request("memory.save", params: [
                    "id": entry.id.uuidString, "text": entry.trimmedText,
                ], as: MemoryList.self)
                if editing == nil { addition = Entry(text: "") }
                editing = nil
                selection = entry.id
                search = ""
                editorFocused = true
            case .delete(let id):
                list = try await agent.request("memory.delete", params: ["id": id.uuidString], as: MemoryList.self)
                if selection == id { selection = nil }
                if list?.entries.isEmpty == true { search = "" }
            }
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    private func load() async {
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            let result: MemoryList = try await agent.request("memory.list")
            guard !Task.isCancelled else { return }
            list = result
            error = nil
            guard !handledRequest else { return }
            handledRequest = true
            switch request ?? .list {
            case .list: break
            case .add(let text):
                addition.text = text
            case .forget(let text):
                let matches = result.entries.filter { $0.text.localizedCaseInsensitiveContains(text) }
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
}

private struct FritzHarnessSettingsView: View {
    @Bindable var settings: AppSettings
    @State private var editingInstructions = false

    var body: some View {
        SettingsForm {
            Section {
                tokenPicker("Context Budget", selection: $settings.harness.contextTokens,
                            options: [4_096, 8_192, 16_384, 32_768, 65_536, 131_072, 262_144, 524_288, 1_048_576])
                tokenPicker("Reply Reserve", selection: $settings.harness.reserveTokens,
                            options: [512, 1_024, 2_048, 4_096, 8_192, 16_384, 32_768])
            } footer: {
                Text("For local chat, Automatic leaves Metal memory available for macOS and other apps when sizing the window. A fixed budget requests a specific window. For remote chat, Automatic uses the reported limit or the catalog. The reply reserve leaves room for generated text.")
                SettingsActions {
                    FritzButton("Edit Default Chat Instructions…") { editingInstructions = true }
                }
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
            } footer: {
                SettingsActions {
                    FritzButton("Edit OpenUI Prompt…") { editingInstructions = true }
                        .disabled(!settings.isOpenUIEnabled)
                }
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
    @State private var storageRefresh = UUID()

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
                Section {
                    ModelStorageLocation(storage: modelStorage, pathFontSize: settingsRowFontSize, refreshID: storageRefresh)
                        .id("model-storage")
                } header: {
                    Text("Downloads")
                } footer: {
                    if modelStorage.error != nil && modelStorage.info == nil {
                        SettingsActions {
                            FritzButton("Retry") { storageRefresh = UUID() }
                                .disabled(modelStorage.isBusy)
                        }
                    }
                }
                Section {
                    SettingsPicker("Update Channel", selection: $settings.updateChannel) {
                        ForEach(AppUpdateChannel.allCases) { option in
                            Text(option.title).font(settingsRowFont).tag(option.rawValue)
                        }
                    }
                } header: {
                    Text("Maintenance")
                } footer: {
                    SettingsActions {
                        FritzButton("Licenses…") { showsLicenses = true }
                        FritzButton("Install Command Line") {
                            installResult = CommandLineInstaller().install()
                        }
                    }
                    if let installResult {
                        Label(installResult.message, systemImage: installResult.systemImage)
                            .textSelection(.enabled)
                    }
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
            FritzButton("Done", isPrimary: true) { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .frame(width: 480)
    }

    private func licenseLink(_ title: String, destination: URL) -> some View {
        Link(destination: destination) {
            HStack(spacing: 12) {
                Text(title)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets())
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

    let state: FritzState
    @Bindable var settings: AppSettings
    @Binding var setup: ChatModelOption?
    @State private var catalog: Catalog?
    @State private var catalogError: String?
    @State private var inventory: DecisionModelInventory?
    @State private var decisionError: String?
    @State private var refresh = UUID()

    var body: some View {
        Group {
            if let catalog {
                SettingsForm {
                    Section {
                        FormToggle("Enable Decision Tool", isOn: $settings.decisionToolEnabled)
                    } header: {
                        Text("Decisions")
                    } footer: {
                        Text("Project chats and automatic memories use this model. Automatic prefers a local model, then a dedicated remote connection. Remote providers receive the evidence for each decision.")
                    }
                    if settings.decisionToolEnabled || settings.automaticMemories {
                        decisionModelSection
                    }
                    if settings.decisionToolEnabled {
                        toolSection("Decision Tool", tools: catalog.decision, availability: "Available to tool-capable project chat models when a decision model is installed or configured.")
                    }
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
        .task(id: state.agent.isRunning) {
            do {
                catalog = try await state.agent.request("tools.list")
                catalogError = nil
            } catch is CancellationError {
            } catch {
                catalogError = error.localizedDescription
            }
        }
    }

    private var decisionModelSection: some View {
        let selection = settings.decisionModel
        let providers = state.providers
        return Section {
            if let inventory, decisionError == nil {
                ModelPickerField(
                    "Chat Decision Model", models: inventory.pickerItems,
                    selectedModelID: selection, placeholder: selection.isEmpty ? "Choose Model…" : "Unavailable Model",
                    defaultModel: .init(id: AppSettings.automaticDecisionModel,
                        value: .select(AppSettings.automaticDecisionModel), displayName: "Automatic",
                        modelID: AppSettings.automaticDecisionModel, provider: .init(.ollaya))
                ) { choice in
                    switch choice {
                    case .select(let id): settings.decisionModel = id
                    case .setup(let model): setup = model
                    }
                }
            } else if decisionError != nil {
                LabeledContent("Chat Decision Model", value: "Unavailable")
            } else {
                LabeledContent("Chat Decision Model") {
                    ProgressView().controlSize(.small).accessibilityLabel("Loading Decision Models")
                }
            }
        } footer: {
            if let decisionError {
                SettingsActions {
                    Text(decisionError).font(.footnote).foregroundStyle(.red).textSelection(.enabled)
                    Spacer(minLength: 0)
                    FritzButton("Retry") { refresh = UUID() }
                }
            } else if let inventory {
                if !selection.isEmpty, selection != AppSettings.automaticDecisionModel,
                   !inventory.routingItems.contains(where: { $0.id == selection }) {
                    Text("The selected decision model is unavailable. Choose another model.")
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refresh = UUID()
        }
        .onChange(of: providers.modelDownloads.completedDownloads) { refresh = UUID() }
        .sheet(item: $setup, onDismiss: { refresh = UUID() }) { request in
            ModelsProviderEditor(store: providers, localModels: state.localModels,
                                 existing: providers.setupConnection(for: request), initialModel: request,
                                 decisionSelection: $settings.decisionModel)
        }
        .onChange(of: providers.agent.isRunning) { refresh = UUID() }
        .task(id: refresh) {
            do {
                let result: DecisionModelInventory = try await providers.agent.request("decisions.models")
                try Task.checkCancellation()
                inventory = result
                decisionError = nil
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                decisionError = error.localizedDescription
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
            let remote = localModels.remoteService
            Section {
                LabeledContent("Status", value: remote.status.title)
                if let address = remote.address {
                    LabeledContent("Tunnel Target") { Text(address).textSelection(.enabled) }
                }
            } header: {
                Text("Remote Model Access")
            } footer: {
                SettingsActions {
                    if remote.status == .running {
                        FritzButton("Copy Access Key") { localModels.copyRemoteModelKey() }
                        FritzButton("Stop Sharing") { localModels.disableRemoteModels() }
                    } else {
                        FritzButton("Share Local Models", isPrimary: true) { localModels.enableRemoteModels() }
                            .disabled(remote.status == .starting || remote.status == .stopping)
                    }
                }
                if let error = remote.error {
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
    let save: (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        FritzDialog(title) {
            VStack(alignment: .leading, spacing: 10) {
                TextEditor(text: $instructions)
                    .font(.body)
                    .accessibilityLabel(title)
                    .frame(height: 160)
                    .border(.quaternary)
                if let footer { Text(footer).font(.callout).foregroundStyle(.secondary) }
                if let error { Text(error).foregroundStyle(.orange) }
            }
            .padding(.horizontal, 24)
            .disabled(saving)
        } actions: {
            if let resetValue {
                FritzButton(resetValue.isEmpty ? "Clear" : "Restore Default") { instructions = resetValue }
                    .disabled(saving || instructions == resetValue)
            }
            Spacer()
            FritzButton("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
            FritzButton("Save", isPrimary: true, action: commit).keyboardShortcut(.defaultAction).disabled(saving)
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
