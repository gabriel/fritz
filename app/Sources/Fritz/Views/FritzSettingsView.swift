import FormsUI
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
    case harness
    case orchestration = "decision" // Preserve the saved Settings page across the rename.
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
        case .openUI: "OpenUI"
        case .harness: "Harness"
        case .orchestration: "Orchestration"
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
        case .openUI: "rectangle.3.group"
        case .harness: "slider.horizontal.3"
        case .orchestration: OrchestrationButton.systemImage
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
    // Keep the setup choice when Change opens General → Model Storage.
    @State private var decisionSetup: DecisionSetup?

    var body: some View {
        SettingsSplitView(
            selection: selection,
            sidebarWidth: (min: 180, ideal: 190, max: 245),
            sidebarBackground: FritzWindowStyle.workspaceBackground,
            detailBackground: FritzWindowStyle.settingsBackground(colorScheme)
        ) {
            settingsRows([.general])

            Section("Chat") {
                settingsRows([.harness, .orchestration, .memory, .tools])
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
                    Text("When enabled, Fritz sends excerpts from your new messages and saved memories to the model in Settings → Orchestration. Automatic can use a remote provider.")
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
        case .orchestration:
            FritzOrchestrationSettingsView(state: state, setup: $decisionSetup)
        case .calendar:
            CalendarSettingsView(calendar: state.calendar)
        case .telegram:
            TelegramSettingsView(channel: state.integrations.telegram)
        case .integrations:
            PersonalIntegrationsSettingsView(integrations: state.integrations)
        case .tools:
            FritzToolsSettingsView(agent: state.agent, decisionToolEnabled: state.settings.decisionToolEnabled)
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

@MainActor
struct OrchestrationControls {
    static let summary = "Your chat model plans the work and writes the answer. The Decision Model routes each task to Plan, Worker or Fast."

    let settings: AppSettings
    @Binding var setup: OrchestrationSetup
    let plan: ChatModelOption?
    let inventory: DecisionModelInventory?
    let catalog: RemoteModelCatalog

    var toggle: some View {
        FormToggle("Enable Orchestration", isOn: $setup.enabled)
            .disabled(!setup.enabled && settings.orchestrationSkillIssue != nil)
    }

    var optimization: some View {
        FormPicker("Optimization", selection: $setup.routing.optimization) {
            ForEach(WorkerRouting.Optimization.allCases, id: \.self) { choice in
                Text(choice.rawValue.capitalized).tag(choice)
            }
        }
    }

    /// Show the exact proposal before granting worker access. Never replace a saved target.
    var proposal: WorkerRouting {
        var routing = setup.routing
        guard setup.enabled, !setup.workers else { return routing }
        routing.enableRouting(decision: settings.decisionModel)
        if routing.decisionModel == nil, let inventory {
            let preferred = ProjectModelRecommendations.decision(for: plan?.provider, hardware: .current)
            let ready = inventory.routingItems
            let shared = plan?.connectionID.map { "remote:\($0.uuidString.lowercased())" }
            routing.decisionModel = ready.first { $0.id == shared }?.id
                ?? ready.first { $0.modelID == preferred && $0.isLocal }?.id
                ?? (ready.count == 1 ? ready.first?.id : nil)
        }
        if let plan, routing.defaultModel == nil {
            routing.suggestModels(plan: plan, models: settings.workerModels(), catalog: catalog)
        }
        return routing
    }

    func ready(_ routing: WorkerRouting) -> Bool {
        guard routing.enabled, routing.parameters(for: plan) != nil,
              inventory?.routingItems.contains(where: { $0.id == routing.decisionModel }) == true else { return false }
        return routing.available(in: settings.workerModels())
    }

    func roles(_ routing: WorkerRouting) -> some View {
        let models = settings.workerModels()
        let decision = inventory?.models.first { $0.id == routing.decisionModel }
        let decisionName = ProviderStore.decisionCatalog.first { $0.modelID == decision?.modelId }?.displayName
        func worker(_ target: WorkerRouting.Target?) -> ChatModelOption? {
            models.first { $0.id == target?.id }
        }
        let general = worker(routing.defaultModel)
        let fast = worker(routing.fast ?? routing.defaultModel)
        return Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 20, verticalSpacing: 10) {
            role("Plan", model: plan?.displayName ?? "Choose a chat model", connection: plan?.connectionName)
            role("Decision", model: decisionName ?? "Not configured", connection: decision?.name)
            role("Worker", model: general?.displayName ?? "Unavailable", connection: general?.connectionName)
            role("Fast", model: fast?.displayName ?? "Unavailable", connection: fast?.connectionName)
            if let target = routing.reasoning {
                let model = worker(target)
                role("Complex Tasks", model: model?.displayName ?? "Unavailable", connection: model?.connectionName)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func role(_ title: LocalizedStringKey, model: String, connection: String?) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            if let connection, connection != model {
                Text(verbatim: model)
                    .help("Connection: \(connection)")
            } else {
                Text(verbatim: model)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder func feedback(_ routing: WorkerRouting) -> some View {
        if let error = settings.error { Text(error).foregroundStyle(.red) }
        if let issue = settings.orchestrationSkillIssue { Text(issue).foregroundStyle(.red) }
        if setup.enabled {
            if !routing.enabled {
                Text("Workers use one fixed model. Configure task routing in Advanced.")
            } else if plan?.provider.isNative == true && !routing.includeLocalChats {
                Text("Routing for local chats is off. Review Worker Access in Advanced.")
            } else if !ready(routing) {
                Text("Routing needs an available chat, decision and worker model. Planning can run on its own.")
            } else {
                Text("The Decision Model receives task excerpts. Workers can receive tasks, reports and data from enabled sources. Additional charges may apply.")
            }
        }
    }
}

struct DecisionSetup: Identifiable {
    let model: ChatModelOption
    let routing: Bool
    var id: String { model.id }
}

struct FritzOrchestrationWindow: View {
    static let id = "orchestration"
    let state: FritzState
    @State private var setup: DecisionSetup?

    var body: some View {
        FritzOrchestrationSettingsView(state: state, setup: $setup)
            .font(settingsRowFont)
    }
}

struct FritzOrchestrationSettingsView: View {
    let state: FritzState
    @Bindable private var settings: AppSettings
    @Binding private var policy: OrchestrationSetup
    private let projectPlan: ChatModelOption?
    private let editingProject: Bool
    @Binding private var setup: DecisionSetup?
    @State private var advanced: Bool
    @State private var reviewRoles = false
    @State private var inventory: DecisionModelInventory?
    @State private var error: String?
    @State private var refresh = UUID()

    init(state: FritzState, setup: Binding<DecisionSetup?>, projectPlan: ChatModelOption? = nil,
         policy: Binding<OrchestrationSetup>? = nil) {
        self.projectPlan = projectPlan
        self.editingProject = policy != nil
        self._policy = policy ?? Binding(get: { state.settings.orchestrationSetup },
                                         set: { state.settings.orchestrationSetup = $0 })
        self.state = state
        self.settings = state.settings
        self._setup = setup
        self._advanced = State(initialValue: setup.wrappedValue != nil)
    }

    var body: some View {
        let providers = state.providers
        VStack(spacing: 0) {
            if !editingProject {
                Picker("Setup", selection: $advanced) {
                    Text("Simple").tag(false)
                    Text("Advanced").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 230)
                .padding(.top, 16)
            }

            if editingProject || advanced {
                GroupedForm {
                    orchestrationSkillSection
                    workerSections
                    if !editingProject { decisionSection }
                }
            } else {
                simpleSetup
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refresh = UUID()
        }
        .onChange(of: providers.modelDownloads.completedDownloads) { refresh = UUID() }
        .sheet(item: $setup, onDismiss: { refresh = UUID() }) { request in
            let router = Binding<String>(
                get: { policy.routing.decisionModel ?? "" },
                set: { policy.routing.decisionModel = $0 }
            )
            ModelsProviderEditor(store: providers, localModels: state.localModels,
                                 existing: providers.setupConnection(for: request.model), initialModel: request.model,
                                 decisionSelection: request.routing ? router : $settings.decisionModel)
        }
        .onChange(of: providers.agent.isRunning) { refresh = UUID() }
        .task(id: needsInventory ? refresh : nil) {
            guard needsInventory else {
                inventory = nil
                error = nil
                return
            }
            do {
                let result: DecisionModelInventory = try await providers.agent.request("decisions.models")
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

    private var canEnableWorkers: Bool { policy.routing.available(in: settings.workerModels()) }

    private var plan: ChatModelOption? {
        if editingProject { return projectPlan }
        guard let chat = state.workspace.selectedChat, chat.project != nil else { return state.providers.defaultChatModel }
        return chat.selectedModel
    }

    private var controls: OrchestrationControls {
        OrchestrationControls(settings: settings, setup: $policy,
                              plan: plan, inventory: inventory,
                              catalog: state.providers.modelCatalog)
    }

    private var simpleSetup: some View {
        let controls = controls
        let proposal = controls.proposal
        return GroupedForm {
            Section {
                controls.toggle
                if controls.setup.enabled {
                    controls.optimization
                    FormDisclosureButton(controls.setup.workers ? "Model Roles" : "Set Up Task Routing", isExpanded: $reviewRoles)
                    if reviewRoles {
                        controls.roles(proposal)
                        if !controls.setup.workers && controls.ready(proposal) {
                            Button("Enable Task Routing") {
                                var approved = controls.setup
                                approved.routing = proposal
                                approved.workers = true
                                policy = approved
                            }
                        }
                    }
                }
            } header: {
                VStack(spacing: 10) {
                    Image(systemName: OrchestrationButton.systemImage)
                        .font(.system(size: 36, weight: .medium))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text("Orchestration").font(.title2.bold())
                    Text(OrchestrationControls.summary)
                        .font(.body).fontWeight(.regular)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 360)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            } footer: {
                if controls.setup.enabled {
                    if !controls.setup.workers { Text("Planning only") }
                    inventoryStatus
                    if reviewRoles || controls.setup.workers || settings.error != nil {
                        controls.feedback(proposal)
                    }
                } else if let issue = settings.orchestrationSkillIssue ?? settings.error {
                    Text(issue).foregroundStyle(.red)
                }
            }
        }
    }

    private var decisionSection: some View {
        Section {
            FormToggle("Enable Decision Tool", isOn: $settings.decisionToolEnabled)
            if settings.decisionToolEnabled, let inventory, error == nil {
                ModelPickerField(
                    "Chat Decision Model", models: inventory.pickerItems,
                    selectedModelID: settings.decisionModel, placeholder: "Unavailable Model",
                    defaultModel: .init(id: AppSettings.automaticDecisionModel,
                                        value: .select(AppSettings.automaticDecisionModel), displayName: "Automatic",
                                        modelID: AppSettings.automaticDecisionModel, provider: .init(.ollaya))
                ) { choice in
                    switch choice {
                    case .select(let id): settings.decisionModel = id
                    case .setup(let model): setup = DecisionSetup(model: model, routing: false)
                    }
                }
            }
        } header: {
            Text("Decisions")
        } footer: {
            if let error = settings.error {
                Text(error).foregroundStyle(.red)
            }
            if settings.decisionToolEnabled {
                Text("Chat decisions are independent of routing. Automatic prefers a local model, then a dedicated remote connection. Remote providers receive the evidence for each decision.")
            }
        }
    }

    private var orchestrationSkillSection: some View {
        Section {
            switch ChatSkill.orchestration {
            case .success(let skill):
                FormToggle("Orchestration Skill", isOn: $policy.skill)
                    .disabled(settings.hasOrchestrationConflict)
                FormDisclosure("Instructions") {
                    Text(verbatim: skill.instructions)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            case .failure:
                FormToggle("Orchestration Skill", isOn: .constant(false)).disabled(true)
            }
        } footer: {
            if let issue = settings.orchestrationSkillIssue {
                Text(issue).foregroundStyle(.red)
            } else {
                Text("The chat model can load /orchestration to plan and review delegated tasks.")
            }
        }
    }

    private var routingEnabled: Bool { policy.routing.enabled }
    private var needsInventory: Bool { editingProject || advanced || policy.enabled }

    @ViewBuilder private var inventoryStatus: some View {
        if let error {
            Text(error).foregroundStyle(.red)
            Button("Retry") { refresh = UUID() }
        } else if inventory == nil {
            ProgressView("Loading Decision Models")
        }
    }

    @ViewBuilder private var workerSections: some View {
        let models = settings.workerModels()
        let duplicates = duplicateModelNames(in: models)
        let chat = state.workspace.selectedChat
        Section {
            controls.optimization
            if !editingProject, let chat, chat.project != nil {
                ModelPickerField("Plan Model", models: models.map {
                    ChatModelPickerPopover.item($0, installedLocalIDs: state.providers.installedLocalModelIDs,
                                                includesConnectionName: duplicates.contains($0.displayName))
                }, selectedModelID: chat.selectedModel?.id) { model in
                    guard state.workspace.selectedChat === chat, state.workspace.canSwitchChat else { return }
                    chat.select(model)
                    state.providers.record(model)
                }
                .disabled(!state.workspace.canSwitchChat)
            } else {
                LabeledContent("Plan Model", value: plan?.displayName ?? "Chat Model")
            }
            if let inventory, error == nil {
                ModelPickerField(
                    "Decision Model", models: inventory.pickerItems,
                    selectedModelID: policy.routing.decisionModel,
                    placeholder: policy.routing.decisionModel == nil ? "Choose Model…" : "Unavailable Model"
                ) { choice in
                    switch choice {
                    case .select(let id): policy.routing.decisionModel = id
                    case .setup(let model): setup = DecisionSetup(model: model, routing: true)
                    }
                }
            }
            workerModelPicker("Worker Model", models: models, selection: $policy.routing.defaultModel, required: true)
            workerModelPicker("Fast Model", models: models, selection: $policy.routing.fast)
            if policy.routing.reasoning != nil {
                workerModelPicker("Complex Tasks", models: models, selection: Binding(
                    get: { policy.routing.reasoning },
                    set: { target in
                        var routing = policy.routing
                        routing.reasoning = target
                        routing.usePlanModel = target == nil
                        policy.routing = routing
                    }
                ), emptyTitle: "Plan Model")
            }
        } header: {
            Text("Model Roles")
        } footer: {
            inventoryStatus
            Text("Plan is this chat’s model. It plans, handles complex tasks and writes the reply. Worker handles general tasks and Fast handles routine work.")
            if inventory?.routingItems.isEmpty == true {
                Text("Choose a Decision Model to set it up for routing.")
            } else if let id = policy.routing.decisionModel, let inventory,
                      !inventory.routingItems.contains(where: { $0.id == id }) {
                Text("The routing Decision Model is unavailable. Choose another model.")
            }
        }
        Section {
            FormToggle("Route Tasks with Decision Model", isOn: Binding(
                get: { routingEnabled },
                set: { enabled in
                    var routing = policy.routing
                    if enabled { routing.enableRouting(decision: settings.decisionModel) }
                    else { routing.enabled = false }
                    policy.routing = routing
                }
            ))
            FormToggle("Worker Agents", isOn: Binding(
                get: { policy.workers && canEnableWorkers },
                set: { policy.workers = $0 && canEnableWorkers }
            ))
                .disabled(!canEnableWorkers)
        } header: {
            Text("Delegation")
        } footer: {
            if !canEnableWorkers {
                Text(routingEnabled ? "Choose available worker and decision models to enable routing."
                     : "Choose an available worker model to enable workers.")
            }
            if policy.routing.defaultModel?.local == true {
                Text("Local workers run only in chats using the same model.")
            }
            if routingEnabled { Text("The Decision Model receives short excerpts of worker assignments.") }
            Text("Worker providers can receive tasks, reports and data from enabled sources. Additional charges may apply.")
        }
        Section {
            if policy.routing.defaultModel?.local == false || routingEnabled {
                FormToggle("Include Local Chats", isOn: $policy.routing.includeLocalChats)
            }
            FormDisclosure("Local-Only Worker Sources") {
                ForEach(["calendar", "reminders", "mail", "history", "folder"], id: \.self) { source in
                    let title = source == "history" ? "Past Chats" : source.capitalized
                    FormToggle("\(title)", isOn: Binding(
                        get: { policy.routing.localOnlySources?.contains(source) == true },
                        set: { policy.routing.restrictSource(source, local: $0) }
                    ))
                }
            }
        } header: {
            Text("Worker Access")
        } footer: {
            if policy.routing.localOnlySources?.isEmpty == false {
                Text("Selected worker sources require a local chat, local routing if enabled, and local workers for derived reports. Web workers cannot receive these reports. Ordinary chat tools are unaffected.")
            }
        }
    }
}

private func duplicateModelNames(in models: [ChatModelOption]) -> Set<String> {
    Set(Dictionary(grouping: models, by: \.displayName).compactMap { name, choices in
        choices.count > 1 ? name : nil
    })
}

@MainActor
func workerModelPicker(_ label: LocalizedStringKey, models: [ChatModelOption],
                       selection: Binding<WorkerRouting.Target?>, required: Bool = false,
                       emptyTitle: String? = "Worker Model") -> some View {
    let eligible = required ? models : models.filter { !$0.provider.isNative }
    let duplicates = duplicateModelNames(in: eligible)
    let choices = eligible.compactMap { model -> ModelPickerItem<WorkerRouting.Target?>? in
        guard let target = WorkerRouting.Target.from(model) else { return nil }
        let name = if duplicates.contains(model.displayName), let connection = model.connectionName {
            "\(model.displayName) · \(connection)"
        } else { model.displayName }
        return .init(id: target.id, value: target, displayName: name, modelID: model.modelID,
                     provider: .init(model.provider), sourceName: model.connectionName)
    }
    return ModelPickerField(
        label, models: choices, selectedModelID: selection.wrappedValue?.id ?? "none",
        placeholder: "Unavailable Model",
        defaultModel: emptyTitle.map {
            .init(id: "none", value: nil, displayName: required ? "None" : $0,
                  modelID: "none", provider: .init(.fritz))
        }
    ) { selection.wrappedValue = $0 }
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
                    Button("Done") { dismiss() }
                        .buttonStyle(FritzButtonStyle(.floating))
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
                        FritzSearchField("Search memories", text: $search)
                        Text("\(list.entries.count) of \(MemoryList.entryLimit) memories")
                            .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                            .accessibilityValue("\(list.usedBytes) of \(MemoryList.storageLimit) bytes")
                            .help("\(list.usedBytes) of \(MemoryList.storageLimit) bytes")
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
                Button("Try Again") { Task { await load() } }
                    .buttonStyle(FritzButtonStyle(.floating))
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
                Button("Cancel") {
                    editing = nil
                    error = nil
                    editorFocused = true
                }
                .buttonStyle(FritzButtonStyle(.floating, size: .large))
                .keyboardShortcut(.cancelAction)
            }
            Button(editing == nil ? "Add" : "Save", action: save)
                .buttonStyle(FritzButtonStyle(.floatingPrimary, size: .large))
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
    let decisionToolEnabled: Bool
    @State private var catalog: Catalog?
    @State private var catalogError: String?

    var body: some View {
        Group {
            if let catalog {
                SettingsForm {
                    if decisionToolEnabled {
                        toolSection("Decision", tools: catalog.decision, availability: "Available to tool-capable chat models when a decision model is installed or configured.")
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
