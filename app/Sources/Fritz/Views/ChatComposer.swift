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
    let selectedEffort: ChatReasoningEffort
    let selectedSpeed: ChatSpeed
    let selectModel: (ChatModelOption) -> Void
    let selectEffort: (ChatReasoningEffort) -> Void
    let selectSpeed: (ChatSpeed) -> Void
    let configureModels: () -> Void
    let configureLocalModels: () -> Void
    let send: () -> Void
    let stop: () -> Void
    let attachments: [ChatAttachment]
    let isImportingAttachments: Bool
    let addAttachments: ([URL]) -> Void
    let removeAttachment: (UUID) -> Void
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
            cornerRadius: ChatVisualStyle.composerCornerRadius,
            send: send, stop: stop, attach: chooseAttachments,
            canAttach: !isResponding && !isImportingAttachments
        ) {
            HStack(spacing: 6) {
                if isPreparingModel { ProgressView().controlSize(.small).accessibilityLabel("Setting up model") }
                if let localModelStatus, let selectedModel {
                    ChatLocalModelButton(status: localModelStatus,
                                         modelName: controlsLocalAPI ? "Local API copy of \(selectedModel.displayName)" : selectedModel.displayName,
                                         action: toggleLocalModel)
                        .disabled(!canToggleLocalModel)
                }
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
                    configureLocalModels: configureLocalModels
                )
                .disabled(isResponding || isPreparingModel)
            }
        }
    }
}

private struct ChatLocalModelButton: View {
    @Environment(\.isEnabled) private var isEnabled
    let status: ModelsRuntimeSession.Status
    let modelName: String
    let action: () -> Void

    private var title: String {
        switch status {
        case .starting: "Cancel Start of \(modelName)"
        case .running: "Stop \(modelName)"
        case .stopping: "Stopping \(modelName)"
        case .stopped, .failed: "Start \(modelName)"
        }
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: status == .stopped || status == .failed ? "play.fill" : "xmark")
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 26, height: 26)
                .contentShape(Circle())
                .modifier(ChatLocalModelButtonSurface(isEnabled: isEnabled))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
    }
}

private struct ChatLocalModelButtonSurface: ViewModifier {
    let isEnabled: Bool

    func body(content: Content) -> some View {
        let label = content.opacity(isEnabled ? 1 : 0.45)
        if #available(macOS 26.0, *) {
            label.glassEffect(.regular.interactive(isEnabled), in: Circle())
        } else {
            label.background(.quaternary, in: Circle())
        }
    }
}

private struct ChatModelPicker: View {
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
    @State private var isChoosingModel = false
    @State private var category = AIModelCategory.llm

    var body: some View {
        DecisionModelReader(placement: .composer) { decision in
            let summary = "LLM · \(configurationSummary)\nDecision · \(decision.summary)"
            Button {
                category = .llm
                decision.refresh()
                isChoosingModel = true
            } label: {
                HStack(spacing: 6) {
                    Text(selectedModel?.shortName ?? "Choose Model…").truncationMode(.middle)
                    Text("+").foregroundStyle(.secondary).fixedSize()
                    Text(decision.title).layoutPriority(1)
                    Image(systemName: "chevron.down").font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(1)
            }
            .buttonStyle(FritzButtonStyle(.floating, size: .small))
            .accessibilityLabel("Choose Models")
            .accessibilityValue(summary)
            .help(summary)
            .popover(isPresented: $isChoosingModel, arrowEdge: .bottom) {
                VStack(spacing: 0) {
                    Picker("Model Type", selection: $category) {
                        Text("LLM").tag(AIModelCategory.llm)
                        Text("Decision").tag(AIModelCategory.decision)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .padding([.horizontal, .top], 12)

                    switch category {
                    case .llm: languageModels
                    case .decision: decision.frame(minHeight: 380)
                    }
                }
                .frame(width: 440)
                .background(Color(nsColor: .textBackgroundColor))
            }
        }
    }

    private var speedTitle: String? {
        guard selectedModel?.capabilities.supportsSpeed == true,
              selectedSpeed != .standard else { return nil }
        return selectedSpeed == .priority ? "Fast" : selectedSpeed.displayName
    }

    private var configurationSummary: String {
        guard let selectedModel else { return "Choose Model" }
        var values = [selectedModel.displayName]
        if selectedModel.capabilities.supportsReasoningEffort {
            values.append(selectedEffort.displayName)
        }
        if let speedTitle { values.append(speedTitle) }
        return values.joined(separator: ", ")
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

    private var languageModels: some View {
        VStack(spacing: 0) {
            ChatModelPickerPopover(
                models: providers.pickerModels,
                recentModels: providers.recentModels,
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
                }
            )

            if selectedModel?.capabilities.supportsReasoningEffort == true
                || selectedModel?.capabilities.supportsSpeed == true {
                Divider()

                HStack(spacing: 12) {
                    if let selectedModel, selectedModel.capabilities.reasoningEfforts.count == 1 {
                        Text("Thinking · \(selectedEffort.displayName) only")
                    } else if let selectedModel, selectedModel.capabilities.supportsReasoningEffort {
                        Picker("Thinking", selection: Binding(
                            get: { selectedEffort },
                            set: { selectEffort($0) }
                        )) {
                            ForEach(selectedModel.capabilities.reasoningEfforts) { effort in
                                Text(effort.displayName + (effort == selectedModel.defaultReasoning ? " (default)" : "")).tag(effort)
                            }
                        }
                        .fixedSize()
                    }

                    Spacer(minLength: 0)
                    speedOptions
                }
                .padding(12)
            }
        }
    }
}

struct ChatModelPickerPopover: View {
    let models: [ChatModelOption]
    let recentModels: [ChatModelOption]
    let runningLocalModelID: String?
    let installedLocalIDs: Set<String>
    let modelProviders: [AIProviderKind]
    let selectedModelID: String?
    let selectModel: (ChatModelOption) -> Void
    let configureModels: () -> Void
    let configureLocalModels: () -> Void
    let initialSearchText: String

    init(
        models: [ChatModelOption],
        recentModels: [ChatModelOption],
        runningLocalModelID: String?,
        installedLocalIDs: Set<String>,
        modelProviders: [AIProviderKind],
        selectedModelID: String?,
        selectModel: @escaping (ChatModelOption) -> Void,
        configureModels: @escaping () -> Void,
        configureLocalModels: @escaping () -> Void,
        initialSearchText: String = ""
    ) {
        self.models = models
        self.recentModels = recentModels
        self.runningLocalModelID = runningLocalModelID
        self.installedLocalIDs = installedLocalIDs
        self.modelProviders = modelProviders
        self.selectedModelID = selectedModelID
        self.selectModel = selectModel
        self.configureModels = configureModels
        self.configureLocalModels = configureLocalModels
        self.initialSearchText = initialSearchText
    }

    var body: some View {
        FritzUI.ModelPickerPopover(
            models: models.map { Self.item($0, installedLocalIDs: installedLocalIDs) },
            recentModels: recentModels.map { Self.item($0, installedLocalIDs: installedLocalIDs) },
            modelProviders: (modelProviders + AIProviderKind.allCases).map(\.rawValue),
            selectedModelID: selectedModelID,
            runningModelID: models.first { $0.provider == .fritz && $0.modelID == runningLocalModelID }?.id,
            selectModel: { selectModel($0.value) }, configureModels: configureModels,
            initialSearchText: initialSearchText,
            supportedProviders: PickerProvider.chatProviders,
            configureLocalModels: configureLocalModels
        )
        .fritzPickerStyle(PickerStyle(background: Color(nsColor: .textBackgroundColor)))
    }

    static func item(
        _ model: ChatModelOption, installedLocalIDs: Set<String>, includesConnectionName: Bool = false
    ) -> ModelPickerItem<ChatModelOption> {
        let isInstalled = model.provider == .fritz && installedLocalIDs.contains(model.modelID)
        let badge: PickerBadge?
        if isInstalled {
            badge = .init(systemImage: "internaldrive", help: "Installed", accessibilityLabel: "Installed")
        } else if model.connectionID == nil {
            badge = .init(systemImage: "plus.circle", help: "Set up model", accessibilityLabel: "Setup required")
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
        let guidance = model.guidance
        return .init(id: model.id, value: model, displayName: displayName, modelID: model.modelID,
              provider: .init(id: model.displayProvider.id, displayName: model.displayProvider.displayName,
                              groupID: model.provider.rawValue),
              shortName: guidance.shortName, sourceName: model.connectionName,
              isRecommended: model.capabilities.isRecommendedInChatPicker,
              badge: badge, isInstalled: isInstalled, details: guidance.details)
    }
}
