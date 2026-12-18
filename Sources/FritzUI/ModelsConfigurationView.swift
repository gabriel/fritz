import AppKit
import FormsUI
import Fritz
import SwiftUI

public struct ModelsConfigurationView<Store: ModelsProviderStore, Runtime: ModelsRuntimeStore>: View {
    @Bindable var store: Store
    @Bindable var localModels: Runtime
    @Binding var editor: ModelsEditorSelection?
    @State private var selectedIDs: Set<UUID> = []
    @State private var deleting: ProviderConnection?
    @State private var isImporting = false
    @State private var showsDownload = false
    @State private var showsExportOptions = false
    @State private var exportConnections: [ProviderConnection] = []
    @State private var textExport: ProviderTextExport?

    public init(store: Store, localModels: Runtime, editor: Binding<ModelsEditorSelection?>) {
        self.store = store; self.localModels = localModels; self._editor = editor
    }

    public var body: some View {
        ModelsView(
            providers: providerItems, selectedProviderIDs: $selectedIDs,
            sessions: [LocalModelSessionItem<String>](),
            isLoadingProviders: store.isLoading, providerError: store.error,
            background: ModelsConfigurationStyle.workspaceBackground,
            actionControlSize: .extraLarge,
            transferActions: { transferMenu.controlSize(.extraLarge) },
            addProvider: { editor = ModelsEditorSelection() },
            downloadModels: { showsDownload = true },
            editProvider: { id in
                if let connection = store.connections.first(where: { $0.id == id }) {
                    editor = ModelsEditorSelection(connection: connection)
                }
            },
            exportProviders: prepareExport,
            deleteProvider: { id in
                deleting = store.connections.first(where: { $0.id == id })
            }
        )
        .sheet(isPresented: $isImporting) { ConfigurationTransferSheet(store: store) }
        .sheet(isPresented: $showsDownload, onDismiss: {
            Task { await localModels.refresh(); await store.refresh() }
        }) {
            ModelsDownloadSheet(store: store, hardware: .current)
        }
        .confirmationDialog("Export", isPresented: $showsExportOptions) {
            Button("Export Without Keys") { exportProviders(includeKeys: false) }
            Button("Export Including API Keys") { exportProviders(includeKeys: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Included API keys will be readable in the export.")
        }
        .sheet(item: $textExport) { exported in ConfigurationTransferSheet(store: store, exported: exported) }
        .onChange(of: store.connections) { _, connections in selectedIDs.formIntersection(connections.map(\.id)) }
        .confirmationDialog("Delete this provider?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            if let deleting {
                Button("Delete \(deleting.providerDisplayName)", role: .destructive) { Task {
                    await store.remove(deleting)
                    if deleting.provider == .fritz, !store.connections.contains(where: { $0.id == deleting.id }) {
                        localModels.stop(deleting.modelID)
                    }
                }; self.deleting = nil }
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: { Text("This removes the connection and its saved key.") }
        .buttonStyle(FritzButtonStyle())
    }

    @ViewBuilder private var transferMenu: some View {
        if #available(macOS 26.0, *) {
            transferMenuContent.buttonStyle(.glass).buttonBorderShape(.circle)
        } else {
            transferMenuContent
        }
    }

    private var transferMenuContent: some View {
        Menu {
            Button("Import…", systemImage: "square.and.arrow.down") { isImporting = true }
            Button("Export…", systemImage: "square.and.arrow.up") { prepareExport(selectedIDs) }
                .disabled(selectedIDs.isEmpty)
        } label: {
            Label("Import and Export", systemImage: "ellipsis")
        }
        .labelStyle(.iconOnly).menuIndicator(.hidden)
        .help("Import and Export")
    }

    private var providerItems: [ModelProviderItem<UUID>] {
        store.connections.map { connection in
            let names = store.catalog[connection.id].map { models in
                models.isEmpty ? "No models" : DiscoveredAIModel.preferredOrder(models, provider: connection.provider).map(\.displayName).joined(separator: ", ")
            } ?? (store.isLoading || connection.modelID.isEmpty ? nil : connection.modelID)
            return ModelProviderItem(
                id: connection.id, name: connection.providerDisplayName,
                warning: store.discoveryErrors[connection.id],
                isLocal: connection.provider.isNative,
                models: names, nameHelp: connection.name
            )
        }
    }
    private func prepareExport(_ ids: Set<UUID>) {
        exportConnections = store.connections.filter { ids.contains($0.id) }
        if !exportConnections.isEmpty { showsExportOptions = true }
    }

    private func exportProviders(includeKeys: Bool) {
        do {
            let text = try store.exportProviders(exportConnections, includeKeys: includeKeys)
            textExport = ProviderTextExport(text: text, includesKeys: includeKeys)
        } catch { store.error = error.localizedDescription }
    }
}

public struct ModelsProviderEditor<Store: ModelsProviderStore, Runtime: ModelsRuntimeStore>: View {
    let store: Store
    @Bindable var localModels: Runtime
    let existing: ProviderConnection?
    let exportSelection: Binding<ProviderConnection?>?
    let initialModel: ChatModelOption?
    private let sharedDecisionSetup: Bool
    let decisionSelection: Binding<String>?
    let onSaved: ((ProviderConnection) -> Void)?
    let remoteOnly: Bool
    let providerOptions: [AIProviderPreset]?
    let quantizedKVCacheModelIDs: Binding<Set<String>>?
    @Environment(\.dismiss) private var dismiss
    @State private var id: UUID
    @State private var name: String
    @State private var preset: AIProviderPreset
    @State private var endpoint: String
    @State private var apiKey = ""
    @State private var isAPIKeyVisible = false
    @State private var modelID: String
    @State private var models: [DiscoveredAIModel] = []
    @State private var isDiscovering = false
    @State private var isSaving = false
    @State private var useAfterInstall: String?
    @State private var kvCacheDraft: [String: Bool] = [:]
    @State private var error: String?
    @State private var discoveryError: String?
    @State private var discoveryFinished = false
    @State private var formHeight: CGFloat = 240
    @State private var showsAdvanced = false
    @State private var showsModels = false
    @State private var showsDownload = false
    @State private var refreshID = 0
    @State private var activeDiscoveryID = UUID()
    @State private var nativeModel: ConfigurationNativeModel<Store>
    @State private var saveTask: Task<Void, Never>?
    @State private var pendingSave: ProviderConnection?

    public init(store: Store, localModels: Runtime, existing: ProviderConnection?, initialPreset: AIProviderPreset? = nil, initialModel: ChatModelOption? = nil,
                remoteOnly: Bool = false, providerOptions: [AIProviderPreset]? = nil,
                quantizedKVCacheModelIDs: Binding<Set<String>>? = nil, exportSelection: Binding<ProviderConnection?>? = nil,
                decisionSelection: Binding<String>? = nil,
                onSaved: ((ProviderConnection) -> Void)? = nil) {
        self.store = store; self.localModels = localModels; self.existing = existing
        self.exportSelection = exportSelection
        self.decisionSelection = decisionSelection
        self.initialModel = initialModel; self.remoteOnly = remoteOnly; self.onSaved = onSaved; self.providerOptions = providerOptions
        self.quantizedKVCacheModelIDs = quantizedKVCacheModelIDs
        let addedPresets = Set(store.connections.map {
            AIProviderPreset.matching(provider: $0.provider, baseURL: $0.baseURL)
        })
        // A Decisions setup binds to OpenAI without changing its chat model.
        let sharedSetup = initialModel?.provider == .openAIDecisions && existing?.provider != .openAIDecisions
        self.sharedDecisionSetup = sharedSetup
        let modelPreset: AIProviderPreset? = sharedSetup ? .adapter(.openAI) : initialModel?.displayProvider
        let initialPreset = modelPreset ?? existing.map { AIProviderPreset.matching(provider: $0.provider, baseURL: $0.baseURL) }
            ?? initialPreset
            ?? (providerOptions ?? AIProviderPreset.allCases).first { $0.category == .llm && (!remoteOnly || AIProviderCategory.remote.contains($0)) && !addedPresets.contains($0) }
            ?? .adapter(.openAI)
        let category = initialPreset.category
        _id = State(initialValue: existing?.id ?? UUID())
        let initialNativeModel = ConfigurationNativeModel(store: store, modelID: initialModel?.modelID ?? existing?.modelID, category: category)
        _nativeModel = State(initialValue: initialNativeModel)
        let baseName = sharedSetup ? initialPreset.name : initialModel?.displayName ?? initialPreset.name
        var initialName = baseName, suffix = 2
        while store.connections.contains(where: { $0.name.caseInsensitiveCompare(initialName) == .orderedSame }) {
            initialName = "\(baseName) \(suffix)"; suffix += 1
        }
        _name = State(initialValue: existing?.name ?? initialName)
        _preset = State(initialValue: initialPreset)
        _endpoint = State(initialValue: existing?.baseURL ?? initialPreset.baseURL)
        let selectedModelID = sharedSetup ? nil : initialModel?.modelID
        _modelID = State(initialValue: selectedModelID ?? existing?.modelID ?? initialPreset.defaultModelID)
    }

    private var quantizedKVCache: Binding<Bool>? {
        guard preset.provider == .fritz, nativeModel.state == .installed,
              let modelIDs = quantizedKVCacheModelIDs else { return nil }
        let id = nativeModel.selectedModelID
        return Binding(
            get: { kvCacheDraft[id] ?? modelIDs.wrappedValue.contains(id) },
            set: { kvCacheDraft[id] = $0 }
        )
    }

    public var body: some View {
        Group {
            if initialModel != nil && managesLocalModels {
                LocalModelSetupSheet(model: nativeModel.selectedModel, state: nativeModel.state,
                    memoryGB: LocalModelHardware.current.memoryGB, storage: store.modelStorage,
                    installedDirectory: nativeModel.downloadDirectory,
                    quantizedKVCache: quantizedKVCache,
                    decisionSession: showsDecisionControls ? localSession : nil,
                    primaryActionTitle: primaryActionTitle, canSubmit: canSubmit && !store.modelStorage.isBusy,
                    isSaving: isSaving, isDownloading: nativeModel.isDownloading,
                    close: { useAfterInstall = nil; dismiss() },
                    stopDownload: { useAfterInstall = nil; nativeModel.stopDownload() },
                    submit: submit) {
                        if let duplicateConnection { duplicateWarning(duplicateConnection) }
                        if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                    }
            } else {
                ModelProviderEditor(
                    title: editorTitle, primaryActionTitle: primaryActionTitle, canSave: canSubmit && !store.modelStorage.isBusy, isSaving: isSaving,
                    cancel: { dismiss() }, save: submit,
                    exportProvider: exportAction,
                    downloadModels: existing == nil && initialModel == nil && !remoteOnly && providerOptions == nil ? { showsDownload = true } : nil,
                    isInstalling: nativeModel.state.isBusy
                ) {
                    editorForm
                }
            }
        }
        .interactiveDismissDisabled(isSaving)
        .sheet(isPresented: $showsDownload, onDismiss: {
            if managesLocalModels { nativeModel.refresh() }
            Task { await localModels.refresh(); await store.refresh() }
        }) {
            ModelsDownloadSheet(store: store, hardware: .current)
        }
        .onChange(of: store.modelStorage.info?.directory) { _, _ in
            if managesLocalModels { nativeModel.refresh() }
        }
        .onChange(of: preset) { old, new in
            if existing == nil || name == old.name { name = suggestedName(new.name) }
            endpoint = new.baseURL; apiKey = ""; isAPIKeyVisible = false
            modelID = new.defaultModelID
            models = []; error = nil; discoveryError = nil; discoveryFinished = false; refreshID = 0
            showsModels = false
        }
        .onChange(of: nativeModel.completedDownloadID) { _, completedID in
            if let completedID, completedID == useAfterInstall {
                useAfterInstall = nil
                useModel()
            }
        }
        .task(id: preset.provider) {
            if nativeModel.category != category {
                nativeModel = ConfigurationNativeModel(store: store, category: category)
            }
            if managesLocalModels { nativeModel.refresh() }
            if preset.provider == .fritz { await localModels.refresh() }
        }
        .task(id: nativeModel.state == .installed) {
            if nativeModel.state == .installed { await localModels.refresh() }
        }
        .onDisappear { saveTask?.cancel() }
        .task(id: discoveryKey) { await discover() }
        .alert("Stop Running Model?", isPresented: Binding(
            get: { pendingSave != nil },
            set: { if !$0 { pendingSave = nil } }
        ), presenting: pendingSave) { saved in
            Button("Stop and Save") { persist(saved) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            let name = nativeModel.catalog.first { $0.id == existing?.modelID }?.name ?? existing?.modelID ?? "the current model"
            Text("Saving this change will stop \(name) and cancel any active requests.")
        }
    }

    private var exportAction: (() -> Void)? {
        guard let existing, !existing.provider.isNative, let exportSelection else { return nil }
        return { exportSelection.wrappedValue = existing }
    }

    private var editorForm: some View {
        GroupedForm {
            if initialModel == nil && providerOptions?.count != 1 { Section {
                FormPicker("Provider", selection: $preset) {
                    ForEach((providerOptions ?? AIProviderPreset.allCases).filter {
                        (!remoteOnly || AIProviderCategory.remote.contains($0))
                            && ($0.provider != .openAIDecisions || preset.provider == .openAIDecisions
                                || existing?.provider == .openAIDecisions)
                    }) { provider in
                        Text(provider.name).tag(provider)
                    }
                }
            }.disabled(nativeModel.state.isBusy) }
            if let initialModel, !managesLocalModels {
                Section {
                    if !AIProviderCategory.local.contains(preset) {
                        LabeledContent("Provider", value: preset.displayName)
                    }
                    if category == .llm { LabeledContent("Model", value: initialModel.modelID) }
                }
            }
            if managesLocalModels {
                Section {
                    if let initialModel {
                        LabeledContent("Model", value: initialModel.displayName)
                    } else {
                        ModelPickerField("Model", models: nativeModel.catalog.map { model in
                            .init(id: model.id, value: model.id, displayName: model.name,
                                  modelID: model.id, provider: .init(preset.provider))
                        }, selectedModelID: nativeModel.selectedModelID, showsFilters: false) {
                            nativeModel.select($0)
                        }
                        .disabled(nativeModel.state.isBusy)
                    }
                    if let quantizedKVCache {
                        FormToggle("8-bit Chat KV Cache", isOn: quantizedKVCache)
                            .disabled(isSaving || nativeModel.state.isBusy)
                            .help("Uses an 8-bit cache the next time this model starts in chat.")
                    }
                    if nativeModel.state == .installed {
                        if let url = nativeModel.installedURL {
                            installedFileRow(url)
                        } else if let directory = nativeModel.downloadDirectory {
                            LabeledContent("Stored in", value: (directory.path as NSString).abbreviatingWithTildeInPath)
                        }
                    }
                    if initialModel == nil && nativeModel.state != .installed {
                        ModelStorageDestination(storage: store.modelStorage)
                            .disabled(nativeModel.state.isBusy)
                    }
                } footer: {
                    if initialModel != nil {
                        Text(nativeModel.selectedModel.downloadSummary)
                            .foregroundStyle(LocalModelHardware.current.memoryGB < nativeModel.selectedModel.memoryGB ? .orange : .secondary)
                    }
                    switch nativeModel.state {
                    case .installed:
                        if initialModel != nil { Label("Downloaded", systemImage: "checkmark.circle") }
                    case .checking: Text("Checking…")
                    case .failed(let message): Text(message).foregroundStyle(.red)
                    case .available: Text("Not installed")
                    case let .downloading(downloaded, total, bytesPerSecond):
                        ModelDownloadProgress(downloaded: downloaded, total: total, bytesPerSecond: bytesPerSecond)
                    }
                    if let duplicateConnection {
                        duplicateWarning(duplicateConnection)
                    }
                    if nativeModel.isDownloading {
                        Button("Stop Download") { nativeModel.stopDownload() }.padding(.top, 6)
                    } else if !nativeModel.state.isBusy && nativeModel.state != .installed {
                        Button("Download") { nativeModel.install() }.padding(.top, 6)
                    }
                    if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                }
                if nativeModel.state == .installed || localSession.status != .stopped {
                    localRuntimeSection
                }
            } else {
                remoteSections
            }
        }
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            (geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom).rounded(.up)
        } action: { _, height in
            if height > 0 { formHeight = height }
        }
        // Leave the actions visible and let unusually long feedback scroll within the form.
        .frame(height: min(formHeight, 480))
        .disabled(isSaving)
    }

    private var localSession: ModelsRuntimeSession {
        localModels.sessions[nativeModel.selectedModelID] ?? .init()
    }

    private var showsDecisionControls: Bool {
        initialModel != nil && preset.provider == .ollaya && decisionSelection == nil && nativeModel.state == .installed
    }

    private var canStopDecision: Bool {
        localSession.status == .running || localSession.status == .starting
    }

    private var managesLocalAPI: Bool {
        preset.provider == .fritz
    }

    private func installedFileRow(_ url: URL) -> some View {
        LabeledContent("Installed at") {
            HStack(spacing: 8) {
                Text((url.path as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.middle).help(url.path).textSelection(.enabled)
                Button("Copy Path", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.path, forType: .string)
                }
                .help("Copy Path")
                Button("Show in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                .help("Show in Finder")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
        }
    }

    private var localRuntimeSection: some View {
        let status = localSession.status
        return Section {
            LabeledContent("Status") {
                HStack(spacing: 8) {
                    Text(localSession.displayTitle)
                        .monospacedDigit()
                        .foregroundStyle(status == .running ? .green : .secondary)
                    if status == .starting {
                        let weightProgress = localSession.loadProgress.flatMap { $0 < 1 ? $0 : nil }
                        ProgressView(value: weightProgress)
                            .progressViewStyle(.linear)
                            .controlSize(.small)
                            .frame(width: 80)
                            .accessibilityHidden(true)
                    }
                    if status == .running || status == .starting || status == .stopping {
                        Button("Stop") { localModels.stop(nativeModel.selectedModelID) }
                            .disabled(status == .stopping)
                    } else {
                        Button("Start") { localModels.start(nativeModel.selectedModelID) }
                            .disabled(nativeModel.state != .installed || (managesLocalAPI && (
                                localModels.isLoading || !localModels.installedIDs.contains(nativeModel.selectedModelID)
                            )))
                    }
                }
            }
            if managesLocalAPI, let address = localModels.service.address {
                LabeledContent("Address") { Text(address).lineLimit(1).textSelection(.enabled) }
            }
            if let processID = localSession.processID {
                LabeledContent("Process ID") { Text(String(processID)).monospacedDigit() }
            }
        } header: {
            Text(managesLocalAPI ? "Local API" : "Decision Model")
        } footer: {
            if let error = localSession.error ?? (managesLocalAPI ? localModels.service.error ?? localModels.error : nil) {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            }
        }
    }

    @ViewBuilder private var remoteSections: some View {
        Section {
            if requiresEndpoint { endpointField }
            providerInput(apiKeyTitle) {
                HStack(spacing: 8) {
                    Group {
                        if isAPIKeyVisible {
                            TextField(apiKeyTitle, text: $apiKey, prompt: Text(keyPrompt))
                        } else {
                            SecureField(apiKeyTitle, text: $apiKey, prompt: Text(keyPrompt))
                        }
                    }
                    .labelsHidden().privacySensitive().accessibilityLabel(apiKeyTitle)
                    Button(isAPIKeyVisible ? "Hide API Key" : "Show API Key", systemImage: isAPIKeyVisible ? "eye.slash" : "eye") {
                        isAPIKeyVisible.toggle()
                    }
                    .labelStyle(.iconOnly).frame(width: 24, height: 20).disabled(apiKey.isEmpty)
                    .help(isAPIKeyVisible ? "Hide API Key" : "Show API Key")
                }
            }
            if let model = preset.provider.decisionModel {
                LabeledContent("Model", value: "\(model.displayName) · \(model.id)")
                providerField("Connection name", text: $name)
            } else if initialModel == nil {
                if usesBedrockProfile {
                    providerField("Inference Profile ID", text: $modelID)
                        .autocorrectionDisabled()
                } else { LabeledContent("Models") {
                    HStack(spacing: 8) {
                        Text(isDiscovering ? "Loading…" : "\(models.count) available").foregroundStyle(.secondary)
                        Button("Show Models") { showsModels = true }
                            .disabled(models.isEmpty)
                            .sheet(isPresented: $showsModels) {
                                ProviderModelsSheet(models: models, recentModelIDs: store.recentIDs, connectionID: id, provider: preset)
                            }
                        Button("Refresh Models", systemImage: "arrow.clockwise") { refreshID += 1 }
                            .labelStyle(.iconOnly).frame(width: 24, height: 20).help("Refresh Models")
                            .disabled(isDiscovering).opacity(isDiscovering ? 0 : 1)
                            .overlay { if isDiscovering { ProgressView().controlSize(.small) } }
                    }.frame(minHeight: 20)
                } }
            }
        } footer: {
            if let duplicateConnection {
                duplicateWarning(duplicateConnection)
            }
            if category == .decision, let error {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            } else if let discoveryError {
                Label(discoveryError, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            } else if discoveryFinished, models.isEmpty {
                Text("No models found.").foregroundStyle(.secondary)
            }
        }
        Section {
            Button {
                showsAdvanced.toggle()
            } label: {
                HStack {
                    Text("Advanced")
                    Spacer()
                    Image(systemName: showsAdvanced ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showsAdvanced ? "Expanded" : "Collapsed")

            if showsAdvanced {
                if !requiresEndpoint && !sharedDecisionSetup { endpointField }
                if category == .llm {
                    providerField("Connection name", text: $name)
                    if showsManualModelID {
                        providerField("Manual Model ID", text: $modelID, prompt: Text("Optional")).autocorrectionDisabled()
                    }
                }
            }
        } footer: {
            if category == .llm, let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
        }
    }

    private func duplicateWarning(_ connection: ProviderConnection) -> some View {
        Label("Already added as \(connection.name).", systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
    }

    private var endpointField: some View {
        providerField(endpointTitle, text: $endpoint, prompt: Text(endpointPrompt), font: .callout)
            .autocorrectionDisabled()
    }

    private func providerField(_ title: LocalizedStringKey, text: Binding<String>,
                               prompt: Text? = nil, font: Font = .body) -> some View {
        providerInput(title) {
            TextField(title, text: text, prompt: prompt)
                .font(font)
                .labelsHidden()
                .lineLimit(1).truncationMode(.middle)
        }
    }

    private func providerInput<Control: View>(_ title: LocalizedStringKey, @ViewBuilder control: () -> Control) -> some View {
        FormRow(title) {
            control()
                .multilineTextAlignment(.leading)
                .frame(minWidth: 376)
        }
    }

    private var category: AIModelCategory { preset.category }
    private var managesLocalModels: Bool { preset.provider.isNative }
    private var requiresEndpoint: Bool { preset == .adapter(.openAICompatible) }
    private var usesBedrockProfile: Bool {
        AIProviderPreset.matching(provider: preset.provider, baseURL: resolvedEndpoint) == .amazonBedrockRuntime
    }
    private var showsManualModelID: Bool { category == .llm && initialModel == nil && !usesBedrockProfile }
    private var resolvedEndpoint: String {
        let value = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? preset.baseURL : value
    }
    private var editorTitle: String {
        initialModel.map { "Set Up \($0.displayName)" }
            ?? (existing == nil ? (remoteOnly ? "New Remote Model" : providerOptions != nil ? "New Local Model" : "New Models") : "Edit Models")
    }
    private var canSubmit: Bool {
        if showsDecisionControls { return localSession.status != .stopping }
        if initialModel != nil && managesLocalModels && nativeModel.state != .installed {
            return !isSaving && !nativeModel.state.isBusy
        }
        return canSave
    }
    private var primaryActionTitle: String {
        if showsDecisionControls {
            return canStopDecision || localSession.status == .stopping ? "Stop" : "Start"
        }
        if initialModel != nil {
            if managesLocalModels && nativeModel.state != .installed {
                if case .failed = nativeModel.state { return "Retry Download" }
                return "Download"
            }
            return "Use Model"
        }
        return existing == nil ? "Add" : "Save"
    }
    private func submit() {
        if showsDecisionControls {
            if canStopDecision { localModels.stop(nativeModel.selectedModelID) }
            else if localSession.status != .stopping { localModels.start(nativeModel.selectedModelID) }
        } else if initialModel != nil && managesLocalModels && nativeModel.state != .installed {
            let download = nativeModel.install()
            if category == .llm || decisionSelection != nil { useAfterInstall = download }
        } else { useModel() }
    }
    private func useModel() {
        if preset.provider == .ollaya, let decisionSelection {
            // Installed decision weights are usable without a provider connection.
            decisionSelection.wrappedValue = "local:\(nativeModel.selectedModelID)"
            dismiss()
        } else { save() }
    }
    private var requiresAPIKey: Bool { preset.requiresAPIKey || usesBedrockProfile }
    private var apiKeyTitle: LocalizedStringKey { requiresAPIKey ? "API Key" : "API Key (Optional)" }
    private var endpointTitle: LocalizedStringKey { requiresEndpoint ? "Gateway URL" : "Gateway URL (Optional)" }
    private var endpointPrompt: String {
        if requiresEndpoint { return "https://api.example.com/v1" }
        return preset.baseURL.isEmpty ? preset.provider.endpoint : preset.baseURL
    }
    private var keepsSavedKey: Bool {
        // Decision picker setup is only offered when the agent found no usable key.
        if decisionSelection != nil { return false }
        guard let existing, existing.provider == preset.provider else { return false }
        let old = existing.baseURL?.isEmpty == false ? existing.baseURL! : existing.provider.endpoint
        let current = resolvedEndpoint.isEmpty ? preset.provider.endpoint : resolvedEndpoint
        return old.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == current.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
    private var keyPrompt: String { keepsSavedKey ? "**********" : "Enter API key" }
    private var canSave: Bool {
        !isSaving && duplicateConnection == nil
            && (!managesLocalModels || nativeModel.category == category && nativeModel.state == .installed)
            && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (!requiresAPIKey || !apiKey.isEmpty || keepsSavedKey)
            && (!requiresEndpoint || !resolvedEndpoint.isEmpty)
            && (!sharedDecisionSetup || connection.sharesOpenAIDecisions)
            && (!usesBedrockProfile || !connection.modelID.isEmpty)
    }
    private var discoveryKey: DiscoveryKey { DiscoveryKey(provider: preset, endpoint: endpoint, apiKey: apiKey, refresh: refreshID) }
    private var connection: ProviderConnection {
        ProviderConnection(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), provider: preset.provider,
                           baseURL: managesLocalModels || resolvedEndpoint.isEmpty ? nil : resolvedEndpoint,
                           modelID: managesLocalModels ? nativeModel.selectedModelID : category == .decision ? preset.provider.decisionModelID : modelID.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    private var duplicateConnection: ProviderConnection? {
        let candidate = connection
        return store.connections.first { saved in
            guard saved.id != candidate.id, saved.provider == candidate.provider else { return false }
            if candidate.provider.isNative { return saved.modelID == candidate.modelID }
            let savedEndpoint = saved.baseURL?.isEmpty == false ? saved.baseURL! : saved.provider.endpoint
            let candidateEndpoint = candidate.baseURL?.isEmpty == false ? candidate.baseURL! : candidate.provider.endpoint
            return savedEndpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                == candidateEndpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
    }
    private func suggestedName(_ base: String) -> String {
        var candidate = base, count = 2
        while store.connections.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(candidate) == .orderedSame }) {
            candidate = "\(base) \(count)"; count += 1
        }
        return candidate
    }
    private func discover() async {
        guard !managesLocalModels && category == .llm else { return }
        let token = UUID()
        activeDiscoveryID = token
        showsModels = false
        isDiscovering = false; discoveryError = nil; discoveryFinished = false; models = []
        guard !usesBedrockProfile else { return }
        guard !requiresAPIKey || !apiKey.isEmpty || keepsSavedKey else {
            if refreshID > 0 { discoveryError = "Enter an API key, then refresh." }; return
        }
        guard !requiresEndpoint || !resolvedEndpoint.isEmpty else {
            if refreshID > 0 { discoveryError = "Enter an endpoint to load models." }; return
        }
        isDiscovering = true
        defer { if activeDiscoveryID == token { isDiscovering = false } }
        do {
            try await Task.sleep(for: .milliseconds(250))
            let discovered = try await store.discoverModels(connection, key: apiKey)
            try Task.checkCancellation()
            guard activeDiscoveryID == token else { return }
            models = DiscoveredAIModel.preferredOrder(discovered, provider: preset.provider); discoveryFinished = true
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, activeDiscoveryID == token else { return }
            discoveryError = error.localizedDescription; discoveryFinished = true
        }
    }
    private func save() {
        guard canSave else { return }
        let saved = connection
        if let existing, existing.provider == .fritz,
           saved.provider != .fritz || saved.modelID != existing.modelID,
           let status = localModels.sessions[existing.modelID]?.status,
           status == .running || status == .starting {
            pendingSave = saved
        } else {
            persist(saved)
        }
    }

    private func persist(_ saved: ProviderConnection) {
        let quantize = saved.provider == .fritz ? kvCacheDraft[saved.modelID] : nil
        isSaving = true; error = nil
        saveTask = Task {
            defer { isSaving = false; saveTask = nil }
            do {
                try await store.save(saved, key: apiKey)
                if let existing, existing.provider == .fritz,
                   saved.provider != .fritz || saved.modelID != existing.modelID {
                    localModels.stop(existing.modelID)
                }
                try Task.checkCancellation()
                if let quantize, let modelIDs = quantizedKVCacheModelIDs {
                    if quantize { modelIDs.wrappedValue.insert(saved.modelID) }
                    else { modelIDs.wrappedValue.remove(saved.modelID) }
                }
                if !saved.provider.isNative, saved.category == .decision || sharedDecisionSetup {
                    decisionSelection?.wrappedValue = "remote:\(saved.id.uuidString.lowercased())"
                }
                apiKey = ""; onSaved?(saved); dismiss()
            } catch is CancellationError {
            } catch { self.error = error.localizedDescription }
        }
    }
}

enum ModelReleaseSort: String, CaseIterable {
    case defaultOrder
    case newest = "Newest Release First"
    case oldest = "Oldest Release First"

    func sorted<Model>(_ models: [Model], date: (Model) -> String?) -> [Model] {
        guard self != .defaultOrder else { return models }
        return models.map { (model: $0, date: date($0)) }.sorted {
            guard let left = $0.date else { return false }
            guard let right = $1.date else { return true }
            return self == .newest ? left > right : left < right
        }.map(\.model)
    }
}

struct ModelReleaseSortMenu: View {
    @Binding var sort: ModelReleaseSort
    let defaultTitle: String

    var body: some View {
        Menu {
            Picker("Sort Models", selection: $sort) {
                Text(defaultTitle).tag(ModelReleaseSort.defaultOrder)
                Text(ModelReleaseSort.newest.rawValue).tag(ModelReleaseSort.newest)
                Text(ModelReleaseSort.oldest.rawValue).tag(ModelReleaseSort.oldest)
            }
        } label: {
            Label("Sort Models", systemImage: "arrow.up.arrow.down")
        }
        .help("Sort Models")
    }
}

struct ProviderModelsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let models: [DiscoveredAIModel]
    let recentModelIDs: [String]
    let connectionID: UUID?
    var title = "Models"
    var provider: AIProviderPreset?
    var releaseDate: ((String) -> String?)?
    var capabilities: ((String) -> [String])?
    @State private var searchText = ""
    @State private var sort: ModelReleaseSort = .defaultOrder
    @State private var listHeight: CGFloat = 340

    var body: some View {
        let matches = filteredModels
        let recent = sort == .defaultOrder ? recentModels(in: matches) : []
        FritzDialog(separatesActions: true) {
            HStack(spacing: 12) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .lineLimit(1)
                    .help(title)
                Spacer(minLength: 0)
                FritzSearchField("Search Models", text: $searchText)
                    .frame(width: 200)
                if releaseDate != nil {
                    ModelReleaseSortMenu(sort: $sort, defaultTitle: "Provider Order")
                        .labelStyle(.iconOnly)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 24)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if recent.isEmpty {
                        rows(sort.sorted(matches) { releaseDate?($0.id) })
                    } else {
                        let recentIDs = Set(recent.map(\.id))
                        let others = matches.filter { !recentIDs.contains($0.id) }
                        sectionTitle("Recent")
                        rows(recent)
                        if !others.isEmpty {
                            sectionTitle("Other Models").padding(.top, 12)
                            rows(others)
                        }
                    }
                }
                .padding(.horizontal, 24)
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                min(max(geometry.contentSize.height.rounded(.up), 150), 340)
            } action: { _, height in
                // Keep the sheet steady as the search results change.
                if searchText.isEmpty { listHeight = height }
            }
            .frame(height: listHeight)
            .overlay {
                if matches.isEmpty { ContentUnavailableView.search(text: searchText) }
            }
        } actions: {
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(.top, 12)
        .frame(width: 520)
        .fritzFittedSheet()
    }

    private var filteredModels: [DiscoveredAIModel] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return models }
        return models.filter {
            $0.displayName.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query)
                || guidance(for: $0)?.details.localizedCaseInsensitiveContains(query) == true
        }
    }

    private func recentModels(in matches: [DiscoveredAIModel]) -> [DiscoveredAIModel] {
        guard let connectionID else { return [] }
        let prefix = "connection:\(connectionID.uuidString):"
        return recentModelIDs.compactMap { recentID in
            guard recentID.hasPrefix(prefix) else { return nil }
            let modelID = String(recentID.dropFirst(prefix.count))
            return matches.first { $0.id == modelID }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
            .padding(.vertical, 4)
    }

    private func guidance(for model: DiscoveredAIModel) -> ModelGuidance? {
        provider.map { .lookup($0, modelID: model.id) }
    }

    private func rows(_ models: [DiscoveredAIModel]) -> some View {
        ForEach(models) { model in
            if model.id != models.first?.id { Divider() }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(model.displayName).font(.body.weight(.medium))
                    Spacer(minLength: 12)
                    if let date = releaseDate?(model.id) {
                        Text("Released \(date)").monospacedDigit().foregroundStyle(.secondary).fixedSize()
                    }
                }
                if model.id != model.displayName {
                    Text(model.id).fontDesign(.monospaced).foregroundStyle(.secondary)
                }
                if let guidance = guidance(for: model) {
                    if let description = guidance.description { Text(description) }
                    if let summary = guidance.reasoningSummary { Text(summary).foregroundStyle(.secondary) }
                }
                if let context = model.context, context.windowTokens != nil || context.effectiveWindowTokens != nil
                    || context.inputTokens != nil || context.outputTokens != nil {
                    Text(context.summary).foregroundStyle(.secondary)
                }
                if let tags = capabilities?(model.id), !tags.isEmpty {
                    Text(tags.joined(separator: " · ")).foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            .textSelection(.enabled)
            .padding(.vertical, 9)
        }
    }
}

private struct DiscoveryKey: Hashable {
    let provider: AIProviderPreset
    let endpoint: String
    let apiKey: String
    let refresh: Int
}
