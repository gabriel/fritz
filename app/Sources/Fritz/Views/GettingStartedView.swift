import FormsUI
import Fritz
import FritzUI
import SwiftUI

/// Prefer general-purpose, tool-capable models for everyday conversations.
/// Only offer a recommendation if this exact provider still lists it.
enum GettingStartedRecommendations {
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
        let worker = GettingStartedRecommendations.chat(for: plan.displayProvider, in: choices) ?? plan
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

struct GettingStartedView: View {
    let chat: ChatStore
    let providers: ProviderStore
    let localModels: LocalModelRuntimeStore
    let settings: AppSettings
    let finish: () -> Void

    @State private var provider: AIProviderPreset
    @State private var chatID: String?
    @State private var manualID = ""
    @State private var setup: ChatModelOption?
    @State private var inventory: DecisionModelInventory?
    @State private var inventoryError: String?
    @State private var refresh = UUID()
    @State private var orchestration: OrchestrationSetup
    @State private var saveTask: Task<Void, Never>?
    @State private var saveError: String?

    init(chat: ChatStore, providers: ProviderStore, localModels: LocalModelRuntimeStore,
         settings: AppSettings, finish: @escaping () -> Void) {
        self.chat = chat
        self.providers = providers
        self.localModels = localModels
        self.settings = settings
        self.finish = finish
        let model = providers.defaultChatModel ?? chat.selectedModel
        _provider = State(initialValue: model?.displayProvider ?? .adapter(.openAI))
        _chatID = State(initialValue: model?.id)
        _orchestration = State(initialValue: settings.orchestrationSetup)
    }

    private var chatChoices: [ChatModelOption] {
        var choices = providers.pickerModels.filter { $0.displayProvider == provider && $0.status != .deprecated }
        // A manually configured endpoint may lack a recommended catalog entry.
        if let chatID, !choices.contains(where: { $0.id == chatID }),
           let configured = providers.models.first(where: { $0.id == chatID && $0.displayProvider == provider }),
           configured.status != .deprecated && configured.status != .retired {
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
        if let chatID { return choices.first { $0.id == chatID } }
        return GettingStartedRecommendations.chat(for: provider, in: choices)
            ?? choices.first { $0.connectionID != nil }
    }

    var body: some View {
        let choices = chatChoices
        let model = selected(in: choices)
        let controls = OrchestrationControls(settings: settings, setup: $orchestration, plan: model,
                                              inventory: inventory, catalog: providers.modelCatalog)
        let proposal = controls.proposal
        ScrollView {
            VStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().scaledToFit().frame(width: 60, height: 60)
                    .accessibilityHidden(true)
                Text("Get Started with Fritz")
                    .font(.system(size: 26, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                VStack(spacing: 12) {
                    controls.toggle
                    if providers.hasLoadedModels {
                        Divider()
                        modelChoices(choices, selected: model)
                        if orchestration.enabled {
                            Divider()
                            controls.optimization
                            if model?.connectionID != nil {
                                routingChoices(proposal)
                            }
                        }
                    } else if let error = providers.error {
                        Text(error).foregroundStyle(.red)
                        Button("Retry") { Task { await providers.refresh() } }
                    } else {
                        ProgressView("Loading Providers")
                    }
                }
                .padding(18)
                .background(ChatVisualStyle.subtleFill, in: .rect(cornerRadius: 16))

                VStack(spacing: 6) {
                    if orchestration.enabled {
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
                    } else if let issue = settings.orchestrationSkillIssue {
                        Text(issue).foregroundStyle(.red)
                    }
                    if !provider.provider.isNative {
                        Text("Your provider receives your messages and shared context. Fritz stores keys in Keychain.")
                    }
                    if let saveError { Text(saveError).foregroundStyle(.red) }
                }
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

                actions(model, controls: controls, proposal: proposal)
            }
            .frame(maxWidth: 460)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .disabled(saveTask != nil)
        .onDisappear { saveTask?.cancel() }
        .onChange(of: providers.modelDownloads.completedDownloads) { refresh = UUID() }
        .onChange(of: providers.connections) { refresh = UUID() }
        .onChange(of: settings.orchestrationSetup) { _, value in orchestration = value }
        .task(id: orchestration.enabled && model?.connectionID != nil ? refresh : nil) {
            guard orchestration.enabled, model?.connectionID != nil else { return }
            await loadDecisions()
        }
        .sheet(item: $setup, onDismiss: { refresh = UUID() }) { selection in
            let decision = Binding<String>(
                get: { orchestration.routing.decisionModel ?? "" },
                set: { orchestration.routing.decisionModel = $0 }
            )
            ModelsProviderEditor(store: providers, localModels: localModels,
                                 existing: providers.setupConnection(for: selection), initialModel: selection,
                                 decisionSelection: selection.category == .decision ? decision : nil) { connection in
                guard selection.category == .llm, connection.category == .llm else { return }
                let saved = ChatModelOption(connection: connection)
                provider = saved.displayProvider
                chatID = saved.id
                saveError = nil
            }
        }
    }

    @ViewBuilder private func modelChoices(_ choices: [ChatModelOption], selected model: ChatModelOption?) -> some View {
        FormPicker("Provider", selection: Binding(get: { provider }, set: { value in
            provider = value
            chatID = nil
            manualID = ""
            saveError = nil
        })) {
            ForEach(AIProviderPreset.allCases.filter { $0.category == .llm }) { preset in
                Text(preset.provider.isNative ? "On This Mac" : preset.name).tag(preset)
            }
        }
        let label: LocalizedStringKey = orchestration.enabled ? "Plan Model" : "Default Model"
        if choices.isEmpty && !provider.provider.isNative {
            LabeledContent(label) {
                TextField("Model ID", text: $manualID)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
            }
        } else {
            let installed = providers.installedLocalModelIDs
            ModelPickerField(label, models: choices.map {
                ChatModelPickerPopover.item($0, installedLocalIDs: installed)
            }, selectedModelID: model?.id, showsFilters: false) { choice in
                chatID = choice.id
                saveError = nil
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

    private func actions(_ model: ChatModelOption?, controls: OrchestrationControls,
                         proposal: WorkerRouting) -> some View {
        let needsSetup = model?.connectionID == nil
        let offerRouting = orchestration.enabled && !orchestration.workers && controls.ready(proposal)
        let setupTitle = provider.provider.isNative ? "Set Up Model…" : "Set Up Provider…"
        let waiting = orchestration.enabled && !needsSetup && inventory == nil && inventoryError == nil
        return HStack(spacing: 18) {
            Button("Skip for now", action: finish)
                .buttonStyle(FritzButtonStyle(.link))
                .keyboardShortcut(.cancelAction)
            Button(needsSetup ? setupTitle : offerRouting ? "Enable Routing & Finish" : "Finish") {
                guard let model else { return }
                if needsSetup {
                    setup = model
                } else {
                    var approved = orchestration
                    if offerRouting {
                        approved.routing = proposal
                        approved.workers = true
                    }
                    save(model, orchestration: approved)
                }
            }
            .buttonStyle(FritzButtonStyle(.floatingPrimary, size: .extraLarge))
            .keyboardShortcut(.defaultAction)
            .disabled(!providers.hasLoadedModels || model == nil || waiting)
            if saveTask != nil { ProgressView().controlSize(.small) }
        }
    }

    private func save(_ model: ChatModelOption, orchestration: OrchestrationSetup) {
        saveError = nil
        saveTask = Task {
            defer { saveTask = nil }
            do {
                try await providers.setDefaultChatModel(model)
                try Task.checkCancellation()
                guard await chat.applySetupDefault(model) else {
                    saveError = chat.error
                    return
                }
                try Task.checkCancellation()
                settings.orchestrationSetup = orchestration
                if let error = settings.error {
                    saveError = error
                    return
                }
                providers.record(model)
                finish()
            } catch {
                if !Task.isCancelled { saveError = error.localizedDescription }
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
}
