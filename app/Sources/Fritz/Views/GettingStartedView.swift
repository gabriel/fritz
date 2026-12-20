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

    private enum Step { case welcome, chat, decision, orchestration }
    @State private var step = Step.welcome
    @State private var provider = AIProviderPreset.adapter(.openAI)
    @State private var chatID: String?
    @State private var manualID = ""
    @State private var setup: ChatModelOption?
    @State private var inventory: DecisionModelInventory?
    @State private var inventoryError: String?
    @State private var refresh = UUID()
    @State private var decisionID: String?
    @State private var savedDecision = ""
    @State private var orchestration: OrchestrationSetup?

    init(chat: ChatStore, providers: ProviderStore, localModels: LocalModelRuntimeStore,
         settings: AppSettings, finish: @escaping () -> Void) {
        self.chat = chat
        self.providers = providers
        self.localModels = localModels
        self.settings = settings
        self.finish = finish
        if let model = chat.selectedModel, !model.provider.isNative {
            _provider = State(initialValue: model.displayProvider)
            _chatID = State(initialValue: model.id)
        }
        if settings.decisionModel != AppSettings.automaticDecisionModel {
            _decisionID = State(initialValue: settings.decisionModel)
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                switch step {
                case .welcome:
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable().scaledToFit().frame(width: 160, height: 160)
                        .accessibilityHidden(true)
                    heading("Get Started with Fritz",
                            "Choose a chat model. You can also set up a decision model and orchestration.")
                    actions("Continue") { step = .chat }
                case .chat:
                    symbol("bubble.left.and.bubble.right.fill")
                    heading("Choose a Chat Model",
                            "This is also your Plan Model for orchestration. Your provider receives your messages and shared context. Fritz stores keys in Keychain.")
                    chatChoices
                case .decision:
                    symbol("checkmark.seal.fill")
                    heading("Choose a Decision Model",
                            "The Decision Model can compare options, estimate probabilities and route tasks during orchestration.")
                    decisionChoices
                case .orchestration:
                    symbol(OrchestrationButton.systemImage)
                    heading("Set Up Orchestration", OrchestrationControls.summary)
                    orchestrationChoices
                }
                Button("Skip for now") {
                    switch step {
                    case .welcome, .orchestration: finish()
                    case .chat: step = .decision
                    case .decision: step = .orchestration
                    }
                }
                .buttonStyle(FritzButtonStyle(.link))
                .keyboardShortcut(.cancelAction)
            }
            .frame(maxWidth: 428)
            .padding(32)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .onChange(of: providers.modelDownloads.completedDownloads) { refresh = UUID() }
        .onChange(of: providers.connections) { refresh = UUID() }
        .onChange(of: settings.workerRouting) { orchestration = nil }
        .task(id: step == .decision || step == .orchestration ? refresh : nil) {
            if step == .decision || step == .orchestration { await loadDecisions() }
        }
        .sheet(item: $setup, onDismiss: {
            if !savedDecision.isEmpty { enableDecision(savedDecision) }
        }) { model in
            ModelsProviderEditor(store: providers, localModels: localModels,
                                 existing: providers.setupConnection(for: model), initialModel: model,
                                 decisionSelection: model.category == .decision ? $savedDecision : nil) { connection in
                guard model.category == .llm, connection.category == .llm else { return }
                useChat(ChatModelOption(connection: connection,
                                        model: .init(id: connection.modelID, displayName: model.displayName)))
            }
        }
    }

    private func heading(_ title: String, _ subtitle: String) -> some View {
        VStack(spacing: 10) {
            Text(title)
                .font(.system(size: step == .welcome ? 32 : 26, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Text(subtitle).font(.title3).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 52, weight: .medium))
            .symbolRenderingMode(.hierarchical).foregroundStyle(.tint)
            .accessibilityHidden(true)
    }

    private func actions(_ title: String, enabled: Bool = true, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            if step != .welcome {
                Button("Back", systemImage: "arrow.left") {
                    switch step {
                    case .welcome, .chat: step = .welcome
                    case .decision: step = .chat
                    case .orchestration: step = .decision
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(FritzButtonStyle(.floating, size: .extraLarge, shape: .circle))
            }
            Button(action: perform) {
                HStack {
                    Text(title)
                    Image(systemName: "arrow.right").accessibilityHidden(true)
                }
                .fontWeight(.semibold)
            }
            .buttonStyle(FritzButtonStyle(.floatingPrimary, size: .extraLarge))
            .keyboardShortcut(.defaultAction)
            .disabled(!enabled)
        }
    }

    @ViewBuilder private var chatChoices: some View {
        if providers.hasLoadedModels {
            let models = providers.pickerModels.filter { $0.displayProvider == provider && $0.status != .deprecated }
            let suggested = GettingStartedRecommendations.chat(for: provider, in: models)
            let selectedID = chatID ?? suggested?.id
            let selected = models.isEmpty ? manualModel : models.first { $0.id == selectedID }
            VStack(spacing: 12) {
                Picker("Provider", selection: $provider) {
                    ForEach(AIProviderPreset.allCases.filter { $0.category == .llm && !$0.provider.isNative }) {
                        Text($0.name).tag($0)
                    }
                }
                .pickerStyle(.menu)
                .onChange(of: provider) {
                    chatID = nil
                    manualID = ""
                }
                Divider()
                if models.isEmpty {
                    TextField("Model ID", text: $manualID)
                        .autocorrectionDisabled()
                } else {
                    ModelPickerField("Chat Model", models: models.map {
                        ChatModelPickerPopover.item($0, installedLocalIDs: [])
                    }, selectedModelID: selected?.id, showsFilters: false) { chatID = $0.id }
                }
            }
            .padding(18)
            .background(ChatVisualStyle.subtleFill, in: .rect(cornerRadius: 16))
            if let suggested {
                recommendation(suggested.displayName, selected: selected?.id == suggested.id,
                               reason: "Recommended for everyday chat and tools") { chatID = suggested.id }
            }
            actions(selected?.connectionID == nil ? "Set Up Provider…" : "Continue", enabled: selected != nil) {
                guard let selected else { return }
                if selected.connectionID == nil { setup = selected }
                else { useChat(selected) }
            }
        } else if let error = providers.error {
            Text(error).foregroundStyle(.red)
            actions("Retry") { Task { await providers.refresh() } }
        } else {
            ProgressView("Loading Providers")
            actions("Continue", enabled: false) {}
        }
    }

    private var manualModel: ChatModelOption? {
        let id = manualID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return nil }
        return ChatModelOption(id: "manual:\(provider.id):\(id)", displayName: id,
                               provider: provider.provider, modelID: id, baseURL: provider.baseURL)
    }

    private func useChat(_ model: ChatModelOption) {
        if chat.selectedModel?.displayProvider != model.displayProvider { decisionID = nil }
        chat.select(model)
        providers.record(model)
        chatID = model.id
        step = .decision
    }

    @ViewBuilder private var decisionChoices: some View {
        if let inventory {
            let items = inventory.pickerItems
            let recommendedID = GettingStartedRecommendations.decision(for: chat.selectedModel?.provider, hardware: .current)
            let matches = items.filter { $0.modelID == recommendedID }
            let shared = chat.selectedModel?.connectionID.map { "remote:\($0.uuidString.lowercased())" }
            let suggested = matches.first { $0.id == shared } ?? matches.first
            let selected = items.first { $0.id == (decisionID ?? suggested?.id) }
            VStack(spacing: 12) {
                ModelPickerField("Decision Model", models: items, selectedModelID: selected?.id) { choice in
                    decisionID = items.first { $0.value == choice }?.id
                }
                if let selected {
                    Divider()
                    LabeledContent("Provider", value: selected.isLocal ? "On This Mac" : selected.displayProvider.displayName)
                }
            }
            .padding(18)
            .background(ChatVisualStyle.subtleFill, in: .rect(cornerRadius: 16))
            if let suggested {
                let reason = suggested.isLocal ? "Recommended for on-device evaluation"
                    : chat.selectedModel?.provider == .openAI ? "Recommended for OpenAI users"
                    : "Recommended without a local download"
                recommendation(suggested.displayName, selected: selected?.id == suggested.id,
                               reason: reason) { decisionID = suggested.id }
            }
            if let selected {
                Group {
                    if selected.isLocal, let model = NativeModelDescriptor.decisionCatalog.first(where: { $0.id == selected.modelID }) {
                        Text(selected.isInstalled ? "Installed on this Mac" : model.downloadSummary)
                    } else {
                        Text("\(selected.displayProvider.displayName) receives the evidence for each decision.")
                    }
                }
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }
            if let error = settings.error { Text(error).foregroundStyle(.red) }
            actions(settings.decisionToolEnabled ? "Use Decision Model" : "Enable Decision Tool", enabled: selected != nil) {
                switch selected?.value {
                case .select(let id): enableDecision(id)
                case .setup(let model): setup = model
                case nil: break
                }
            }
        } else if let inventoryError {
            Text(inventoryError).foregroundStyle(.red)
            actions("Retry") { refresh = UUID() }
        } else {
            ProgressView("Loading Decision Models")
            actions("Enable Decision Tool", enabled: false) {}
        }
    }

    @ViewBuilder private var orchestrationChoices: some View {
        let controls = OrchestrationControls(settings: settings, setup: Binding(
            get: { orchestration ?? settings.orchestrationSetup },
            set: { orchestration = $0 }
        ), plan: chat.selectedModel, inventory: inventory, catalog: providers.modelCatalog)
        let proposal = controls.proposal
        let offerRouting = controls.setup.enabled && !controls.setup.workers && controls.ready(proposal)
        VStack(spacing: 12) {
            controls.toggle
            if controls.setup.enabled {
                Divider()
                controls.optimization
                Divider()
                controls.roles(proposal)
            }
        }
        .padding(18)
        .background(ChatVisualStyle.subtleFill, in: .rect(cornerRadius: 16))
        if controls.setup.enabled, let inventoryError {
            Text(inventoryError).foregroundStyle(.red)
            Button("Retry") { refresh = UUID() }
        } else if controls.setup.enabled && inventory == nil {
            ProgressView("Loading Decision Models")
        } else {
            controls.feedback(proposal)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        actions(offerRouting ? "Enable Routing & Finish" : "Finish",
                enabled: !controls.setup.enabled || inventory != nil || inventoryError != nil) {
            if offerRouting || orchestration != nil {
                var orchestration = controls.setup
                if offerRouting {
                    orchestration.routing = proposal
                    orchestration.workers = true
                }
                settings.orchestrationSetup = orchestration
                guard settings.error == nil else { return }
            }
            finish()
        }
    }

    @ViewBuilder private func recommendation(_ name: String, selected: Bool, reason: String,
                                              choose: @escaping () -> Void) -> some View {
        if selected {
            Label(reason, systemImage: "checkmark.circle.fill")
                .fontWeight(.medium).foregroundStyle(.tint)
        } else {
            Button("Use recommended model · \(name)", action: choose)
                .buttonStyle(FritzButtonStyle(.link))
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

    private func enableDecision(_ id: String) {
        savedDecision = ""
        settings.decisionModel = id
        guard settings.error == nil else { return }
        settings.decisionToolEnabled = true
        if settings.error == nil {
            refresh = UUID()
            step = .orchestration
        }
    }
}
