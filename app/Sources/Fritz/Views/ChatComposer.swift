import FormsUI
import FritzUI
import Fritz
// Adapted from REL’s native composer and model picker.
import AppKit
import SwiftUI

struct ChatComposer: View {
    @Binding var draft: ChatMentionDraft
    let mentionRegistry: ChatMentionRegistry
    let placeholder: String
    let canSend: Bool
    let isPreparingModel: Bool
    let localModelStatus: ModelsRuntimeSession.Status?
    let runningLocalModelID: String?
    let controlsLocalAPI: Bool
    let canToggleLocalModel: Bool
    let toggleLocalModel: () -> Void
    let isResponding: Bool
    let isFocused: FocusState<Bool>.Binding
    let providers: ProviderStore
    let selectedModel: ChatModelOption?
    let orchestration: OrchestrationSetup?
    let selectedEffort: ChatReasoningEffort
    let selectedSpeed: ChatSpeed
    let selectModel: (ChatModelOption) -> Void
    let selectEffort: (ChatReasoningEffort) -> Void
    let selectSpeed: (ChatSpeed) -> Void
    let configureModels: () -> Void
    let configureLocalModels: () -> Void
    let configureOrchestration: (() -> Void)?
    let send: () -> Void
    let stop: () -> Void
    let attachments: [ChatAttachment]
    let isImportingAttachments: Bool
    let addAttachments: ([URL]) -> Void
    let removeAttachment: (UUID) -> Void
    let leadingAccessory: AnyView?
    @State private var attachmentPicker: NSOpenPanel?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !attachments.isEmpty || isImportingAttachments {
                attachmentStrip
            }
            editor
        }
        .onDisappear { attachmentPicker?.cancel(nil) }
    }

    private func chooseAttachments() {
        if let attachmentPicker {
            attachmentPicker.makeKeyAndOrderFront(nil)
            return
        }
        let panel = NSOpenPanel()
        panel.title = "Attach Files"
        panel.prompt = "Attach"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.preventsApplicationTerminationWhenModal = false
        attachmentPicker = panel
        panel.begin { [weak panel] response in
            let urls = response == .OK ? panel?.urls : nil
            attachmentPicker = nil
            if let urls { addAttachments(urls) }
        }
    }

    private var attachmentStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(attachments) { file in
                    HStack(spacing: 6) {
                        Label(file.name, systemImage: file.systemImage)
                            .lineLimit(1)
                            .frame(maxWidth: 180)
                            .help(file.name)
                        Button {
                            removeAttachment(file.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(file.name)")
                        .help("Remove Attachment")
                        .disabled(isResponding)
                    }
                    .font(.callout)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(FritzWindowStyle.chatInputBackground, in: Capsule())
                }
                if isImportingAttachments {
                    ProgressView().controlSize(.small).accessibilityLabel("Preparing attachments")
                }
            }
            .padding(.horizontal, 2)
        }
        .scrollIndicators(.hidden)
    }

    private var editor: some View {
        FritzUI.ChatComposer(
            mentions: $draft, registry: mentionRegistry, placeholder: placeholder, canSend: canSend,
            isResponding: isResponding, isFocused: isFocused,
            background: FritzWindowStyle.chatInputBackground,
            cornerRadius: FritzWindowStyle.cornerRadius,
            send: send, stop: stop, attach: chooseAttachments,
            canAttach: !isResponding && !isImportingAttachments,
            leadingAccessory: leadingAccessory
        ) {
            HStack(spacing: 6) {
                if isPreparingModel { ProgressView().controlSize(.small).accessibilityLabel("Setting up model") }
                if let localModelStatus, let selectedModel {
                    ChatLocalModelButton(status: localModelStatus.buttonStatus,
                                         modelName: controlsLocalAPI ? "Local API copy of \(selectedModel.displayName)" : selectedModel.displayName,
                                         action: toggleLocalModel)
                        .disabled(!canToggleLocalModel)
                }
                modelPicker
                    .disabled(isResponding || isPreparingModel)
            }
        }
    }

    @ViewBuilder private var modelPicker: some View {
        if orchestration?.enabled == true, let configureOrchestration {
            let hancho = selectedModel != nil && selectedModel?.id == providers.hanchoModel?.id
            let textOnly = hancho && !providers.hanchoSupportsTools
            let summary = ComposerOrchestration(plan: selectedModel, setup: orchestration, models: textOnly ? [] : providers.models)
            Button(action: configureOrchestration) {
                ModelPickerLabel(title: summary?.title ?? "Choose Models…",
                                 details: hancho ? [textOnly ? "Hancho · Text only" : "Hancho"] : [])
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Orchestration Models")
            .accessibilityValue(summary?.roles ?? "Choose Models")
            .help(summary?.roles ?? "Orchestration Models")
        } else {
            ChatModelPicker(
                providers: providers,
                runningLocalModelID: runningLocalModelID,
                selectedModel: selectedModel,
                selectedEffort: selectedEffort,
                selectedSpeed: selectedSpeed,
                selectModel: selectModel,
                selectEffort: selectEffort,
                selectSpeed: selectSpeed,
                configureModels: configureModels,
                configureLocalModels: configureLocalModels,
                configureOrchestration: configureOrchestration
            )
        }
    }
}

private extension ModelsRuntimeSession.Status {
    var buttonStatus: ChatLocalModelButton.Status {
        switch self {
        case .starting: .starting
        case .running: .running
        case .stopping: .stopping
        case .stopped, .failed: .stopped
        }
    }
}

struct ComposerOrchestration {
    let title: String
    let roles: String

    init?(plan: ChatModelOption?, setup: OrchestrationSetup?, models: [ChatModelOption]) {
        guard let plan, let setup, setup.enabled else { return nil }
        var roles = [("Plan", plan)]
        let routing = setup.routing
        if setup.workers, routing.parameters(for: plan) != nil, routing.available(in: models) {
            func append(_ role: String, _ target: WorkerRouting.Target?) {
                if let target, let model = models.first(where: { $0.id == target.id }) {
                    roles.append((role, model))
                }
            }
            append("Worker", routing.defaultModel)
            if routing.enabled {
                append("Fast", routing.fast)
                if routing.usePlanModel != true { append("Complex Tasks", routing.reasoning) }
            }
        }
        title = ChatModelOption.orchestrationTitle(roles.map { $0.1 })
        self.roles = roles.map { "\($0.0) · \($0.1.displayName)" }.joined(separator: "\n")
    }
}

extension ChatModelOption {
    static func orchestrationTitle(_ models: [Self]) -> String {
        var seen = Set<String>()
        return models.map(\.orchestrationName).filter { seen.insert($0).inserted }.joined(separator: " / ")
    }

    var orchestrationName: String { Self.orchestrationName(displayName, provider: displayProvider.name) }

    // Strip vendor prefixes, version numbers and snapshot dates from the compact
    // label only. Keep the full provider-supplied name in the picker and help.
    static func orchestrationName(_ fullName: String, provider: String = "") -> String {
        let name = fullName.components(separatedBy: ": ").last ?? fullName
        let basename = name.split(separator: "/").last.map(String.init) ?? name
        let vendors = [provider.lowercased(), "openai", "anthropic", "google", "meta",
                       "mistralai", "amazon", "alibaba", "openrouter"]
        var words = basename.split { $0.isWhitespace || "-_:()".contains($0) }.map(String.init)
        while let word = words.first, vendors.contains(word.lowercased()) { words.removeFirst() }
        words.removeAll { $0.first?.isNumber == true || $0.range(of: #"^[vV]\d"#, options: .regularExpression) != nil }
        if words.count > 1, let first = words.first, ["gpt", "claude", "gemini"].contains(first.lowercased()) {
            words.removeFirst()
        }
        guard let first = words.first else { return "Model" }
        let label = first.replacingOccurrences(of: #"(?<=[a-zA-Z]{2})\d+(\.\d+)*$"#, with: "", options: .regularExpression)
        return label.prefix(1).uppercased() + label.dropFirst()
    }
}

struct ChatModelPicker: View {
    let providers: ProviderStore
    let runningLocalModelID: String?
    let selectedModel: ChatModelOption?
    let selectedEffort: ChatReasoningEffort
    let selectedSpeed: ChatSpeed
    let selectModel: (ChatModelOption) -> Void
    let selectEffort: (ChatReasoningEffort) -> Void
    let selectSpeed: (ChatSpeed) -> Void
    let configureModels: () -> Void
    let configureLocalModels: () -> Void
    let configureOrchestration: (() -> Void)?
    @State private var isChoosingModel = false
    @State private var connectingHancho = false
    @State private var refresh = UUID()

    private var modelDetails: [String] {
        if let selectedModel, selectedModel.id == providers.hanchoModel?.id {
            return [providers.hanchoSupportsTools ? "Hancho" : "Hancho · Text only"]
        }
        return (selectedModel?.capabilities.supportsReasoningEffort == true
            ? [selectedEffort.displayName] : []) + (speedTitle.map { [$0] } ?? [])
    }

    var body: some View {
        ChatModelPickerButton(
            title: selectedModel?.displayName,
            details: modelDetails,
            isPresented: $isChoosingModel
        ) { configurationPopover }
        .sheet(isPresented: $connectingHancho) {
            HanchoSetup(providers: providers, selectModel: selectModel)
        }
    }

    private func setupHancho() {
        isChoosingModel = false
        connectingHancho = true
    }

    @ViewBuilder private var hanchoStatus: some View {
        if let connection = providers.hanchoConnection {
            if providers.isRefreshingHancho {
                ProgressView("Checking Hancho…").controlSize(.small).padding(10)
            } else if providers.hanchoModel == nil {
                HStack {
                    if let error = providers.discoveryErrors[connection.id] {
                        Text("Hancho unavailable").help(error)
                        Spacer()
                        FritzButton("Reconnect…", action: setupHancho)
                    } else {
                        Text("No model loaded in Hancho")
                        Spacer()
                    }
                    FritzButton("Refresh") { refresh = UUID() }
                }
                .padding(10)
            }
        } else if ["dev.fritz.Hancho", "dev.fritz.Hancho.debug"].contains(where: {
            !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
        }) {
            FritzButton("Connect to Hancho…", action: setupHancho).padding(10)
        }
    }

    private var speedTitle: String? {
        guard selectedModel?.capabilities.supportsSpeed == true,
              selectedSpeed != .standard else { return nil }
        return selectedSpeed == .priority ? "Fast" : selectedSpeed.displayName
    }

    @ViewBuilder
    private var speedOptions: some View {
        if let selectedModel, selectedModel.capabilities.supportsSpeed {
            Picker("Speed", selection: Binding(
                get: { selectedSpeed },
                set: { selectSpeed($0) }
            )) {
                ForEach(selectedModel.capabilities.supportedSpeeds) { speed in
                    Text(speed == .priority ? "Fast" : speed.displayName).tag(speed)
                }
            }
            .pickerStyle(.menu)
            .fixedSize()
        }
    }

    private var configurationPopover: some View {
        let checkingID = providers.isRefreshingHancho ? providers.hanchoModel?.id : nil
        return ChatModelConfiguration(
            efforts: selectedModel?.capabilities.reasoningEfforts ?? [],
            defaultEffort: selectedModel?.defaultReasoning,
            selectedEffort: Binding(get: { selectedEffort }, set: { selectEffort($0) }),
            hasExtraOptions: selectedModel?.capabilities.supportsSpeed == true
        ) {
            ChatModelPickerPopover(
                models: providers.pickerModels.filter { $0.id != checkingID },
                recentModels: providers.recentModels,
                hanchoModel: providers.isRefreshingHancho ? nil : providers.hanchoModel,
                hanchoSupportsTools: providers.hanchoSupportsTools,
                runningLocalModelID: runningLocalModelID,
                installedLocalIDs: providers.installedLocalModelIDs,
                modelProviders: providers.providerOrder,
                selectedModelID: selectedModel?.id,
                selectModel: { model in isChoosingModel = false; selectModel(model) },
                configureModels: {
                    isChoosingModel = false
                    configureModels()
                }, configureLocalModels: {
                    isChoosingModel = false
                    configureLocalModels()
                }, configureOrchestration: configureOrchestration.map { configure in
                    {
                        isChoosingModel = false
                        configure()
                    }
                }
            )
            hanchoStatus
        } extra: {
            speedOptions
        }
        .task(id: refresh) { await providers.refreshHancho() }
    }
}

private struct HanchoSetup: View {
    let providers: ProviderStore
    let selectModel: (ChatModelOption) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var port = ""
    @State private var connecting = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                GroupedForm {
                    Section {
                        FormRow("Local API Key") {
                            SecureField("Local API Key", text: $key).labelsHidden().frame(maxWidth: 260)
                        }
                        FormRow("Port") {
                            TextField("Port", text: $port).labelsHidden().frame(width: 80)
                        }
                    } footer: {
                        Text("In Hancho → Settings → Local API, turn on Enable on this Mac, load a model and create a key for Fritz.")
                    }
                }
                .disabled(connecting)
                if let error {
                    Text(error).font(.callout).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 20)
                }
                HStack {
                    if connecting { ProgressView().controlSize(.small) }
                    Spacer()
                    FritzButton("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    FritzButton("Connect and Use Model", isPrimary: true) {
                        error = nil
                        connecting = true
                    }
                    .disabled(connecting || key.isEmpty || (UInt16(port) ?? 0) < 1024)
                    .keyboardShortcut(.defaultAction)
                }
                .padding([.horizontal, .bottom], 20)
            }
            .navigationTitle("Connect to Hancho")
        }
        .frame(width: 500, height: 300)
        .onAppear { port = String(providers.hanchoConnection?.hanchoPort ?? ProviderConnection.hanchoDefaultPort) }
        .onDisappear { key = "" }
        .task(id: connecting) {
            guard connecting, let port = UInt16(port) else { return }
            defer { connecting = false }
            do {
                let model = try await providers.connectHancho(port: port, key: key)
                try Task.checkCancellation()
                selectModel(model)
                dismiss()
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

struct ChatModelPickerPopover: View {
    let models: [ChatModelOption]
    let recentModels: [ChatModelOption]
    let hanchoModel: ChatModelOption?
    let hanchoSupportsTools: Bool
    let runningLocalModelID: String?
    let installedLocalIDs: Set<String>
    let modelProviders: [AIProviderKind]
    let selectedModelID: String?
    let selectModel: (ChatModelOption) -> Void
    let configureModels: () -> Void
    let configureLocalModels: () -> Void
    let configureOrchestration: (() -> Void)?
    let initialSearchText: String

    init(
        models: [ChatModelOption],
        recentModels: [ChatModelOption],
        hanchoModel: ChatModelOption? = nil,
        hanchoSupportsTools: Bool = false,
        runningLocalModelID: String?,
        installedLocalIDs: Set<String>,
        modelProviders: [AIProviderKind],
        selectedModelID: String?,
        selectModel: @escaping (ChatModelOption) -> Void,
        configureModels: @escaping () -> Void,
        configureLocalModels: @escaping () -> Void,
        configureOrchestration: (() -> Void)?,
        initialSearchText: String = ""
    ) {
        self.models = models
        self.recentModels = recentModels
        self.hanchoModel = hanchoModel
        self.hanchoSupportsTools = hanchoSupportsTools
        self.runningLocalModelID = runningLocalModelID
        self.installedLocalIDs = installedLocalIDs
        self.modelProviders = modelProviders
        self.selectedModelID = selectedModelID
        self.selectModel = selectModel
        self.configureModels = configureModels
        self.configureLocalModels = configureLocalModels
        self.configureOrchestration = configureOrchestration
        self.initialSearchText = initialSearchText
    }

    private func pickerItem(_ model: ChatModelOption) -> ModelPickerItem<ChatModelOption> {
        guard model.id == hanchoModel?.id else {
            return Self.item(model, installedLocalIDs: installedLocalIDs)
        }
        let status = hanchoSupportsTools ? "Running in Hancho" : "Running in Hancho · Text only"
        return .init(id: model.id, value: model, displayName: model.displayName, modelID: model.modelID,
                     provider: .init(id: "hancho", displayName: "Hancho", groupID: model.provider.rawValue),
                     sourceName: "Hancho", badge: .init(systemImage: "play.circle", help: status,
                                                       accessibilityLabel: status), details: status)
    }

    var body: some View {
        let recent = hanchoModel.map { running in
            [running] + recentModels.filter { $0.id != running.id }
        } ?? recentModels
        return FritzUI.ModelPickerPopover(
            models: models.map(pickerItem),
            recentModels: recent.map(pickerItem),
            modelProviders: (modelProviders + AIProviderKind.allCases).map(\.rawValue),
            selectedModelID: selectedModelID,
            runningModelID: models.first { $0.provider == .fritz && $0.modelID == runningLocalModelID }?.id,
            selectModel: { selectModel($0.value) }, configureModels: configureModels,
            initialSearchText: initialSearchText,
            supportedProviders: PickerProvider.chatProviders,
            configureLocalModels: configureLocalModels,
            configureOrchestration: configureOrchestration
        )
        .scrollIndicators(.never)
        .fritzPickerStyle(PickerStyle(background: Color(nsColor: .textBackgroundColor)))
    }

    static func item(
        _ model: ChatModelOption, installedLocalIDs: Set<String>, includesConnectionName: Bool = false
    ) -> ModelPickerItem<ChatModelOption> {
        let isInstalled = model.provider == .fritz && installedLocalIDs.contains(model.modelID)
        let badge: PickerBadge?
        if isInstalled {
            badge = .installed
        } else if model.connectionID == nil {
            badge = .setup
        } else if model.verification == .compatible {
            badge = .init(systemImage: "wrench.and.screwdriver",
                          help: "Provider reports tool compatibility; not yet Fritz verified",
                          accessibilityLabel: "Tool compatible, not Fritz verified")
        } else {
            badge = nil
        }
        let displayName: String
        if includesConnectionName, let connectionName = model.connectionName,
           !(model.provider == .ollama && connectionName.caseInsensitiveCompare(model.displayProvider.displayName) == .orderedSame) {
            displayName = "\(model.displayName) · \(connectionName)"
        } else {
            displayName = model.displayName
        }
        return .init(id: model.id, value: model, displayName: displayName, modelID: model.modelID,
              provider: .init(id: model.displayProvider.id, displayName: model.displayProvider.displayName,
                              groupID: model.provider.rawValue),
              sourceName: model.connectionName, isRecommended: model.capabilities.isRecommendedInChatPicker,
              badge: badge, isInstalled: isInstalled, details: model.guidance.details)
    }
}
