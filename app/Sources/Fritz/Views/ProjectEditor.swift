import FormsUI
import Fritz
import FritzUI
import SwiftUI
import ToastUI
import UniformTypeIdentifiers

/// Prefer general-purpose, tool-capable models for everyday conversations.
/// Only offer a recommendation if this exact provider still lists it.
enum ProjectModelRecommendations {
    static let orchestrationProviders = AIProviderPreset.allCases.filter { roles(for: $0) != nil }

    static func chat(for provider: AIProviderPreset, in models: [ChatModelOption]) -> ChatModelOption? {
        let ids: [String]
        if let roles = roles(for: provider) {
            ids = provider == .adapter(.openAI) ? roles.plan : roles.worker
        } else if provider == .amazonBedrockRuntime {
            ids = [provider.defaultModelID]
        } else {
            return nil
        }
        return first(ids, in: models.filter { $0.displayProvider == provider })
    }

    /// List model IDs newest first. Each role uses the first one the provider offers.
    private static func roles(for provider: AIProviderPreset) -> (plan: [String], worker: [String], fast: [String])? {
        switch provider {
        case .adapter(.openAI): return (["gpt-6.3-astra"], ["gpt-6.2-sol"], ["gpt-6-luna"])
        case .adapter(.anthropic):
            let sonnet = ["claude-sonnet-5-6", "claude-sonnet-5-5"]
            return (["claude-opus-5-6", "claude-opus-5-5"], sonnet, sonnet)
        case .adapter(.openRouter):
            let sonnet = ["anthropic/claude-sonnet-5.6", "anthropic/claude-sonnet-5.5"]
            return (["anthropic/claude-opus-5.6", "anthropic/claude-opus-5.5"], sonnet, sonnet)
        case .adapter(.gemini): return (["gemini-4-carbon"], ["gemini-helium"], ["gemini-3.8-flash"])
        default: return nil
        }
    }

    private static func first(_ ids: [String], in models: [ChatModelOption]) -> ChatModelOption? {
        ids.lazy.compactMap { id in models.first { $0.modelID == id } }.first
    }

    static func plan(for provider: AIProviderPreset, in models: [ChatModelOption]) -> ChatModelOption? {
        first(roles(for: provider)?.plan ?? [], in: models.filter { $0.displayProvider == provider })
            ?? chat(for: provider, in: models)
    }

    /// Preview catalog choices before setup. Once connected, use only models from that connection.
    @MainActor static func workers(for plan: ChatModelOption, in models: [ChatModelOption],
                                  catalog: RemoteModelCatalog) -> (worker: ChatModelOption, fast: ChatModelOption?) {
        let choices = models.filter {
            $0.displayProvider == plan.displayProvider && $0.connectionID == plan.connectionID
                && $0.category == .llm && $0.status != .deprecated && $0.status != .retired
        }
        if let roles = roles(for: plan.displayProvider) {
            return (first(roles.worker, in: choices) ?? plan, first(roles.fast, in: choices))
        }
        guard !plan.provider.isNative else { return (plan, nil) }
        let priced = choices.compactMap { model -> (model: ChatModelOption, rate: Double)? in
            guard model.capabilities.isRecommendedInChatPicker,
                  catalog.metadata(provider: model.provider, modelID: model.modelID)?["tool_call"] == .bool(true),
                  let price = catalog.pricing(provider: model.provider, modelID: model.modelID) else { return nil }
            return (model, price.input + price.output)
        }
        let cheapest = priced.min { ($0.rate, $0.model.modelID) < ($1.rate, $1.model.modelID) }
        return (plan, cheapest?.model)
    }

    static func decision(for chat: AIProviderKind?, hardware: LocalModelHardware) -> String {
        if chat == .openAI { return AIProviderKind.openAIDecisions.decisionModelID }
        if hardware.appleSilicon, let local = NativeModelDescriptor.decisionCatalog.first(where: {
            $0.id == "pplx-decider-flash-v1.2-q8_0" && hardware.canRun($0)
        }) { return local.id }
        return AIProviderKind.jev.decisionModelID
    }
}

/// Build editable role selections from installed models and saved connections.
@MainActor
struct OrchestrationPresets {
    static func providerPlan(for provider: AIProviderPreset, current: ChatModelOption?,
                             in models: [ChatModelOption]) -> ChatModelOption? {
        let choices = models.filter {
            $0.displayProvider == provider && $0.category == .llm && $0.status != .deprecated && $0.status != .retired
        }
        let connected = choices.filter { $0.connectionID != nil }
        let sameConnection = connected.filter { $0.connectionID == current?.connectionID }
        // Only preview the catalog if the provider hasn't been connected yet.
        let available = sameConnection.isEmpty ? connected : sameConnection
        return ProjectModelRecommendations.plan(for: provider, in: available.isEmpty ? choices : available)
            ?? available.first { $0.id == current?.id } ?? available.first
    }

    struct Selection {
        let plan: ChatModelOption
        let worker: ChatModelOption
        var fast: ChatModelOption?
        var decision: String?
    }

    /// Presets that run every role on one named local model.
    enum LocalFamily: CaseIterable {
        case museGlimmer, qwen4

        var title: LocalizedStringKey {
            switch self {
            case .museGlimmer: "Muse Glimmer"
            case .qwen4: "Qwen4"
            }
        }

        func contains(_ model: NativeModelDescriptor) -> Bool {
            guard !model.isAbliterated else { return false }
            return switch self {
            case .museGlimmer: model.family == "Muse Glimmer"
            case .qwen4: model.family == "Qwen" && model.modelSpecs?.version == "4"
            }
        }

        static func matching(_ model: ChatModelOption, in catalog: [NativeModelDescriptor]) -> Self? {
            guard model.provider == .fritz, let entry = catalog.first(where: { $0.id == model.modelID }) else { return nil }
            return allCases.first { $0.contains(entry) }
        }
    }

    let families: [LocalFamily: Selection]
    let local: Selection?
    let routed: Selection?
    let hybrid: Selection?

    init(plan: ChatModelOption?, workerID: String?, models: [ChatModelOption],
         catalog: [NativeModelDescriptor], inventory: DecisionModelInventory?) {
        let connected = models.filter {
            $0.connectionID != nil && $0.category == .llm && $0.status != .deprecated && $0.status != .retired
        }
        let locals = connected.filter { $0.provider == .fritz }
        let sizes = Dictionary(catalog.map { ($0.id, $0.size) }, uniquingKeysWith: min)
        // Keep the current local model if it qualifies. Otherwise prefer the largest download.
        func preferred(in choices: [ChatModelOption]) -> ChatModelOption? {
            choices.first { $0.id == plan?.id } ?? choices.first { $0.id == workerID }
                ?? choices.max { (sizes[$0.modelID] ?? 0) < (sizes[$1.modelID] ?? 0) }
        }
        let members = Dictionary(grouping: locals) { LocalFamily.matching($0, in: catalog) }
        let named = LocalFamily.allCases.compactMap { family in
            preferred(in: members[family] ?? []).map { (family, $0) }
        }
        let worker = locals.first { $0.id == plan?.id } ?? locals.first { $0.id == workerID }
            ?? named.first?.1 ?? preferred(in: locals)
        let smallest = locals.min { (sizes[$0.modelID] ?? .max) < (sizes[$1.modelID] ?? .max) }
        let routers = inventory?.routingItems.filter { $0.id.hasPrefix("local:") } ?? []
        let decision = (routers.first { $0.modelID == "pplx-decider-flash-v1.2-q8_0" } ?? routers.first)?.id
        let remote = connected.filter { !$0.provider.isNative }
        let connection = remote.first { $0.connectionID == plan?.connectionID } ?? remote.first
        let planner = connection.flatMap { selected in
            Self.providerPlan(for: selected.displayProvider, current: selected, in: remote)
        }

        families = Dictionary(uniqueKeysWithValues: named.map { ($0.0, Selection(plan: $0.1, worker: $0.1)) })
        local = worker.map { Selection(plan: $0, worker: $0) }
        routed = worker.flatMap { worker in
            decision.map { Selection(plan: worker, worker: worker, fast: smallest, decision: $0) }
        }
        hybrid = worker.flatMap { worker in
            planner.map { Selection(plan: $0, worker: worker, fast: decision == nil ? nil : smallest, decision: decision) }
        }
    }
}

@MainActor @Observable final class ProjectEditorRequest: Identifiable {
    enum FolderChoice { case none, suggested, existing }

    let id = UUID()
    let creating: Bool
    var draft: FritzProject
    private var suggestedName: String?
    var folderChoice: FolderChoice {
        didSet { clearError() }
    }
    let errors = ToastCenter()

    func clearError() {
        if let toast = errors.pending.first { errors.dismiss(toast.id) }
    }

    func report(_ error: any Error) {
        clearError()
        errors.report(error)
    }

    private(set) var choosingModel = false

    init(newProjectWith settings: AppSettings, suggestedName: String = "") {
        creating = true
        self.suggestedName = suggestedName
        draft = FritzProject(name: suggestedName)
        folderChoice = .suggested
        if settings.orchestrationSkillIssue != nil {
            draft.configuration.orchestration.enabled = false
        }
    }

    init(project: FritzProject) {
        creating = false
        draft = project
        folderChoice = project.folder == nil ? .none : .existing
    }

    // The open chat can have a different Plan model from the project's default.
    struct ComposerPlan {
        let threadID: UUID
        var model: ChatModelOption?
        var effort: ChatReasoningEffort
        var speed: ChatSpeed

        mutating func select(_ choice: ChatModelOption) {
            guard choice.id != model?.id else { return }
            model = choice
            effort = choice.defaultReasoning ?? .medium
            speed = choice.defaultSpeed
        }
    }

    var composerPlan: ComposerPlan?

    convenience init?(composer chat: ChatStore) {
        guard let project = chat.project else { return nil }
        self.init(project: project)
        if project.configuration.orchestration.enabled {
            composerPlan = ComposerPlan(threadID: chat.threadID, model: chat.selectedModel,
                                        effort: chat.effort, speed: chat.speed)
        }
    }

    func apply(_ preset: OrchestrationPresets.Selection) {
        draft.configuration.orchestration.customPreset = nil
        var routing = draft.configuration.orchestration.routing
        routing.defaultModel = .from(preset.worker)
        routing.fast = preset.fast.flatMap(WorkerRouting.Target.from)
        routing.reasoning = nil
        routing.usePlanModel = false
        routing.allowRemotePlan = !preset.plan.provider.isNative
        routing.enabled = preset.decision != nil
        routing.decisionModel = preset.decision
        routing.includeLocalChats = preset.plan.provider.isNative && routing.enabled
        draft.configuration.orchestration.routing = routing
    }

    // Let the same recommendations drive the catalog preview and the connected proposal.
    func applyProviderPreset() {
        draft.configuration.orchestration.customPreset = nil
        var routing = draft.configuration.orchestration.routing
        routing.defaultModel = nil
        routing.fast = nil
        routing.reasoning = nil
        routing.usePlanModel = true
        routing.allowRemotePlan = nil
        routing.enabled = true
        routing.decisionModel = nil
        routing.includeLocalChats = false
        draft.configuration.orchestration.routing = routing
    }

    func save(in workspace: WorkspaceStore, model: ChatModelOption? = nil,
              orchestration: OrchestrationSetup) async throws -> ChatModelOption? {
        var project = draft
        project.folder = selectedFolder
        project.configuration.orchestration = orchestration
        var selection = model
        if let composerPlan {
            guard let chat = workspace.selectedChat, chat.threadID == composerPlan.threadID else {
                throw AgentFailure(message: "The open chat changed. Reopen Orchestration Models.")
            }
            // Saving a different role must not promote a historical chat's Plan to the project default.
            selection = composerPlan.model?.id == chat.selectedModel?.id ? nil : composerPlan.model
        }
        do {
            try await workspace.saveProject(project, creatingFolder: folderChoice == .suggested, model: selection)
        } catch let error as FritzProject.FolderError {
            if creating { back() }
            throw error
        }
        if let composerPlan, let chat = workspace.selectedChat, chat.threadID == composerPlan.threadID {
            if chat.effort != composerPlan.effort { chat.effort = composerPlan.effort }
            if chat.speed != composerPlan.speed { chat.speed = composerPlan.speed }
        }
        return selection
    }

    // Keep the last explicit choice in the draft while trying other menu options.
    var selectedFolder: URL? {
        switch folderChoice {
        case .none: nil
        case .suggested: FritzProject.defaultFolder(name: draft.name)
        case .existing: draft.folder
        }
    }

    func chooseFolder(_ folder: URL) {
        draft.folder = folder
        folderChoice = .existing
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == suggestedName {
            useFolderName()
        }
    }

    var folderName: String? {
        guard creating, folderChoice == .existing else { return nil }
        return draft.folder?.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func useFolderName() {
        guard let folderName else { return }
        draft.name = folderName
        suggestedName = folderName
        clearError()
    }

    func continueToModel(among projects: [FritzProject]) async {
        clearError()
        var project = draft
        project.folder = selectedFolder
        do {
            let checked = try await project.checkedForSetup(among: projects, suggested: folderChoice == .suggested)
            try Task.checkCancellation()
            draft.name = checked.name
            choosingModel = true
        } catch { report(error) }
    }

    func back() {
        clearError()
        choosingModel = false
    }
}

struct ProjectDirectoryMenu: View {
    let request: ProjectEditorRequest
    let chooseDirectory: () -> Void

    var body: some View {
        let path = request.selectedFolder?.path
        let title = path.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "No Directory"
        Menu {
            actions
        } label: {
            Text(title).lineLimit(1).truncationMode(.middle)
        }
        .menuOrder(.fixed)
        .menuStyle(.borderlessButton)
        .frame(maxWidth: 300, alignment: .trailing)
        .help(path ?? title)
        .accessibilityLabel("Directory")
        .accessibilityValue(path ?? title)
    }

    @ViewBuilder var actions: some View {
        Button("No Directory") { request.folderChoice = .none }
        Button("Default Directory") { request.folderChoice = .suggested }
        if let folder = request.draft.folder {
            Button((folder.path as NSString).abbreviatingWithTildeInPath) { request.chooseFolder(folder) }
        }
        Divider()
        Button("Choose Directory…", action: chooseDirectory)
        if let folderName = request.folderName, request.draft.name != folderName {
            Button("Use Folder Name", action: request.useFolderName)
        }
    }
}

struct ProjectEditor: View {
    let state: FritzState
    @Bindable var request: ProjectEditorRequest
    private var creating: Bool { request.creating }
    private var providers: ProviderStore { state.providers }
    private var settings: AppSettings { state.settings }

    @Environment(\.openWindow) private var openWindow
    @State private var preparingPlan: ChatModelOption?
    @State private var choosingFolder = false
    @State private var checkingDetails = false
    @State private var saving = false
    @State private var modelLoaded = false
    @State private var modelLoadError: String?
    @State private var modelEdited = false
    @State private var initialModelID: String?
    @State private var unavailableModel: String?
    @State private var showingAdvanced = false
    @State private var modelsExpanded = false
    @State private var catalogWorker: ChatModelOption?
    @State private var catalogFast: ChatModelOption?
    @State private var provider: AIProviderPreset = .adapter(.openAI)
    @State private var chatID: String?
    @State private var manualID = ""
    @State private var setup: ChatModelOption?
    @State private var settingUpPreset = false
    @State private var inventory: DecisionModelInventory?
    @State private var inventoryError: String?
    @State private var refresh = UUID()

    private var canSave: Bool {
        !request.draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && state.workspace.canEditProjects
    }

    private var orchestration: OrchestrationSetup {
        get { request.draft.configuration.orchestration }
        nonmutating set { request.draft.configuration.orchestration = newValue }
    }

    private var chatChoices: [ChatModelOption] {
        var choices = providers.pickerModels.filter { $0.displayProvider == provider && $0.status != .deprecated }
        // A manually configured endpoint may lack a recommended catalog entry.
        if let chatID, !choices.contains(where: { $0.id == chatID }),
           let configured = providers.models.first(where: { $0.id == chatID && $0.displayProvider == provider }),
           configured.status != .retired {
            choices.append(configured)
        }
        return choices
    }

    private func selected(in choices: [ChatModelOption]) -> ChatModelOption? {
        if choices.isEmpty {
            let id = manualID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !provider.provider.isNative else { return nil }
            return ChatModelOption(id: "manual:\(provider.id):\(id)", displayName: id,
                                   provider: provider.provider, modelID: id, baseURL: provider.baseURL)
        }
        if unavailableModel != nil && !modelEdited { return nil }
        if let chatID { return choices.first { $0.id == chatID } }
        if orchestration.enabled {
            let connected = choices.filter { $0.connectionID != nil }
            return ProjectModelRecommendations.plan(for: provider, in: connected.isEmpty ? choices : connected)
                ?? connected.first
        }
        return ProjectModelRecommendations.chat(for: provider, in: choices)
            ?? choices.first { $0.connectionID != nil }
    }

    var body: some View {
        let pickingRoles = request.composerPlan != nil
        let choices = pickingRoles ? [] : chatChoices
        let model = pickingRoles ? request.composerPlan?.model : selected(in: choices)
        let controls = OrchestrationControls(settings: settings, setup: $request.draft.configuration.orchestration,
                                             plan: model, inventory: inventory, catalog: providers.modelCatalog)
        let proposal = controls.proposal
        let needsDecisions = (!creating || request.choosingModel) && orchestration.enabled
        Group {
            if creating {
                onboarding(choices, model: model, controls: controls, proposal: proposal)
            } else {
                ChatProjectSettings(pickingRoles ? "Orchestration Models" : "Project Settings",
                                    height: pickingRoles ? 440 : (orchestration.enabled ? 660 : 460),
                                    error: nil) {
                    if !pickingRoles { details }
                    modelSection(choices, model: model, controls: controls, proposal: proposal)
                } actions: {
                    if !pickingRoles && modelLoaded && orchestration.enabled {
                        advancedButton
                        Spacer(minLength: 0)
                    }
                    cancel
                    actions(model, proposal: proposal)
                }
                .interactiveDismissDisabled(saving)
            }
        }
        .disabled(saving || preparingPlan != nil)
        .toastHost(request.errors)
        .onChange(of: request.draft.name) { request.clearError() }
        .task(id: checkingDetails) {
            guard checkingDetails else { return }
            defer { checkingDetails = false }
            await request.continueToModel(among: state.workspace.projects)
        }
        .task(id: preparingPlan?.id) {
            guard let model = preparingPlan else { return }
            defer { preparingPlan = nil }
            do {
                let ready = try await providers.prepareLocalModel(model)
                try Task.checkCancellation()
                if let ready { selectPlan(ready) }
                else { setup = model }
            } catch {
                if !Task.isCancelled { request.report(error) }
            }
        }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            do { request.chooseFolder(try result.get()) }
            catch { request.report(error) }
        }
        .task(id: providers.hasLoadedModels) {
            guard providers.hasLoadedModels, !modelLoaded else { return }
            await loadModel()
        }
        .sheet(isPresented: $showingAdvanced) {
            FritzDialog("Advanced Orchestration", separatesActions: true) {
                OrchestrationAccess(routing: $request.draft.configuration.orchestration.routing)
            } actions: {
                FritzButton("Done", isPrimary: true) { showingAdvanced = false }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 12)
            .frame(width: 520, height: 460)
        }
        .onChange(of: providers.modelDownloads.completedDownloads) { refresh = UUID() }
        .onChange(of: providers.connections) { refresh = UUID() }
        .task(id: needsDecisions ? refresh : nil) {
            guard needsDecisions else { return }
            await loadDecisions()
        }
        .sheet(item: $setup, onDismiss: {
            settingUpPreset = false
            refresh = UUID()
        }, content: providerEditor)
    }

    private func providerEditor(_ selection: ChatModelOption) -> some View {
        let decision = Binding<String>(
            get: { orchestration.routing.decisionModel ?? "" },
            set: { orchestration.routing.decisionModel = $0 }
        )
        return ModelsProviderEditor(store: providers, localModels: state.localModels,
                                    existing: providers.setupConnection(for: selection), initialModel: selection,
                                    decisionSelection: selection.category == .decision ? decision : nil) { connection in
            guard selection.category == .llm, connection.category == .llm else { return }
            let saved = ChatModelOption(connection: connection)
            if settingUpPreset { request.applyProviderPreset() }
            provider = saved.displayProvider
            selectPlan(saved)
        }
    }

    private var advancedButton: some View {
        FritzButton("Advanced…") { showingAdvanced = true }
    }

    private var cancel: some View {
        FritzButton("Cancel") { state.projectEditor = nil }
            .keyboardShortcut(.cancelAction)
    }

    private func onboarding(_ choices: [ChatModelOption], model: ChatModelOption?,
                            controls: OrchestrationControls, proposal: OrchestrationSetup) -> some View {
        ChatProjectSetup(
            name: request.draft.name, firstProject: state.workspace.projects.isEmpty, choosingModel: request.choosingModel,
            modelTitle: orchestration.enabled ? "Set Up Orchestration" : "Choose a Chat Model",
            modelSymbol: orchestration.enabled ? OrchestrationButton.systemImage : "bubble.left.and.bubble.right.fill",
            canContinue: canSave && !checkingDetails, error: nil,
            next: { checkingDetails = true }, back: request.back
        ) {
            if request.choosingModel {
                modelSection(choices, model: model, controls: controls, proposal: proposal)
            } else {
                details.disabled(checkingDetails)
            }
        } advanced: {
            if modelLoaded && orchestration.enabled { advancedButton }
        } actions: {
            if request.choosingModel { actions(model, proposal: proposal) }
        } secondary: {
            if request.choosingModel, model?.connectionID == nil, providers.defaultChatModel == nil,
               modelLoaded || providers.error != nil {
                FritzButton("Create Without Model") { save(nil, orchestration: orchestration) }
                    .disabled(!canSave)
            }
            cancel
        }
    }

    private func modelSection(_ choices: [ChatModelOption], model: ChatModelOption?,
                              controls: OrchestrationControls, proposal: OrchestrationSetup) -> some View {
        let namedProvider = modelLoaded && orchestration.enabled
            ? controls.providerPreset(for: proposal.routing, in: request.composerPlan == nil ? choices : settings.workerModels())
            : nil
        return Section {
            if request.composerPlan == nil { controls.toggle }
            if modelLoaded && orchestration.enabled {
                presetMenu(plan: model, routing: proposal.routing, namedProvider: namedProvider)
            }
            if let plan = request.composerPlan {
                composerRoles(plan, proposal: proposal.routing)
                    .disabled(!modelLoaded)
            } else if modelLoaded {
                if namedProvider == nil { providerPicker }
                if orchestration.enabled {
                    modelRoles(choices, model: model, proposal: proposal.routing)
                } else {
                    planPicker(choices, model: model, label: "Default Model")
                }
            }
        } footer: {
            if preparingPlan != nil {
                ProgressView("Setting Up Model")
            } else if let unavailableModel, !modelEdited {
                Text("Unavailable model: \(unavailableModel)").foregroundStyle(.red)
            } else if !modelLoaded {
                if let modelLoadError {
                    Text(modelLoadError).foregroundStyle(.red)
                    FritzButton("Retry") { Task { await loadModel() } }
                } else if let error = providers.error {
                    Text(error).foregroundStyle(.red)
                    FritzButton("Retry") { Task { await providers.refresh() } }
                } else {
                    ProgressView("Loading Providers")
                }
            } else if let issue = settings.orchestrationSkillIssue {
                Text(issue).foregroundStyle(.red)
            } else if orchestration.enabled {
                if let error = settings.error {
                    Text(error).foregroundStyle(.red)
                } else if let inventoryError {
                    if !proposal.routing.enabled { controls.summary(proposal) }
                    Text(inventoryError).foregroundStyle(.red)
                    FritzButton("Retry") { refresh = UUID() }
                } else if request.composerPlan == nil && model?.connectionID == nil {
                    Text("The Plan Model breaks your request into tasks.")
                } else if inventory != nil {
                    controls.summary(proposal)
                }
            } else if !provider.provider.isNative {
                Text("Your provider receives messages and shared context.")
            }
        }
    }

    private func presetTitle(plan: ChatModelOption?, routing: WorkerRouting) -> LocalizedStringKey {
        guard orchestration.customPreset != true, let plan, routing.matchesPlan(plan), routing.defaultModel?.local == true,
              routing.workerHandlesComplexTasks, !routing.enabled ||
                (routing.fast?.local != false && routing.decisionModel?.hasPrefix("local:") == true) else {
            return "Custom"
        }
        if !plan.provider.isNative { return "Remote Plan + Local Workers" }
        if routing.enabled { return "Local with Routing" }
        return OrchestrationPresets.LocalFamily.matching(plan, in: providers.nativeModelCatalog)?.title ?? "Local"
    }

    private func presetMenu(plan: ChatModelOption?, routing: WorkerRouting, namedProvider: AIProviderPreset?) -> some View {
        let models = providers.pickerModels
        let presets = OrchestrationPresets(plan: plan, workerID: orchestration.routing.defaultModel?.id,
                                           models: settings.workerModels(), catalog: providers.nativeModelCatalog,
                                           inventory: inventory)
        return FormRow("Preset") {
            Menu {
                ForEach(ProjectModelRecommendations.orchestrationProviders) { provider in
                    let choice = OrchestrationPresets.providerPlan(for: provider, current: plan, in: models)
                    Button(provider.name) {
                        guard let choice else { return }
                        if request.composerPlan != nil && choice.connectionID == nil {
                            // Cancelling setup must leave the open chat's draft roles intact.
                            settingUpPreset = true
                            setup = choice
                        } else {
                            request.applyProviderPreset()
                            selectPresetPlan(choice)
                        }
                    }
                    .disabled(choice == nil)
                }
                Divider()
                ForEach(OrchestrationPresets.LocalFamily.allCases, id: \.self) { family in
                    presetButton(family.title, presets.families[family])
                }
                presetButton("Local", presets.local)
                presetButton("Local with Routing", presets.routed)
                presetButton("Remote Plan + Local Workers", presets.hybrid)
                    .disabled(inventory == nil && inventoryError == nil)
                Divider()
                Button("Custom") {
                    orchestration.customPreset = true
                    modelsExpanded = true
                }
                let needsLocal = presets.routed == nil || presets.families.count < OrchestrationPresets.LocalFamily.allCases.count
                if needsLocal || presets.hybrid == nil {
                    Divider()
                    if needsLocal { Button("Local Models…") { openWindow(id: "local-models") } }
                    if presets.hybrid == nil { Button("Remote Models…") { openWindow(id: "remote-models") } }
                }
            } label: {
                if let namedProvider { Text(namedProvider.name) }
                else { Text(presetTitle(plan: plan, routing: routing)) }
            }
            .menuOrder(.fixed)
            .fixedSize()
        }
    }

    private func presetButton(_ title: LocalizedStringKey, _ preset: OrchestrationPresets.Selection?) -> some View {
        Button(title) {
            guard let preset else { return }
            request.apply(preset)
            selectPresetPlan(preset.plan)
        }
        .disabled(preset == nil)
    }

    private func selectPresetPlan(_ plan: ChatModelOption) {
        catalogWorker = nil
        catalogFast = nil
        manualID = ""
        provider = plan.displayProvider
        selectPlan(plan)
        modelsExpanded = true
        request.clearError()
    }

    private var details: some View {
        ChatProjectDetails(name: $request.draft.name) {
            FormRow("Directory") {
                ProjectDirectoryMenu(request: request) { choosingFolder = true }
            }
        }
    }

    private func loadModel() async {
        modelLoadError = nil
        if request.composerPlan != nil {
            modelLoaded = true
            return
        }
        do {
            var model = providers.defaultChatModel
            if !creating, let choice = try await state.workspace.projectModel(for: request.draft.id),
               let id = choice.connectionID, let name = choice.modelID {
                model = providers.models.first { $0.connectionID == id && $0.modelID == name }
                if model == nil {
                    unavailableModel = name
                    if let connection = providers.connections.first(where: { $0.id == id }) {
                        provider = ChatModelOption(connection: connection).displayProvider
                    }
                }
            }
            guard !Task.isCancelled else { return }
            if let model {
                provider = model.displayProvider
                let connected = chatChoices.filter { $0.connectionID == model.connectionID }
                let suggested = creating && orchestration.enabled
                    ? ProjectModelRecommendations.plan(for: provider, in: connected) : nil
                chatID = suggested?.id ?? model.id
                initialModelID = model.id
            }
            modelLoaded = true
        } catch {
            modelLoadError = "Could not load the project model: \(error.localizedDescription)"
        }
    }

    private func selectPlan(_ model: ChatModelOption) {
        if request.composerPlan != nil {
            request.composerPlan?.select(model)
            return
        }
        chatID = model.id
        modelEdited = true
        guard let connection = model.connectionID else { return }
        // Keep catalog edits scoped to the connection that finished setup.
        func target(_ choice: ChatModelOption) -> WorkerRouting.Target {
            .init(connectionId: connection, model: choice.modelID, local: model.provider.isNative)
        }
        if let catalogWorker {
            orchestration.routing.defaultModel = target(catalogWorker)
            let defaults = ProjectModelRecommendations.workers(for: model, in: settings.workerModels(), catalog: providers.modelCatalog)
            orchestration.routing.fast = defaults.fast.flatMap(WorkerRouting.Target.from)
        }
        if let catalogFast { orchestration.routing.fast = target(catalogFast) }
        catalogWorker = nil
        catalogFast = nil
    }

    private var providerPicker: some View {
        FormPicker("Provider", selection: Binding(get: { provider }, set: { value in
            guard value != provider else { return }
            provider = value
            modelEdited = true
            chatID = nil
            manualID = ""
            catalogWorker = nil
            catalogFast = nil
            if creating {
                // Keep local delegation when switching between remote planners.
                if orchestration.routing.allowRemotePlan == true && !value.provider.isNative { return }
                orchestration.routing.defaultModel = nil
                orchestration.routing.fast = nil
                orchestration.routing.decisionModel = nil
                if orchestration.routing.workerHandlesComplexTasks {
                    orchestration.routing.usePlanModel = nil
                    orchestration.routing.allowRemotePlan = nil
                    orchestration.routing.includeLocalChats = false
                }
            }
        })) {
            ForEach(AIProviderPreset.allCases.filter { $0.category == .llm }) { preset in
                Text(preset.provider.isNative ? "On This Mac" : preset.name).tag(preset)
            }
        }
    }

    @ViewBuilder private func composerRoles(_ plan: ProjectEditorRequest.ComposerPlan, proposal: WorkerRouting) -> some View {
        FormRow("Plan Model") {
            ChatModelPicker(
                providers: providers,
                runningLocalModelID: state.workspace.selectedChat?.runningLocalModelID,
                selectedModel: plan.model,
                selectedEffort: plan.effort,
                selectedSpeed: plan.speed,
                selectModel: { choice in
                    request.clearError()
                    if choice.provider == .fritz {
                        preparingPlan = choice
                    } else if choice.connectionID == nil {
                        setup = choice
                    } else {
                        selectPlan(choice)
                    }
                },
                selectEffort: { request.composerPlan?.effort = $0 },
                selectSpeed: { request.composerPlan?.speed = $0 },
                configureModels: { openWindow(id: "remote-models") },
                configureLocalModels: { openWindow(id: "local-models") },
                configureOrchestration: nil
            )
            .accessibilityLabel("Plan Model")
        }
        routingChoices(proposal, workers: settings.workerModels())
        decisionRow(proposal)
    }

    @ViewBuilder private func decisionRow(_ proposal: WorkerRouting) -> some View {
        if let inventory {
            decisionPicker(proposal, inventory: inventory)
        } else {
            FormRow("Decision Model") {
                if inventoryError != nil {
                    Text("Unavailable").foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small).accessibilityLabel("Loading Decision Models")
                }
            }
        }
    }

    @ViewBuilder private func modelRoles(_ choices: [ChatModelOption], model: ChatModelOption?,
                                         proposal: WorkerRouting) -> some View {
        let workers = settings.workerModels()
        let preview = model.flatMap { plan in
            plan.connectionID == nil && proposal.defaultModel == nil && !plan.provider.isNative && !choices.isEmpty
                ? ProjectModelRecommendations.workers(for: plan, in: choices, catalog: providers.modelCatalog) : nil
        }
        let worker = preview.map { catalogWorker ?? $0.worker } ?? workers.first { $0.id == proposal.defaultModel?.id }
        let fast = preview.flatMap { catalogFast ?? $0.fast } ?? workers.first { $0.id == proposal.fast?.id }
        modelsDisclosure([model, worker, fast].compactMap { $0 })
        if modelsExpanded {
            planPicker(choices, model: model, label: "Plan Model")
            if preview != nil {
                let catalog = choices.filter { $0.connectionID == nil }
                catalogPicker("Worker Model", choices: catalog, selected: worker) {
                    orchestration.customPreset = true
                    catalogWorker = $0
                }
                catalogPicker("Fast Model", choices: catalog, selected: fast ?? worker) {
                    orchestration.customPreset = true
                    catalogFast = $0
                }
            } else {
                routingChoices(proposal, workers: workers)
            }
            decisionRow(proposal)
        }
    }

    private func modelsDisclosure(_ roles: [ChatModelOption]) -> some View {
        let title = roles.isEmpty ? "Choose Model…" : ChatModelOption.orchestrationTitle(roles)
        return Button {
            modelsExpanded.toggle()
        } label: {
            HStack {
                Text("Models")
                Spacer()
                if !modelsExpanded { Text(title).lineLimit(1) }
                Image(systemName: modelsExpanded ? "chevron.down" : "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            // Match the full hit area of a FormsUI disclosure, including the row insets.
            .padding(.horizontal, 10)
            .frame(minHeight: 42)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -10)
        .padding(.vertical, -9)
        .accessibilityLabel("Models")
        .accessibilityValue(modelsExpanded ? Text("Expanded") : Text("Collapsed, \(title)"))
        .help(roles.map(\.displayName).joined(separator: " / "))
    }

    @ViewBuilder private func planPicker(_ choices: [ChatModelOption], model: ChatModelOption?,
                                         label: LocalizedStringKey) -> some View {
        if choices.isEmpty && !provider.provider.isNative {
            LabeledContent(label) {
                TextField("Model ID", text: $manualID)
                    .onChange(of: manualID) { modelEdited = true }
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
            }
        } else {
            catalogPicker(label, choices: choices, selected: model, select: selectPlan)
        }
    }

    private func catalogPicker(_ label: LocalizedStringKey, choices: [ChatModelOption],
                               selected: ChatModelOption?, select: @escaping (ChatModelOption) -> Void) -> some View {
        let installed = providers.installedLocalModelIDs
        return ModelPickerField(label, models: choices.map {
            ChatModelPickerPopover.item($0, installedLocalIDs: installed, includesConnectionName: orchestration.enabled)
        }, selectedModelID: selected?.id, selectedTitle: orchestration.enabled ? selected?.orchestrationName : nil,
           showsFilters: false, selectModel: select)
    }

    private func decisionPicker(_ proposal: WorkerRouting, inventory: DecisionModelInventory) -> some View {
        let selected = inventory.models.first { $0.id == proposal.decisionModel }
        let decision = ProviderStore.decisionCatalog.first { $0.modelID == selected?.modelId }
        let chat = request.composerPlan?.model?.provider ?? provider.provider
        let preferred = ProjectModelRecommendations.decision(for: proposal.workerHandlesComplexTasks ? .fritz : chat, hardware: .current)
        let suggested = ProviderStore.decisionCatalog.first { option in
            option.modelID == preferred && (!proposal.workerHandlesComplexTasks || option.provider.isNative)
                && !inventory.models.contains { $0.modelId == preferred }
        }
        let placeholder = !proposal.enabled ? "Off" : suggested.map { "Set Up \($0.orchestrationName)…" } ?? "Choose Model…"
        return ModelPickerField("Decision Model", models: inventory.pickerItems,
                                selectedModelID: proposal.decisionModel, selectedTitle: decision?.orchestrationName,
                                placeholder: proposal.decisionModel == nil ? placeholder : "Unavailable Model") { choice in
            switch choice {
            case .select(let id): orchestration.routing.decisionModel = id
            case .setup(let model): setup = model
            }
        }
    }

    @ViewBuilder private func routingChoices(_ proposal: WorkerRouting, workers: [ChatModelOption]) -> some View {
        let proposalPlanIsRemote = !(request.composerPlan?.model?.provider ?? provider.provider).isNative
        workerModelPicker("Worker Model", models: workers, selection: Binding(
            get: { proposal.defaultModel },
            set: { target in
                orchestration.routing.defaultModel = target
                orchestration.routing.allowRemotePlan = target?.local == true && proposalPlanIsRemote
                orchestration.routing.fast = proposal.fast
            }
        ), required: true)
        .disabled(workers.isEmpty)
        workerModelPicker("Fast Model", models: workers, selection: Binding(
            get: { proposal.fast },
            set: { target in
                orchestration.routing.defaultModel = proposal.defaultModel
                orchestration.routing.fast = target
            }
        ))
        .disabled(!proposal.enabled || workers.isEmpty)
    }

    @ViewBuilder private func actions(_ model: ChatModelOption?, proposal: OrchestrationSetup) -> some View {
        let changedModel = modelEdited && model?.id != initialModelID
        let needsSetup = model?.connectionID == nil
        let waiting = orchestration.enabled && !needsSetup && inventory == nil && inventoryError == nil
        if needsSetup {
            if !creating && !modelEdited {
                FritzButton("Save", isPrimary: model == nil) { save(nil, orchestration: proposal) }
                    .disabled(!canSave || !modelLoaded)
            }
            if model != nil || creating || modelEdited {
                FritzButton(provider.provider.isNative ? "Set Up Model…" : "Set Up Provider…", isPrimary: true) {
                    setup = model
                }
                .disabled(!modelLoaded || model == nil)
                .keyboardShortcut(.defaultAction)
            }
        } else {
            let choice = creating || changedModel ? model : nil
            FritzButton(creating ? "Create Project" : "Save", isPrimary: true) {
                save(choice, orchestration: proposal)
            }
            .disabled(!canSave || !modelLoaded || waiting)
            .keyboardShortcut(.defaultAction)
        }
    }

    private func loadDecisions() async {
        inventory = nil
        inventoryError = nil
        do {
            let result: DecisionModelInventory = try await providers.agent.request("decisions.models")
            try Task.checkCancellation()
            inventory = result
        } catch {
            if !Task.isCancelled { inventoryError = error.localizedDescription }
        }
    }

    private func save(_ model: ChatModelOption?, orchestration: OrchestrationSetup) {
        saving = true
        Task {
            defer { saving = false }
            do {
                if let saved = try await request.save(in: state.workspace, model: model, orchestration: orchestration) {
                    state.providers.record(saved)
                }
                state.projectEditor = nil
            } catch { request.report(error) }
        }
    }
}

@MainActor
struct OrchestrationControls {
    let settings: AppSettings
    @Binding var setup: OrchestrationSetup
    let plan: ChatModelOption?
    let inventory: DecisionModelInventory?
    let catalog: RemoteModelCatalog

    var toggle: some View {
        FormToggle("Enable Orchestration", isOn: $setup.enabled)
            .disabled(!setup.enabled && settings.orchestrationSkillIssue != nil)
    }

    // Preview and save the same roles. Keep partial choices without authorizing delegation.
    var proposal: OrchestrationSetup {
        guard setup.enabled else { return setup }
        let models = settings.workerModels()
        let routing = suggestedRoles(for: setup.routing, in: models)
        let ready = settings.error == nil && settings.orchestrationSkillIssue == nil && routing.parameters(for: plan) != nil
            && (!routing.enabled || inventory?.routingItems.contains(where: { $0.id == routing.decisionModel }) == true)
            && routing.available(in: models)
        return OrchestrationSetup(skill: true, workers: ready, routing: routing, customPreset: setup.customPreset)
    }

    func providerPreset(for routing: WorkerRouting, in models: [ChatModelOption]) -> AIProviderPreset? {
        guard setup.customPreset != true, let plan,
              ProjectModelRecommendations.orchestrationProviders.contains(plan.displayProvider),
              OrchestrationPresets.providerPlan(for: plan.displayProvider, current: plan, in: models)?.id == plan.id
        else { return nil }
        let defaults = suggestedRoles(for: WorkerRouting(), in: models)
        guard routing.defaultModel == defaults.defaultModel, routing.fast == defaults.fast,
              routing.decisionModel == defaults.decisionModel else { return nil }
        return plan.displayProvider
    }

    private func suggestedRoles(for initial: WorkerRouting, in models: [ChatModelOption]) -> WorkerRouting {
        var routing = initial
        // A fixed local preset deliberately omits the router, even if a remote one is available.
        let fixedLocal = routing.workerHandlesComplexTasks && routing.defaultModel?.local == true
            && !routing.enabled && routing.decisionModel == nil
        if !fixedLocal { routing.enableRouting(decision: settings.decisionModel) }
        if routing.enabled, routing.decisionModel == nil, let inventory {
            let preferred = ProjectModelRecommendations.decision(for: plan?.provider, hardware: .current)
            let ready = inventory.routingItems.filter { !routing.workerHandlesComplexTasks || $0.id.hasPrefix("local:") }
            let shared = plan?.connectionID.map { "remote:\($0.uuidString.lowercased())" }
            let preferredModels = ready.filter { $0.modelID == preferred }
            routing.decisionModel = ready.first { $0.id == shared }?.id
                ?? (preferredModels.count == 1 ? preferredModels.first?.id : nil)
                ?? (ready.count == 1 ? ready.first?.id : nil)
        }
        if let plan, plan.connectionID != nil, routing.defaultModel == nil {
            let roles = ProjectModelRecommendations.workers(for: plan, in: models, catalog: catalog)
            routing.defaultModel = .from(roles.worker)
            if routing.fast == nil { routing.fast = roles.fast.flatMap(WorkerRouting.Target.from) }
        }
        return routing
    }

    @ViewBuilder func summary(_ proposal: OrchestrationSetup) -> some View {
        let routing = proposal.routing
        if setup.routing.reasoning != nil {
            Text("Saving replaces the separate complex task model with the Plan Model.")
        }
        if proposal.workers {
            if routing.defaultModel?.local == true && plan?.provider.isNative == false {
                Text("The remote Plan Model receives your messages and worker reports and writes the final answer.")
            }
            if routing.enabled {
                Text("The Decision Model receives task excerpts. Workers may receive reports and data from enabled sources. Extra charges may apply.")
            } else {
                Text("All delegated tasks use the local Worker Model.")
            }
            Link("How orchestration works", destination: URL(string: "https://getfritz.app/architecture/#orchestration")!)
        } else if let plan, !routing.matchesPlan(plan) {
            Text("Choose the same local model for Plan and Worker, or apply Remote Plan + Local Workers.")
        } else if routing.enabled && plan?.provider.isNative == true && !routing.includeLocalChats {
            Text("Routing is off for local chats.")
        } else {
            Text("Planning only. Choose available models to route tasks.")
        }
    }
}

private struct OrchestrationAccess: View {
    @Binding var routing: WorkerRouting

    var body: some View {
        GroupedForm {
            if case .success(let skill) = ChatSkill.orchestration {
                Section {
                    FormDisclosure("Instructions") {
                        Text(verbatim: skill.instructions)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
            }
            accessSection
        }
    }

    private var accessSection: some View {
        Section {
            FormToggle("Include Local Chats", isOn: $routing.includeLocalChats)
            if routing.localOnlySources?.isEmpty == false {
                Button("Remove Local-Only Restrictions") { routing.localOnlySources = nil }
            }
        } header: {
            Text("Worker Access")
        } footer: {
            if let sources = routing.localOnlySources, !sources.isEmpty {
                let names = sources.sorted().map { $0 == "history" ? "Past Chats" : $0.capitalized }
                Text("This project requires local models for tasks using \(names.formatted()).")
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
private func workerModelPicker(_ label: LocalizedStringKey, models: [ChatModelOption],
                               selection: Binding<WorkerRouting.Target?>, required: Bool = false) -> some View {
    let duplicates = duplicateModelNames(in: models)
    let choices = models.compactMap { model -> ModelPickerItem<WorkerRouting.Target?>? in
        guard let target = WorkerRouting.Target.from(model) else { return nil }
        let name = if duplicates.contains(model.displayName), let connection = model.connectionName {
            "\(model.displayName) · \(connection)"
        } else { model.displayName }
        return .init(id: target.id, value: target, displayName: name, modelID: model.modelID,
                     provider: .init(model.provider), sourceName: model.connectionName)
    }
    return ModelPickerField(
        label, models: choices, selectedModelID: selection.wrappedValue?.id ?? "none",
        selectedTitle: models.first { $0.id == selection.wrappedValue?.id }?.orchestrationName,
        placeholder: selection.wrappedValue == nil ? "Choose Model…" : "Unavailable Model",
        defaultModel: required ? nil : .init(id: "none", value: nil, displayName: "Worker Model",
                                            modelID: "none", provider: .init(.fritz))
    ) { selection.wrappedValue = $0 }
}
