import FormsUI
import Fritz
import FritzUI
import SwiftUI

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

struct NewProjectView<Details: View, Instructions: View>: View {
    let providers: ProviderStore
    let localModels: LocalModelRuntimeStore
    let settings: AppSettings
    let details: Details
    let instructions: Instructions
    let canCreate: Bool
    let error: String?
    let create: (ChatModelOption?, OrchestrationSetup?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var provider: AIProviderPreset = .adapter(.openAI)
    @State private var chatID: String?
    @State private var manualID = ""
    @State private var setup: ChatModelOption?
    @State private var inventory: DecisionModelInventory?
    @State private var inventoryError: String?
    @State private var refresh = UUID()
    @State private var policy: OrchestrationSetup?

    private var orchestration: OrchestrationSetup {
        get { policy ?? settings.orchestrationSetup }
        nonmutating set { policy = newValue }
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
        FritzDialog("New Project", separatesActions: true) {
            GroupedForm {
                details
                Section {
                    controls.toggle
                    if providers.hasLoadedModels {
                        modelChoices(choices, selected: model)
                        if orchestration.enabled {
                            controls.optimization
                            if model?.connectionID != nil {
                                routingChoices(proposal)
                            }
                        }
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 5) {
                        if !providers.hasLoadedModels {
                            if let error = providers.error {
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
                        } else if let issue = settings.orchestrationSkillIssue {
                            Text(issue).foregroundStyle(.red)
                        }
                        if providers.hasLoadedModels && !provider.provider.isNative {
                            Text("Your provider receives your messages and shared context. Fritz stores keys in Keychain.")
                        }
                    }
                }
                instructions
            }
            if let error {
                Text(error).foregroundStyle(.red).padding(.horizontal, 24)
            }
        } actions: {
            actions(model, controls: controls, proposal: proposal)
        }
        .onChange(of: providers.hasLoadedModels, initial: true) {
            if providers.hasLoadedModels, let model = providers.defaultChatModel {
                provider = model.displayProvider
                chatID = model.id
            }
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
            ModelsProviderEditor(store: providers, localModels: localModels,
                                 existing: providers.setupConnection(for: selection), initialModel: selection,
                                 decisionSelection: selection.category == .decision ? decision : nil) { connection in
                guard selection.category == .llm, connection.category == .llm else { return }
                let saved = ChatModelOption(connection: connection)
                provider = saved.displayProvider
                chatID = saved.id
            }
        }
    }

    @ViewBuilder private func modelChoices(_ choices: [ChatModelOption], selected model: ChatModelOption?) -> some View {
        FormPicker("Provider", selection: Binding(get: { provider }, set: { value in
            provider = value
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
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
            }
        } else {
            let installed = providers.installedLocalModelIDs
            ModelPickerField(label, models: choices.map {
                ChatModelPickerPopover.item($0, installedLocalIDs: installed)
            }, selectedModelID: model?.id, showsFilters: false) { choice in
                chatID = choice.id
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
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        if let model, model.connectionID != nil {
            Button(offerRouting ? "Enable Routing & Create" : "Create Project") {
                var approved = orchestration
                if offerRouting {
                    approved.routing = proposal
                    approved.workers = true
                }
                create(model, policy != nil || offerRouting ? approved : nil)
            }
            .disabled(!canCreate || (orchestration.enabled && inventory == nil && inventoryError == nil))
            .keyboardShortcut(.defaultAction)
        } else {
            if providers.defaultChatModel == nil && (providers.hasLoadedModels || providers.error != nil) {
                Button("Create Without Model") { create(nil, policy) }
                    .disabled(!canCreate)
            }
            Button(provider.provider.isNative ? "Set Up Model…" : "Set Up Provider…") { setup = model }
                .disabled(!providers.hasLoadedModels || model == nil)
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
}
