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
        switch provider {
        case .adapter(.openAI): id = "gpt-6.3-astra"
        case .adapter(.anthropic): id = "claude-sonnet-5-5"
        case .adapter(.gemini): id = "gemini-4-hydrogen"
        case .adapter(.openRouter): id = "anthropic/claude-sonnet-5.5"
        case .amazonBedrockRuntime: id = provider.defaultModelID
        default: return nil
        }
        return models.first { $0.displayProvider == provider && $0.modelID == id }
    }

    static func decision(for chat: AIProviderKind?, hardware: LocalModelHardware) -> String {
        if chat == .openAI { return AIProviderKind.openAIDecisions.decisionModelID }
        if hardware.appleSilicon, let local = NativeModelDescriptor.decisionCatalog.first(where: {
            $0.id == "pplx-decider-flash-v1.2-q8_0" && hardware.canRun($0)
        }) { return local.id }
        return AIProviderKind.jev.decisionModelID
    }
}

extension WorkerRouting {
    /// Propose workers only from the selected chat connection.
    @MainActor mutating func suggestModels(plan: ChatModelOption, models: [ChatModelOption], catalog: RemoteModelCatalog) {
        guard let connection = plan.connectionID else { return }
        let choices = models.filter {
            $0.connectionID == connection && $0.category == .llm && $0.status != .deprecated && $0.status != .retired
        }
        if plan.displayProvider == .adapter(.openAI) {
            let worker = choices.first { $0.modelID == "gpt-6.2-sol" } ?? plan
            defaultModel = Target.from(worker)
            // Fast uses chat Luna. The router uses the separate OpenAI Decisions inventory.
            if fast == nil, let luna = choices.first(where: { $0.modelID == "gpt-6-luna" }) {
                fast = Target.from(luna)
            }
            return
        }
        let worker = ProjectModelRecommendations.chat(for: plan.displayProvider, in: choices) ?? plan
        defaultModel = Target.from(worker)
        guard !plan.provider.isNative else { return }
        let priced = choices.compactMap { model -> (model: ChatModelOption, rate: Double)? in
            guard model.capabilities.isRecommendedInChatPicker,
                  catalog.metadata(provider: model.provider, modelID: model.modelID)?["tool_call"] == .bool(true),
                  let price = catalog.pricing(provider: model.provider, modelID: model.modelID) else { return nil }
            return (model, price.input + price.output)
        }
        guard let cheapest = priced.min(by: { ($0.rate, $0.model.modelID) < ($1.rate, $1.model.modelID) }) else { return }
        if fast == nil { fast = Target.from(cheapest.model) }
        if plan.displayProvider == .adapter(.gemini),
           let candidate = priced.first(where: { $0.model.modelID == "gemini-3.8-flash" }),
           let top = priced.first(where: { $0.model.id == plan.id }),
           cheapest.rate < candidate.rate, candidate.rate < top.rate {
            defaultModel = Target.from(candidate.model)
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

    init(project: FritzProject? = nil, suggestedName: String = "") {
        creating = project == nil
        draft = project ?? FritzProject(name: suggestedName)
        folderChoice = project == nil ? .suggested : (project?.folder == nil ? .none : .existing)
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

struct ProjectEditor: View {
    let state: FritzState
    @Bindable var request: ProjectEditorRequest
    private var creating: Bool { request.creating }
    private var providers: ProviderStore { state.providers }
    private var settings: AppSettings { state.settings }

    @State private var choosingFolder = false
    @State private var saving = false
    @State private var modelLoaded = false
    @State private var modelLoadError: String?
    @State private var modelEdited = false
    @State private var initialModelID: String?
    @State private var unavailableModel: String?
    @State private var showingAdvanced = false
    @State private var provider: AIProviderPreset = .adapter(.openAI)
    @State private var chatID: String?
    @State private var manualID = ""
    @State private var setup: ChatModelOption?
    @State private var inventory: DecisionModelInventory?
    @State private var inventoryError: String?
    @State private var refresh = UUID()

    private var canSave: Bool {
        !request.draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && state.workspace.canSwitchChat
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
        return ProjectModelRecommendations.chat(for: provider, in: choices)
            ?? choices.first { $0.connectionID != nil }
    }

    var body: some View {
        let choices = chatChoices
        let model = selected(in: choices)
        let controls = OrchestrationControls(settings: settings, setup: $request.draft.configuration.orchestration,
                                             plan: model, inventory: inventory, catalog: providers.modelCatalog)
        let proposal = controls.proposal
        Group {
            if creating {
                onboarding(choices, model: model, controls: controls, proposal: proposal)
            } else {
                FritzDialog("Project Settings", separatesActions: true) {
                    GroupedForm {
                        details
                        modelSection(choices, model: model, controls: controls, proposal: proposal)
                    }
                    saveError
                } actions: {
                    cancel
                    actions(model, controls: controls, proposal: proposal)
                }
                .interactiveDismissDisabled(saving)
                .padding(.top, 12)
                .frame(width: 540, height: orchestration.enabled ? 620 : 460)
            }
        }
        .disabled(saving)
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
                ProjectOrchestrationView(state: state, plan: model,
                    policy: Binding(get: { orchestration }, set: { value in
                        orchestration = value
                        if !value.routing.configured { orchestration.workers = false }
                    }))
            } actions: {
                Button("Done") { showingAdvanced = false }.keyboardShortcut(.defaultAction)
            }
            .padding(.top, 12)
            .frame(width: 520, height: 540)
        }
        .onChange(of: providers.modelDownloads.completedDownloads) { refresh = UUID() }
        .onChange(of: providers.connections) { refresh = UUID() }
        .task(id: orchestration.enabled && model?.connectionID != nil ? refresh : nil) {
            guard orchestration.enabled, model?.connectionID != nil else { return }
            await loadDecisions()
        }
        .sheet(item: $setup, onDismiss: { refresh = UUID() }) { selection in
            let decision = Binding<String>(
                get: { orchestration.routing.decisionModel ?? "" },
                set: { orchestration.routing.decisionModel = $0 }
            )
            ModelsProviderEditor(store: providers, localModels: state.localModels,
                                 existing: providers.setupConnection(for: selection), initialModel: selection,
                                 decisionSelection: selection.category == .decision ? decision : nil) { connection in
                guard selection.category == .llm, connection.category == .llm else { return }
                let saved = ChatModelOption(connection: connection)
                provider = saved.displayProvider
                chatID = saved.id
                modelEdited = true
            }
        }
    }

    private var cancel: some View {
        Button("Cancel") { state.projectEditor = nil }.keyboardShortcut(.cancelAction)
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
                    Text(state.workspace.projects.isEmpty ? "Get Started with Fritz" : "New Project")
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
                if request.choosingModel, modelLoaded, let suggestion = ProjectModelRecommendations.chat(for: provider, in: choices) {
                    if suggestion.modelID == model?.modelID {
                        Label("Recommended for everyday chat and tools", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.tint)
                    } else {
                        Button("Use recommended model · \(suggestion.displayName)") {
                            chatID = suggestion.id
                            modelEdited = true
                        }
                        .buttonStyle(FritzButtonStyle(.link))
                    }
                }
                saveError

                HStack(spacing: 12) {
                    if request.choosingModel {
                        Button("Back", systemImage: "arrow.left") {
                            request.back()
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(FritzButtonStyle(.floating, size: .extraLarge, shape: .circle))
                        actions(model, controls: controls, proposal: proposal)
                    } else {
                        Button {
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
                .buttonStyle(FritzButtonStyle(.floatingPrimary, size: .extraLarge))
                HStack(spacing: 20) {
                    if request.choosingModel, model?.connectionID == nil, providers.defaultChatModel == nil,
                       modelLoaded || providers.error != nil {
                        Button("Create Without Model") { save(nil) }.disabled(!canSave)
                    }
                    cancel
                }
                .buttonStyle(FritzButtonStyle(.link))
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
            controls.toggle
            if modelLoaded {
                modelChoices(choices, selected: model)
                if orchestration.enabled {
                    OrchestrationControls.optimization($request.draft.configuration.orchestration.routing.optimization)
                    if model?.connectionID != nil {
                        routingChoices(proposal)
                    }
                    Button("Advanced…") { showingAdvanced = true }
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                if let unavailableModel, !modelEdited {
                    Text("Unavailable model: \(unavailableModel)").foregroundStyle(.red)
                }
                if !modelLoaded {
                    if let modelLoadError {
                        Text(modelLoadError).foregroundStyle(.red)
                        Button("Retry") { Task { await loadModel() } }
                    } else if let error = providers.error {
                        Text(error).foregroundStyle(.red)
                        Button("Retry") { Task { await providers.refresh() } }
                    } else {
                        ProgressView("Loading Providers")
                    }
                } else if orchestration.enabled {
                    Text(OrchestrationControls.summary)
                    if model?.connectionID != nil {
                        if let inventoryError {
                            Text(inventoryError).foregroundStyle(.red)
                            Button("Retry") { refresh = UUID() }
                        } else if inventory == nil {
                            ProgressView("Loading Decision Models")
                        } else {
                            controls.feedback(proposal)
                        }
                    }
                }
                if providers.hasLoadedModels && !provider.provider.isNative {
                    Text("Your provider receives your messages and shared context. Fritz stores keys in Keychain.")
                }
            }
        }
    }

    private var details: some View {
        Section {
            FormRow("Name") {
                TextField("Name", text: $request.draft.name, prompt: Text("Project name"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
            }
            FormRow("Project Folder") { folderMenu }
        } footer: {
            if request.selectedFolder != nil {
                Text("Chats in this project have read-only access. Folder instructions and requested files can reach the model.")
            }
        }
    }

    private var folderMenu: some View {
        let path = request.selectedFolder?.path
        let title = path.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "No Folder"
        return Menu {
            Picker("Project Folder", selection: $request.folderChoice) {
                Text("No Folder").tag(ProjectEditorRequest.FolderChoice.none)
                Text("Default Folder").tag(ProjectEditorRequest.FolderChoice.suggested)
                if let folder = request.draft.folder {
                    Text((folder.path as NSString).abbreviatingWithTildeInPath)
                        .tag(ProjectEditorRequest.FolderChoice.existing)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("Choose Folder…") { choosingFolder = true }
        } label: {
            Text(title).lineLimit(1).truncationMode(.middle)
        }
        .menuStyle(.borderlessButton)
        .frame(maxWidth: 300, alignment: .trailing)
        .help(path ?? title)
        .accessibilityLabel("Project Folder")
        .accessibilityValue(path ?? title)
    }

    private func loadModel() async {
        modelLoadError = nil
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
                chatID = model.id
                initialModelID = model.id
            }
            modelLoaded = true
        } catch {
            modelLoadError = "Could not load the project model: \(error.localizedDescription)"
        }
    }

    @ViewBuilder private func modelChoices(_ choices: [ChatModelOption], selected model: ChatModelOption?) -> some View {
        FormPicker("Provider", selection: Binding(get: { provider }, set: { value in
            provider = value
            modelEdited = true
            chatID = nil
            manualID = ""
        })) {
            ForEach(AIProviderPreset.allCases.filter { $0.category == .llm }) { preset in
                Text(preset.provider.isNative ? "On This Mac" : preset.name).tag(preset)
            }
        }
        let label: LocalizedStringKey = orchestration.enabled ? "Plan Model" : "Default Model"
        if choices.isEmpty && !provider.provider.isNative {
            LabeledContent(label) {
                TextField("Model ID", text: $manualID)
                    .onChange(of: manualID) { modelEdited = true }
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
            }
        } else {
            let installed = providers.installedLocalModelIDs
            ModelPickerField(label, models: choices.map {
                ChatModelPickerPopover.item($0, installedLocalIDs: installed)
            }, selectedModelID: model?.id, showsFilters: false) { choice in
                chatID = choice.id
                modelEdited = true
            }
        }
    }

    @ViewBuilder private func routingChoices(_ proposal: WorkerRouting) -> some View {
        if proposal.enabled, let inventory {
            ModelPickerField("Decision Model", models: inventory.pickerItems,
                             selectedModelID: proposal.decisionModel,
                             placeholder: proposal.decisionModel == nil ? "Choose Model…" : "Unavailable Model") { choice in
                switch choice {
                case .select(let id): orchestration.routing.decisionModel = id
                case .setup(let model): setup = model
                }
            }
        }
        let choices = settings.workerModels()
        workerModelPicker("Worker Model", models: choices, selection: Binding(
            get: { proposal.defaultModel },
            set: { target in
                orchestration.routing.defaultModel = target
                orchestration.routing.fast = proposal.fast
            }
        ), required: true, emptyTitle: nil)
        if proposal.enabled {
            workerModelPicker("Fast Model", models: choices, selection: Binding(
                get: { proposal.fast },
                set: { target in
                    orchestration.routing.defaultModel = proposal.defaultModel
                    orchestration.routing.fast = target
                }
            ))
            if let reasoning = proposal.reasoning {
                LabeledContent("Complex Tasks", value: choices.first { $0.id == reasoning.id }?.displayName ?? "Unavailable")
            }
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
                Button("Save") { save(nil) }.disabled(!canSave || !modelLoaded)
            }
            if model != nil || creating || modelEdited {
                Button(provider.provider.isNative ? "Set Up Model…" : "Set Up Provider…") { setup = model }
                    .disabled(!modelLoaded || model == nil)
                    .keyboardShortcut(.defaultAction)
            }
        } else {
            let choice = creating || changedModel ? model : nil
            if offerRouting {
                Button(creating ? "Enable Routing & Create" : "Enable Routing & Save") {
                    save(choice, approvedRouting: proposal)
                }
                .disabled(!canSave || !modelLoaded)
                .keyboardShortcut(creating ? .defaultAction : nil)
            }
            if !offerRouting || !creating {
                Button(creating ? "Create Project" : "Save") { save(choice) }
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
        var project = request.draft
        let createFolder = request.folderChoice == .suggested
        project.folder = request.selectedFolder
        if let approvedRouting {
            project.configuration.orchestration.routing = approvedRouting
            project.configuration.orchestration.workers = true
        }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await state.workspace.saveProject(project, creatingFolder: createFolder, model: model)
                if let model { state.providers.record(model) }
                state.projectEditor = nil
            } catch { request.error = error.localizedDescription }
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

    static func optimization(_ selection: Binding<WorkerRouting.Optimization>) -> some View {
        FormPicker("Optimization", selection: selection) {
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

private struct ProjectOrchestrationView: View {
    let state: FritzState
    let plan: ChatModelOption?
    @Binding var policy: OrchestrationSetup
    @State private var setup: ChatModelOption?

    private var settings: AppSettings { state.settings }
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
            OrchestrationControls.optimization($policy.routing.optimization)
            LabeledContent("Plan Model", value: plan?.displayName ?? "Chat Model")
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
            Text("Plan is this chat’s model. It plans, handles complex tasks and writes the reply. Worker handles general tasks and Fast handles routine work.")
        }
        DecisionModelField(state: state, selection: Binding(
            get: { policy.routing.decisionModel ?? "" },
            set: { policy.routing.decisionModel = $0 }
        ), setup: $setup, routing: true)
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
private func workerModelPicker(_ label: LocalizedStringKey, models: [ChatModelOption],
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
