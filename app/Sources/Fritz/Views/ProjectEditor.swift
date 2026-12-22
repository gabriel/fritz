import FormsUI
import Fritz
import FritzUI
import SwiftUI
import UniformTypeIdentifiers

/// Prefer general-purpose, tool-capable models for everyday conversations.
/// Only offer a recommendation if this exact provider still lists it.
enum ProjectModelRecommendations {
    static func chat(for provider: AIProviderPreset, in models: [ChatModelOption]) -> ChatModelOption? {
        let id: String
        if let roles = roles(for: provider) {
            id = provider == .adapter(.openAI) ? roles.plan : roles.worker
        } else if provider == .amazonBedrockRuntime {
            id = provider.defaultModelID
        } else {
            return nil
        }
        return models.first { $0.displayProvider == provider && $0.modelID == id }
    }

    private static func roles(for provider: AIProviderPreset) -> (plan: String, worker: String, fast: String)? {
        switch provider {
        case .adapter(.openAI): ("gpt-6.3-astra", "gpt-6.2-sol", "gpt-6-luna")
        case .adapter(.anthropic): ("claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5")
        case .adapter(.openRouter): ("anthropic/claude-opus-5.5", "anthropic/claude-sonnet-5.5", "anthropic/claude-haiku-5.5")
        case .adapter(.gemini): ("gemini-4-carbon", "gemini-4-hydrogen", "gemini-3.8-flash")
        default: nil
        }
    }

    static func plan(for provider: AIProviderPreset, in models: [ChatModelOption]) -> ChatModelOption? {
        let id = roles(for: provider)?.plan
        return models.first { $0.displayProvider == provider && $0.modelID == id }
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
            let worker = choices.first { $0.modelID == roles.worker } ?? plan
            return (worker, choices.first { $0.modelID == roles.fast })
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

/// Build editable role selections from installed models and saved connections only.
@MainActor
struct OrchestrationPresets {
    struct Selection {
        let plan: ChatModelOption
        let worker: ChatModelOption
        var fast: ChatModelOption?
        var decision: String?
    }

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
        let worker = locals.first { $0.id == plan?.id } ?? locals.first { $0.id == workerID }
            ?? locals.max { (sizes[$0.modelID] ?? 0) < (sizes[$1.modelID] ?? 0) }
        let smallest = locals.min { (sizes[$0.modelID] ?? .max) < (sizes[$1.modelID] ?? .max) }
        let routers = inventory?.routingItems.filter { $0.id.hasPrefix("local:") } ?? []
        let decision = (routers.first { $0.modelID == "pplx-decider-flash-v1.2-q8_0" } ?? routers.first)?.id
        let remote = connected.filter { !$0.provider.isNative }
        let connection = remote.first { $0.connectionID == plan?.connectionID } ?? remote.first
        let planner = connection.map { selected in
            let choices = remote.filter { $0.connectionID == selected.connectionID }
            return ProjectModelRecommendations.plan(for: selected.displayProvider, in: choices)
                ?? choices.first { $0.id == plan?.id } ?? selected
        }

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
    var folderChoice: FolderChoice
    var error: String?
    private(set) var choosingModel = false
    // Respect an explicit choice to turn off task routing while editing the proposed roles.
    var usesFixedWorker = false

    init(newProjectWith settings: AppSettings, suggestedName: String = "") {
        creating = true
        draft = FritzProject(name: suggestedName)
        folderChoice = .suggested
        if settings.orchestrationSkillIssue != nil {
            draft.configuration.orchestration.enabled = false
        }
    }

    init(project: FritzProject) {
        creating = false
        draft = project
        let routing = project.configuration.orchestration.routing
        usesFixedWorker = routing.defaultModel != nil && !routing.enabled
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
        var routing = draft.configuration.orchestration.routing
        routing.defaultModel = .from(preset.worker)
        routing.fast = preset.fast.flatMap(WorkerRouting.Target.from)
        routing.reasoning = nil
        routing.usePlanModel = false
        routing.allowRemotePlan = !preset.plan.provider.isNative
        routing.enabled = preset.decision != nil
        routing.decisionModel = preset.decision
        routing.includeLocalChats = preset.plan.provider.isNative && routing.enabled
        usesFixedWorker = !routing.enabled
        draft.configuration.orchestration.routing = routing
    }

    func save(in workspace: WorkspaceStore, model: ChatModelOption? = nil,
              approvedRouting: WorkerRouting? = nil) async throws -> ChatModelOption? {
        var project = draft
        project.folder = selectedFolder
        if let approvedRouting {
            project.configuration.orchestration.routing = approvedRouting
            project.configuration.orchestration.workers = true
        }
        var selection = model
        if let composerPlan {
            guard let chat = workspace.selectedChat, chat.threadID == composerPlan.threadID else {
                throw AgentFailure(message: "The open chat changed. Reopen Orchestration Models.")
            }
            // Saving a different role must not promote a historical chat's Plan to the project default.
            selection = composerPlan.model?.id == chat.selectedModel?.id ? nil : composerPlan.model
        }
        try await workspace.saveProject(project, creatingFolder: folderChoice == .suggested, model: selection)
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
        if draft.name.isEmpty { draft.name = folder.lastPathComponent }
        error = nil
    }

    func continueToModel(among projects: [FritzProject]) {
        do {
            draft.name = try draft.validatedName(among: projects)
            error = nil
            choosingModel = true
        } catch { self.error = error.localizedDescription }
    }

    func back() {
        error = nil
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
            Button((folder.path as NSString).abbreviatingWithTildeInPath) { request.folderChoice = .existing }
        }
        Divider()
        Button("Choose Directory…", action: chooseDirectory)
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
    @State private var saving = false
    @State private var modelLoaded = false
    @State private var modelLoadError: String?
    @State private var modelEdited = false
    @State private var initialModelID: String?
    @State private var unavailableModel: String?
    @State private var showingAdvanced = false
    @State private var advancedSetup: ChatModelOption?
    @State private var modelsExpanded = false
    @State private var catalogWorker: ChatModelOption?
    @State private var catalogFast: ChatModelOption?
    @State private var provider: AIProviderPreset = .adapter(.openAI)
    @State private var chatID: String?
    @State private var manualID = ""
    @State private var setup: ChatModelOption?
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
                                             plan: model, inventory: inventory, catalog: providers.modelCatalog,
                                             usesFixedWorker: $request.usesFixedWorker)
        let proposal = controls.proposal
        let needsDecisions = (!creating || request.choosingModel) && orchestration.enabled
        Group {
            if creating {
                onboarding(choices, model: model, controls: controls, proposal: proposal)
            } else {
                FritzDialog(pickingRoles ? "Orchestration Models" : "Project Settings", separatesActions: true) {
                    GroupedForm {
                        if !pickingRoles { details }
                        modelSection(choices, model: model, controls: controls, proposal: proposal)
                    }
                    saveError
                } actions: {
                    if modelLoaded && orchestration.enabled {
                        advancedButton
                        Spacer(minLength: 0)
                    }
                    cancel
                    actions(model, controls: controls, proposal: proposal)
                }
                .interactiveDismissDisabled(saving)
                .padding(.top, 12)
                .frame(width: 540, height: pickingRoles ? 410 : (orchestration.enabled ? 660 : 460))
            }
        }
        .disabled(saving || preparingPlan != nil)
        .task(id: preparingPlan?.id) {
            guard let model = preparingPlan else { return }
            defer { preparingPlan = nil }
            do {
                let ready = try await providers.prepareLocalModel(model)
                try Task.checkCancellation()
                if let ready { selectPlan(ready) }
                else if showingAdvanced { advancedSetup = model }
                else { setup = model }
            } catch {
                if !Task.isCancelled { request.error = error.localizedDescription }
            }
        }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            do { request.chooseFolder(try result.get()) }
            catch { request.error = error.localizedDescription }
        }
        .task(id: providers.hasLoadedModels) {
            guard providers.hasLoadedModels, !modelLoaded else { return }
            await loadModel()
        }
        .sheet(isPresented: $showingAdvanced, onDismiss: { refresh = UUID() }) {
            FritzDialog("Advanced Orchestration", separatesActions: true) {
                ProjectOrchestrationView(settings: settings, policy: controls.advancedPolicy) {
                    if let plan = request.composerPlan {
                        composerRoles(plan, proposal: proposal, setup: $advancedSetup)
                    } else {
                        modelRoles(choices, model: model, proposal: proposal, advanced: true)
                    }
                } feedback: {
                    if preparingPlan != nil {
                        ProgressView("Setting Up Model")
                    } else if let error = request.error {
                        Text(error).foregroundStyle(.red)
                    } else if let inventoryError {
                        Text(inventoryError).foregroundStyle(.red)
                        FritzButton("Retry") { refresh = UUID() }
                    } else if !pickingRoles && needsDecisions && inventory == nil {
                        ProgressView("Loading Decision Models")
                    }
                }
            } actions: {
                FritzButton("Done", isPrimary: true) { showingAdvanced = false }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 12)
            .frame(width: 520, height: 540)
            .disabled(preparingPlan != nil)
            .sheet(item: $advancedSetup, onDismiss: { refresh = UUID() }, content: providerEditor)
        }
        .onChange(of: providers.modelDownloads.completedDownloads) { refresh = UUID() }
        .onChange(of: providers.connections) { refresh = UUID() }
        .task(id: needsDecisions ? refresh : nil) {
            guard needsDecisions else { return }
            await loadDecisions()
        }
        .sheet(item: $setup, onDismiss: { refresh = UUID() }, content: providerEditor)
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

    @ViewBuilder private var saveError: some View {
        if let error = request.error {
            Text(error).foregroundStyle(.red).padding(.horizontal, 24)
        }
    }

    private func onboarding(_ choices: [ChatModelOption], model: ChatModelOption?,
                            controls: OrchestrationControls, proposal: WorkerRouting) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                if request.choosingModel {
                    Image(systemName: orchestration.enabled ? OrchestrationButton.systemImage : "bubble.left.and.bubble.right.fill")
                        .font(.system(size: 52, weight: .medium))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    VStack(spacing: 8) {
                        Text(orchestration.enabled ? "Set Up Orchestration" : "Choose a Chat Model")
                            .font(.system(size: 26, weight: .bold))
                            .accessibilityAddTraits(.isHeader)
                        Text(request.draft.name).font(.title3).foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                } else {
                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable().scaledToFit().frame(width: 128, height: 128)
                        .accessibilityHidden(true)
                    Text(state.workspace.projects.isEmpty ? "Get Started" : "New Project")
                        .font(.system(size: 32, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                }

                GroupedForm {
                    if request.choosingModel {
                        modelSection(choices, model: model, controls: controls, proposal: proposal)
                    } else {
                        details
                    }
                }
                // Scroll the entire onboarding page together at small window heights.
                .fixedSize(horizontal: false, vertical: true)
                .scrollBounceBehavior(.basedOnSize)
                if request.choosingModel, modelLoaded, orchestration.enabled {
                    advancedButton
                }
                saveError

                HStack(spacing: 12) {
                    if request.choosingModel {
                        FritzIconButton("Back", systemImage: "arrow.left", action: request.back)
                        actions(model, controls: controls, proposal: proposal)
                    } else {
                        FritzButton(isPrimary: true) {
                            request.continueToModel(among: state.workspace.projects)
                        } label: {
                            HStack {
                                Text("Continue")
                                Image(systemName: "arrow.right").accessibilityHidden(true)
                            }
                            .fontWeight(.semibold)
                        }
                        .accessibilityLabel("Continue")
                        .disabled(!canSave)
                        .keyboardShortcut(.defaultAction)
                    }
                }
                .controlSize(.extraLarge)
                HStack(spacing: 8) {
                    if request.choosingModel, model?.connectionID == nil, providers.defaultChatModel == nil,
                       modelLoaded || providers.error != nil {
                        FritzButton("Create Without Model") { save(nil) }
                            .disabled(!canSave)
                    }
                    cancel
                }
            }
            .frame(maxWidth: 500)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .id(request.choosingModel)
    }

    private func modelSection(_ choices: [ChatModelOption], model: ChatModelOption?,
                              controls: OrchestrationControls, proposal: WorkerRouting) -> some View {
        Section {
            if request.composerPlan == nil { controls.toggle }
            if modelLoaded && orchestration.enabled {
                presetMenu(plan: model)
            }
            if let plan = request.composerPlan {
                composerRoles(plan, proposal: proposal, setup: $setup)
                    .disabled(!modelLoaded)
            } else if modelLoaded {
                modelChoices(choices, selected: model, proposal: proposal)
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
                    Text(inventoryError).foregroundStyle(.red)
                    FritzButton("Retry") { refresh = UUID() }
                } else if request.composerPlan == nil && model?.connectionID == nil {
                    Text("The Plan Model breaks your request into tasks.")
                } else if inventory != nil {
                    controls.summary(proposal)
                } else if request.composerPlan == nil {
                    ProgressView("Loading Decision Models")
                }
            } else if !provider.provider.isNative {
                Text("Your provider receives messages and shared context.")
            }
        }
    }

    private func presetTitle(plan: ChatModelOption?) -> LocalizedStringKey {
        let routing = orchestration.routing
        guard let plan, routing.matchesPlan(plan), routing.defaultModel?.local == true,
              routing.workerHandlesComplexTasks, !routing.enabled ||
                (routing.fast?.local != false && routing.decisionModel?.hasPrefix("local:") == true) else {
            return "Choose…"
        }
        if !plan.provider.isNative { return "Remote Plan + Local Workers" }
        return routing.enabled ? "Local with Routing" : "Local"
    }

    private func presetMenu(plan: ChatModelOption?) -> some View {
        let presets = OrchestrationPresets(plan: plan, workerID: orchestration.routing.defaultModel?.id,
                                           models: settings.workerModels(), catalog: providers.nativeModelCatalog,
                                           inventory: inventory)
        return FormRow("Preset") {
            Menu(presetTitle(plan: plan)) {
                presetButton("Local", presets.local)
                presetButton("Local with Routing", presets.routed)
                presetButton("Remote Plan + Local Workers", presets.hybrid)
                    .disabled(inventory == nil && inventoryError == nil)
                if presets.routed == nil || presets.hybrid == nil {
                    Divider()
                    if presets.routed == nil { Button("Local Models…") { openWindow(id: "local-models") } }
                    if presets.hybrid == nil { Button("Remote Models…") { openWindow(id: "remote-models") } }
                }
            }
            .menuOrder(.fixed)
            .fixedSize()
        }
    }

    private func presetButton(_ title: LocalizedStringKey, _ preset: OrchestrationPresets.Selection?) -> some View {
        Button(title) {
            guard let preset else { return }
            catalogWorker = nil
            catalogFast = nil
            provider = preset.plan.displayProvider
            selectPlan(preset.plan)
            request.apply(preset)
            modelsExpanded = true
            request.error = nil
        }
        .disabled(preset == nil)
    }

    private var details: some View {
        Section {
            FormRow("Name") {
                TextField("Name", text: $request.draft.name, prompt: Text("Project name"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
            }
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

    @ViewBuilder private func modelChoices(_ choices: [ChatModelOption], selected model: ChatModelOption?,
                                           proposal: WorkerRouting) -> some View {
        FormPicker("Provider", selection: Binding(get: { provider }, set: { value in
            guard value != provider else { return }
            provider = value
            modelEdited = true
            chatID = nil
            manualID = ""
            catalogWorker = nil
            catalogFast = nil
            if creating && !orchestration.workers {
                // Keep local delegation when switching between remote planners.
                if orchestration.routing.allowRemotePlan == true && !value.provider.isNative { return }
                orchestration.routing.defaultModel = nil
                orchestration.routing.fast = nil
                orchestration.routing.decisionModel = nil
                if orchestration.routing.workerHandlesComplexTasks {
                    orchestration.routing.usePlanModel = nil
                    orchestration.routing.allowRemotePlan = nil
                    orchestration.routing.includeLocalChats = false
                    request.usesFixedWorker = false
                }
            }
        })) {
            ForEach(AIProviderPreset.allCases.filter { $0.category == .llm }) { preset in
                Text(preset.provider.isNative ? "On This Mac" : preset.name).tag(preset)
            }
        }
        if orchestration.enabled {
            modelRoles(choices, model: model, proposal: proposal, advanced: false)
        } else {
            planPicker(choices, model: model, label: "Default Model")
        }
    }

    @ViewBuilder private func composerRoles(_ plan: ProjectEditorRequest.ComposerPlan, proposal: WorkerRouting,
                                             setup: Binding<ChatModelOption?>) -> some View {
        FormRow("Plan Model") {
            ChatModelPicker(
                providers: providers,
                runningLocalModelID: state.workspace.selectedChat?.runningLocalModelID,
                selectedModel: plan.model,
                selectedEffort: plan.effort,
                selectedSpeed: plan.speed,
                selectModel: { choice in
                    request.error = nil
                    if choice.provider == .fritz {
                        preparingPlan = choice
                    } else if choice.connectionID == nil {
                        setup.wrappedValue = choice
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
        if let inventory {
            decisionPicker(proposal, inventory: inventory, setup: setup)
                .disabled(!proposal.enabled)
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
                                         proposal: WorkerRouting, advanced: Bool) -> some View {
        let workers = settings.workerModels()
        let preview = model.flatMap { plan in
            plan.connectionID == nil && proposal.defaultModel == nil && !plan.provider.isNative && !choices.isEmpty
                ? ProjectModelRecommendations.workers(for: plan, in: choices, catalog: providers.modelCatalog) : nil
        }
        let worker = preview.map { catalogWorker ?? $0.worker } ?? workers.first { $0.id == proposal.defaultModel?.id }
        let fast = preview.flatMap { catalogFast ?? $0.fast } ?? workers.first { $0.id == proposal.fast?.id }
        if !advanced {
            modelsDisclosure([model, worker, proposal.enabled ? fast : nil].compactMap { $0 })
        }
        if advanced || modelsExpanded {
            planPicker(choices, model: model, label: "Plan Model")
            if preview != nil {
                let catalog = choices.filter { $0.connectionID == nil }
                catalogPicker("Worker Model", choices: catalog, selected: worker) { catalogWorker = $0 }
                if proposal.enabled {
                    catalogPicker("Fast Model", choices: catalog, selected: fast ?? worker) { catalogFast = $0 }
                }
            } else if model?.connectionID != nil || proposal.defaultModel != nil {
                routingChoices(proposal, workers: workers)
            }
            if proposal.enabled, let inventory {
                decisionPicker(proposal, inventory: inventory, setup: advanced ? $advancedSetup : $setup)
            }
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

    private func decisionPicker(_ proposal: WorkerRouting, inventory: DecisionModelInventory,
                                setup: Binding<ChatModelOption?>) -> some View {
        let selected = inventory.models.first { $0.id == proposal.decisionModel }
        let decision = ProviderStore.decisionCatalog.first { $0.modelID == selected?.modelId }
        let chat = request.composerPlan?.model?.provider ?? provider.provider
        let preferred = ProjectModelRecommendations.decision(for: proposal.workerHandlesComplexTasks ? .fritz : chat, hardware: .current)
        let suggested = ProviderStore.decisionCatalog.first { option in
            option.modelID == preferred && (!proposal.workerHandlesComplexTasks || option.provider.isNative)
                && !inventory.models.contains { $0.modelId == preferred }
        }
        let placeholder = suggested.map { "Set Up \($0.orchestrationName)…" } ?? "Choose Model…"
        return ModelPickerField("Decision Model", models: inventory.pickerItems,
                                selectedModelID: proposal.decisionModel, selectedTitle: decision?.orchestrationName,
                                placeholder: proposal.decisionModel == nil ? placeholder : "Unavailable Model") { choice in
            switch choice {
            case .select(let id): orchestration.routing.decisionModel = id
            case .setup(let model): setup.wrappedValue = model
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
        ), required: true, emptyTitle: nil, compact: true)
        .disabled(workers.isEmpty)
        if proposal.enabled || request.composerPlan != nil {
            workerModelPicker("Fast Model", models: workers, selection: Binding(
                get: { proposal.fast },
                set: { target in
                    orchestration.routing.defaultModel = proposal.defaultModel
                    orchestration.routing.fast = target
                }
            ), compact: true, allowsLocal: true)
            .disabled(!proposal.enabled || workers.isEmpty)
        }
    }

    @ViewBuilder private func actions(_ model: ChatModelOption?, controls: OrchestrationControls,
                                      proposal: WorkerRouting) -> some View {
        let offerRouting = orchestration.enabled && !orchestration.workers && controls.ready(proposal)
        let changedModel = modelEdited && model?.id != initialModelID
        let needsSetup = model?.connectionID == nil
        let waiting = orchestration.enabled && !needsSetup && inventory == nil && inventoryError == nil
        if needsSetup {
            if !creating && !modelEdited {
                FritzButton("Save", isPrimary: model == nil) { save(nil) }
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
            if offerRouting {
                FritzButton("Set Up Orchestration", isPrimary: creating) {
                    save(choice, approvedRouting: proposal)
                }
                .disabled(!canSave || !modelLoaded)
                .keyboardShortcut(creating ? .defaultAction : nil)
            }
            if !offerRouting || !creating {
                FritzButton(creating ? "Create Project" : "Save", isPrimary: true) { save(choice) }
                    .disabled(!canSave || !modelLoaded || waiting)
                    .keyboardShortcut(.defaultAction)
            }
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

    private func save(_ model: ChatModelOption?, approvedRouting: WorkerRouting? = nil) {
        saving = true
        Task {
            defer { saving = false }
            do {
                if let saved = try await request.save(in: state.workspace, model: model, approvedRouting: approvedRouting) {
                    state.providers.record(saved)
                }
                state.projectEditor = nil
            } catch { request.error = error.localizedDescription }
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
    @Binding var usesFixedWorker: Bool

    // Opening Advanced previews the same roles without pinning suggestions to the project.
    var advancedPolicy: Binding<OrchestrationSetup> {
        Binding(get: {
            var policy = setup
            policy.routing = proposal
            return policy
        }, set: { value in
            if value.routing.enabled != proposal.enabled { usesFixedWorker = !value.routing.enabled }
            var policy = value
            if !policy.routing.configured { policy.workers = false }
            setup = policy
        })
    }

    var toggle: some View {
        FormToggle("Enable Orchestration", isOn: $setup.enabled)
            .disabled(!setup.enabled && settings.orchestrationSkillIssue != nil)
    }

    /// Show the exact proposal before granting worker access. Never replace a saved target.
    var proposal: WorkerRouting {
        var routing = setup.routing
        guard setup.enabled, !setup.workers else { return routing }
        if !usesFixedWorker { routing.enableRouting(decision: settings.decisionModel) }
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
            let roles = ProjectModelRecommendations.workers(for: plan, in: settings.workerModels(), catalog: catalog)
            routing.defaultModel = .from(roles.worker)
            if routing.fast == nil { routing.fast = roles.fast.flatMap(WorkerRouting.Target.from) }
        }
        return routing
    }

    func ready(_ routing: WorkerRouting) -> Bool {
        guard routing.parameters(for: plan) != nil else { return false }
        if routing.enabled && inventory?.routingItems.contains(where: { $0.id == routing.decisionModel }) != true {
            return false
        }
        return routing.available(in: settings.workerModels())
    }

    @ViewBuilder func summary(_ routing: WorkerRouting) -> some View {
        if routing.configured && !routing.available(in: settings.workerModels()) {
            Text("Choose available models to enable workers.")
        } else if let plan, !routing.matchesPlan(plan) {
            Text("Choose the same local model for Plan and Worker, or apply Remote Plan + Local Workers.")
        } else if routing.enabled && plan?.provider.isNative == true && !routing.includeLocalChats {
            Text("Routing is off for local chats.")
        } else if routing.defaultModel?.local == true && plan?.provider.isNative == false {
            Text("The remote Plan Model receives your messages and worker reports and writes the final answer.")
        } else if !routing.enabled {
            Text("Workers use one fixed model.")
        } else if !ready(routing) {
            Text("Planning works without worker routing.")
        } else {
            Link("How orchestration works", destination: URL(string: "https://getfritz.app/architecture/#orchestration")!)
        }
    }
}

private struct ProjectOrchestrationView<Roles: View, Feedback: View>: View {
    let settings: AppSettings
    @Binding var policy: OrchestrationSetup
    @ViewBuilder let modelRoles: () -> Roles
    @ViewBuilder let feedback: () -> Feedback

    private var canEnableWorkers: Bool { policy.routing.available(in: settings.workerModels()) }

    var body: some View {
        GroupedForm {
            orchestrationSkillSection
            workerSections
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
    @ViewBuilder private var workerSections: some View {
        let models = settings.workerModels()
        Section {
            modelRoles()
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
            feedback()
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
                Text(policy.routing.allowRemotePlan == true
                     ? "Remote Plan Models receive local worker reports."
                     : "Local workers require the same local Plan Model.")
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
private func workerModelPicker(_ label: LocalizedStringKey, models: [ChatModelOption],
                       selection: Binding<WorkerRouting.Target?>, required: Bool = false,
                       emptyTitle: String? = "Worker Model", compact: Bool = false,
                       allowsLocal: Bool = false) -> some View {
    let eligible = required || allowsLocal ? models : models.filter { !$0.provider.isNative }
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
        selectedTitle: compact ? eligible.first { $0.id == selection.wrappedValue?.id }?.orchestrationName : nil,
        placeholder: selection.wrappedValue == nil ? "Choose Model…" : "Unavailable Model",
        defaultModel: emptyTitle.map {
            .init(id: "none", value: nil, displayName: required ? "None" : $0,
                  modelID: "none", provider: .init(.fritz))
        }
    ) { selection.wrappedValue = $0 }
}
