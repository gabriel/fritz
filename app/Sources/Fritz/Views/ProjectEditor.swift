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

struct ProjectEditor: View {
    let state: FritzState
    let creating: Bool
    private var providers: ProviderStore { state.providers }
    private var settings: AppSettings { state.settings }

    @State private var draft: FritzProject
    @State private var usesFolder: Bool
    @State private var choosingFolder = false
    @State private var saving = false
    @State private var error: String?
    @State private var modelLoaded = false
    @State private var modelLoadError: String?
    @State private var modelEdited = false
    @State private var initialModelID: String?
    @State private var unavailableModel: String?
    @State private var showingAdvanced = false
    @State private var advancedSetup: DecisionSetup?
    @Environment(\.dismiss) private var dismiss
    @State private var provider: AIProviderPreset = .adapter(.openAI)
    @State private var chatID: String?
    @State private var manualID = ""
    @State private var setup: ChatModelOption?
    @State private var inventory: DecisionModelInventory?
    @State private var inventoryError: String?
    @State private var refresh = UUID()
    @State private var policy: OrchestrationSetup?

    init(state: FritzState, request: ProjectEditorRequest) {
        self.state = state
        creating = request.project == nil
        _draft = State(initialValue: request.project ?? FritzProject(name: request.suggestedName))
        _usesFolder = State(initialValue: creating || request.project?.folder != nil)
        _policy = State(initialValue: request.project?.configuration.orchestration)
    }

    private var canSave: Bool {
        !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && state.workspace.canSwitchChat
    }

    private var orchestration: OrchestrationSetup {
        get { policy ?? settings.orchestrationSetup }
        nonmutating set { policy = newValue }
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
        let controls = OrchestrationControls(settings: settings, setup: Binding(
            get: { orchestration }, set: { orchestration = $0 }
        ), plan: model, inventory: inventory, catalog: providers.modelCatalog)
        let proposal = controls.proposal
        FritzDialog(creating ? "New Project" : "Project Settings", separatesActions: true) {
            GroupedForm {
                details
                Section {
                    controls.toggle
                    if modelLoaded {
                        modelChoices(choices, selected: model)
                        if orchestration.enabled {
                            controls.optimization
                            if model?.connectionID != nil {
                                routingChoices(proposal)
                            }
                            HStack {
                                Button("Advanced…") { showingAdvanced = true }
                                Spacer()
                                if policy != nil {
                                    Button("Use App Defaults") { policy = nil }
                                }
                            }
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
            if let error {
                Text(error).foregroundStyle(.red).padding(.horizontal, 24)
            }
        } actions: {
            actions(model, controls: controls, proposal: proposal)
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .padding(.top, 12)
        .frame(width: 540, height: orchestration.enabled ? 620 : 460)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            do {
                let folder = try result.get()
                draft.folder = folder
                if draft.name.isEmpty { draft.name = folder.lastPathComponent }
                error = nil
            } catch { self.error = error.localizedDescription }
        }
        .task(id: providers.hasLoadedModels) {
            guard providers.hasLoadedModels, !modelLoaded else { return }
            await loadModel()
        }
        .sheet(isPresented: $showingAdvanced, onDismiss: { refresh = UUID() }) {
            FritzDialog("Advanced Orchestration", separatesActions: true) {
                FritzOrchestrationSettingsView(state: state, setup: $advancedSetup, projectPlan: model,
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

    private var details: some View {
        Section {
            FormRow("Name") {
                TextField("Name", text: $draft.name, prompt: Text("Project name"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
            }
            FormToggle("Project Folder", isOn: $usesFolder)
            if usesFolder {
                let path = (draft.folder ?? FritzProject.defaultFolder(name: draft.name)).path
                HStack {
                    Text((path as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle).help(path)
                    Spacer()
                    if draft.folder != nil {
                        Button("Use Default") { draft.folder = nil }
                    }
                    Button("Choose…") { choosingFolder = true }
                }
            }
        } footer: {
            if usesFolder {
                Text("Chats in this project have read-only access. Folder instructions and requested files can reach the model.")
            }
        }
    }

    private func loadModel() async {
        modelLoadError = nil
        do {
            var model = providers.defaultChatModel
            if !creating, let choice = try await state.workspace.projectModel(for: draft.id),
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
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        if needsSetup {
            if creating, providers.defaultChatModel == nil && (modelLoaded || providers.error != nil) {
                Button("Create Without Model") { save(nil, policy) }.disabled(!canSave)
            }
            if !creating && !modelEdited {
                Button("Save") { save(nil, policy) }.disabled(!canSave || !modelLoaded)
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
                    var approved = orchestration
                    approved.routing = proposal
                    approved.workers = true
                    save(choice, approved)
                }
                .disabled(!canSave || !modelLoaded)
                .keyboardShortcut(creating ? .defaultAction : nil)
            }
            if !offerRouting || !creating {
                Button(creating ? "Create Project" : "Save") { save(choice, policy) }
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

    private func save(_ model: ChatModelOption?, _ override: OrchestrationSetup?) {
        var project = draft
        let createFolder = usesFolder && draft.folder == nil
        project.folder = usesFolder ? draft.folder ?? FritzProject.defaultFolder(name: draft.name) : nil
        project.configuration.orchestration = override
        saving = true
        Task {
            defer { saving = false }
            do {
                try await state.workspace.saveProject(project, creatingFolder: createFolder, model: model)
                if let model { state.providers.record(model) }
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
