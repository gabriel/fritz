import Fritz
import SwiftUI

public enum ModelsLocation: String, CaseIterable, Identifiable {
    case local, remote
    public var id: Self { self }
    public var title: String { self == .local ? "Local Models" : "Remote Models" }
    public func contains(_ model: ChatModelOption) -> Bool {
        AIProviderCategory.local.contains(model.displayProvider) == (self == .local)
    }
}

/// A remote model used by a chat tool, with setup and credentials owned by the host.
public struct RemoteToolProvider: Identifiable {
    public let id: String
    public let name: String
    public let models: String
    public let capabilities: [String]
    public let status: String
    let setup: @MainActor () -> Void

    public init(id: String, name: String, models: String, capabilities: [String], status: String,
                setup: @escaping @MainActor () -> Void) {
        self.id = id
        self.name = name
        self.models = models
        self.capabilities = capabilities
        self.status = status
        self.setup = setup
    }

    func matches(_ query: String, category: AIModelCategory?, requiredCapabilities: Set<String>) -> Bool {
        guard category == nil, requiredCapabilities.isSubset(of: capabilities) else { return false }
        let terms = [name, models] + capabilities + (capabilities.contains("Text to Speech") ? ["TTS"] : [])
        let text = terms.joined(separator: " ")
        return query.split { $0.isWhitespace || $0 == "-" }.allSatisfy { text.localizedStandardContains(String($0)) }
    }
}

/// One catalog list per location. Catalog membership never implies readiness.
public struct ModelsCatalogView: View {
    @Environment(\.openURL) private var openURL
    @Bindable private var store: ModelsStore
    @Bindable private var runtime: ModelsLocalRuntime
    let location: ModelsLocation
    let toolProviders: [RemoteToolProvider]
    @Binding private var decisionFilterRequest: UUID?
    let automaticContextFits: [Bool: [String: UInt32]]
    let chatModel: LocalModelStatus?
    let quantizedKVCacheModelIDs: Binding<Set<String>>?
    let modelSettingsError: String?
    let onUseModel: ((ChatModelOption) -> Void)?
    @State private var query = ""
    @State private var remoteSortOrder: [RemoteProviderSort] = []
    @State private var category: AIModelCategory?
    @AppStorage("localModels.kind") private var localKind: OllamaModelListing.Kind?
    @AppStorage("localModels.source") private var localSource: LocalSource = .fritz
    @State private var localReset: UUID?
    @State private var requiredCapabilities: Set<String> = []
    @State private var inventoryRevision = 0
    @State private var installedDecisionIDs: Set<String>?
    @State private var decisionInventoryError: String?
    @State private var selection: String?
    @State private var localSelection: String?
    @State private var localTarget: ((ChatModelOption) -> Void)?
    @State private var editingConnection: ProviderConnection?
    @State private var ollamaDetails: OllamaModelListing?
    @State private var providerSetup: RemoteProviderRow?
    @State private var providerModels: RemoteProviderRow?
    @State private var showsCustomSetup = false
    @State private var showsImport = false
    @State private var showsHuggingFaceImport = false
    @State private var providerExport: ProviderConnection?
    @State private var editorExport: ProviderConnection?
    @State private var removing: ProviderConnection?

    public init(store: ModelsStore, runtime: ModelsLocalRuntime, location: ModelsLocation,
                toolProviders: [RemoteToolProvider] = [],
                decisionFilterRequest: Binding<UUID?> = .constant(nil),
                automaticContextFits: [Bool: [String: UInt32]] = [:],
                chatModel: LocalModelStatus? = nil,
                quantizedKVCacheModelIDs: Binding<Set<String>>? = nil, modelSettingsError: String? = nil,
                onUseModel: ((ChatModelOption) -> Void)? = nil) {
        self.store = store; self.runtime = runtime; self.location = location
        self.toolProviders = toolProviders
        self._decisionFilterRequest = decisionFilterRequest
        self.automaticContextFits = automaticContextFits
        self.chatModel = chatModel
        self.quantizedKVCacheModelIDs = quantizedKVCacheModelIDs
        self.modelSettingsError = modelSettingsError
        self.onUseModel = onUseModel
    }

    // Keep the chat that owned the selection even if another window
    // becomes active while this row is open or its weights download.
    private var selectedLocalID: Binding<String?> {
        Binding(get: { localSelection }, set: { id in
            guard localSelection != id else { return }
            localSelection = id
            localTarget = id == nil ? nil : onUseModel
        })
    }

    private enum LocalSource: String {
        case all, fritz, ollama
    }

    private func isDownloaded(_ model: ChatModelOption) -> Bool? {
        if model.category == .decision { return installedDecisionIDs?.contains(model.modelID) }
        guard runtime.hasCheckedInventory else { return nil }
        return runtime.installedIDs.contains(model.modelID)
    }

    private var localCatalog: some View {
        let descriptors = Dictionary(uniqueKeysWithValues: store.nativeModelCatalog.map { ($0.id, $0) })
        let sessions = runtime.sessions
        let models = store.availableModels.filter {
            ModelsLocation.local.contains($0) && (localKind == nil || localKind?.category == $0.category)
                && (localSource != .ollama || descriptors[$0.modelID]?.isFromOllama == true)
        }
        let listings = NativeModelDescriptor.standaloneOllamaListings.filter {
            localSource != .fritz && (localKind == nil || $0.kind == localKind)
        }
        let capabilities = Set(store.nativeModelCatalog.flatMap(\.catalogCapabilities)
                               + NativeModelDescriptor.standaloneOllamaListings.flatMap(\.catalogCapabilities))
        // Read each observable status before the list asks for the visible cells.
        let rows = models.map { model in
            let id = model.modelID
            let descriptor = descriptors[id]
            let live = model.provider == .fritz && chatModel?.id == id ? chatModel : nil
            let running = sessions[id]?.status == .running || live?.phase == .running || live?.phase == .loaded
            let status = live?.title ?? (running ? ModelsRuntimeSession.Status.running.title : self.status(model))
            let kind: OllamaModelListing.Kind = model.category == .decision ? .decision : .llm
            let cache = model.provider == .fritz ? LocalModelRow.Cache(
                quantized: quantizedKVCacheModelIDs?.wrappedValue.contains(id) == true, active: live?.memory,
                standardFit: automaticContextFits[false]?[id], quantizedFit: automaticContextFits[true]?[id]
            ) : nil
            return LocalModelRow(id: model.id, name: model.displayName, kind: kind.rawValue,
                help: [id, model.guidance.details].joined(separator: "\n"),
                searchTerms: descriptor?.ollamaListing?.searchTerms ?? [descriptor?.family ?? model.displayProvider.displayName],
                descriptor: descriptor, status: status, isRunning: running, installed: isDownloaded(model),
                context: model.context, isChat: kind == .llm, cache: cache,
                download: store.modelDownloads[id]?.catalogDownload)
        }
        return LocalModelsCatalog(
            rows: rows + listings.map(\.catalogRow), selection: selectedLocalID, capabilities: capabilities,
            allowsDownloadFilters: localSource != .ollama,
            clearHostFilters: localKind != nil || localSource != .all ? { localKind = nil; localSource = .all } : nil,
            resetID: localReset, importStatus: store.huggingFaceImport.selectedFile.flatMap { store.modelDownloads[$0.id]?.activeStatus },
            importModel: { showsHuggingFaceImport = true },
            isRefreshingCatalog: store.modelCatalog.isRefreshing,
            refreshCatalog: {
                await store.modelCatalog.refresh(manual: true)
                return store.modelCatalog.error
            }
        ) {
            HStack(spacing: 6) {
                ModelPickerFilterButton(title: "Local", isSelected: localSource == .fritz) {
                    localSource = localSource == .fritz ? .all : .fritz
                }
                .help("Filter Fritz-managed models")
                ModelPickerFilterButton(title: "Ollama", isSelected: localSource == .ollama) {
                    localSource = localSource == .ollama ? .all : .ollama
                }
                .help("Filter Ollama-sourced models and Library listings")
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Source")
            .padding(.trailing, 12)
        } kinds: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    ForEach(OllamaModelListing.Kind.allCases, id: \.self) { kind in
                        ModelPickerFilterButton(title: kind.filterTitle, isSelected: localKind == kind) {
                            localKind = localKind == kind ? nil : kind
                        }
                    }
                }
                .fixedSize()
                Picker("Model Type", selection: $localKind) {
                    Text("All Types").tag(nil as OllamaModelListing.Kind?)
                    ForEach(OllamaModelListing.Kind.allCases, id: \.self) { kind in
                        Text(kind.filterTitle).tag(Optional(kind))
                    }
                }
                .labelsHidden().fixedSize()
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Model Type")
        } actions: { id in
            if let model = models.first(where: { $0.id == id }) {
                if let listing = descriptors[model.modelID]?.ollamaListing {
                    Button("Ollama Details…") { ollamaDetails = listing }
                }
                if let transfer = store.modelDownloads[model.modelID], transfer.isDownloading {
                    Button("Stop Download") { transfer.stopDownload() }
                }
                if let connectionID = model.connectionID,
                   let connection = store.connections.first(where: { $0.id == connectionID }) {
                    Button("Edit Connection…") { editingConnection = connection }
                    Button("Remove Connection…", role: .destructive) { removing = connection }
                }
            }
        } details: { id in
            if let model = models.first(where: { $0.id == id }), descriptors[model.modelID] != nil {
                ModelsProviderEditor(store: store, localModels: runtime, existing: store.setupConnection(for: model),
                                     initialModel: model, providerOptions: [model.displayProvider],
                                     quantizedKVCacheModelIDs: quantizedKVCacheModelIDs, inlineSetup: true) { [localTarget] saved in
                    guard localSelection == id, model.category == .llm, saved.category == .llm else { return }
                    localTarget?(ChatModelOption(connection: saved,
                        model: DiscoveredAIModel(id: saved.modelID, displayName: model.displayName)))
                    selectedLocalID.wrappedValue = nil
                }
            } else if let listing = listings.first(where: { $0.rowID == id }) {
                VStack(alignment: .leading, spacing: 6) {
                    if let description = listing.description { Text(description) }
                    Text(listing.capabilitySummary).foregroundStyle(.secondary)
                    FritzButton("Ollama Details…") { ollamaDetails = listing }
                }
            } else {
                Text("This model is no longer available in the local catalog.").foregroundStyle(.secondary)
            }
        }
        .task(id: inventoryRevision) { await refreshInventory() }
    }

    private func remoteTags(_ model: ChatModelOption) -> [String] {
        let info = store.modelCatalog.metadata(provider: model.provider, modelID: model.modelID) ?? [:]
        var tags: [String] = []
        if info["reasoning"] == .bool(true) { tags.append("Reasoning") }
        if info["tool_call"] == .bool(true) { tags += ["Tools", "Native tools"] }
        if model.provider == .openRouter, info["tool_call"] == .bool(false),
           info["structured_output"] == .bool(true),
           case let .object(modes) = info["modalities"], case let .array(outputs) = modes["output"],
           outputs.contains(.string("text")) {
            let url = store.connections.first { $0.id == model.connectionID }?.baseURL ?? ""
            if url.isEmpty || url == "https://openrouter.ai/api/v1" { tags += ["Tools", "Emulated tools"] }
        }
        if info["structured_output"] == .bool(true) { tags.append("Structured output") }
        if case let .object(modes) = info["modalities"], case let .array(inputs) = modes["input"] {
            if inputs.contains(.string("image")) { tags.append("Vision") }
            if inputs.contains(.string("audio")) { tags.append("Audio") }
        }
        if model.displayName.localizedCaseInsensitiveContains("code")
            || model.displayName.localizedCaseInsensitiveContains("coding") { tags.append("Coding") }
        return tags
    }

    private var connections: [ProviderConnection] {
        store.connections.filter {
            AIProviderCategory.local.contains(AIProviderPreset.matching(provider: $0.provider, baseURL: $0.baseURL)) == (location == .local)
        }
    }

    struct RemoteProviderRow: Identifiable {
        let id: String
        let name: String
        let preset: AIProviderPreset?
        let toolProvider: RemoteToolProvider?
        let connection: ProviderConnection?
        let models: [ChatModelOption]
        let modelNames: String
        let latestRelease: String?
        let status: String

        init(tool: RemoteToolProvider) {
            id = "tool:\(tool.id)"
            name = tool.name
            preset = nil
            toolProvider = tool
            connection = nil
            models = []
            modelNames = tool.models
            latestRelease = nil
            status = tool.status
        }

        init(preset: AIProviderPreset, connection: ProviderConnection?, models: [ChatModelOption],
             discoveryErrors: [UUID: String], releaseDate: (String) -> String?) {
            id = connection?.id.uuidString ?? "provider:\(preset.id)"
            name = connection?.name ?? preset.displayName
            self.preset = preset
            toolProvider = nil
            self.connection = connection
            self.models = models
            modelNames = models.map(\.displayName).joined(separator: ", ")
            latestRelease = models.compactMap { releaseDate($0.modelID) }.max()
            status = connection.map {
                if discoveryErrors[$0.id] != nil { return "Needs Setup" }
                return preset == .amazonBedrockRuntime ? "Configured" : "Ready"
            } ?? "Setup Required"
        }
    }

    struct RemoteProviderSort: SortComparator {
        enum Column { case provider, models, released, status }

        let column: Column
        var order: SortOrder = .forward

        func compare(_ lhs: RemoteProviderRow, _ rhs: RemoteProviderRow) -> ComparisonResult {
            switch column {
            case .provider: compareValues(lhs.name, rhs.name, using: { $0.localizedStandardCompare($1) })
            case .models: compareValues(lhs.modelNames, rhs.modelNames, using: { $0.localizedStandardCompare($1) })
            case .released: compareValues(lhs.latestRelease, rhs.latestRelease)
            case .status: compareValues(lhs.status, rhs.status, using: { $0.localizedStandardCompare($1) })
            }
        }
    }

    private var remoteCatalog: (providers: [RemoteProviderRow], capabilities: [String]) {
        guard location == .remote else { return ([], []) }
        // Collect the full set before filtering so every selection stays reversible.
        var capabilities = requiredCapabilities
        let available = store.availableModels.filter { model in
            guard ModelsLocation.remote.contains(model) else { return false }
            let tags = remoteTags(model)
            capabilities.formUnion(tags)
            return requiredCapabilities.isSubset(of: tags)
        }
        let recents = store.recentIDs
        func row(_ preset: AIProviderPreset, connection: ProviderConnection?) -> RemoteProviderRow {
            var candidates = available.filter {
                $0.displayProvider == preset && ($0.connectionID == nil || $0.connectionID == connection?.id)
                    && (category == nil || $0.category == category)
            }
            if preset == .adapter(.openAI), connection?.sharesOpenAIDecisions != false, category != .llm,
               let decision = ModelsStore.decisionCatalog.first(where: { $0.provider == .openAIDecisions }),
               requiredCapabilities.isSubset(of: remoteTags(decision)) {
                candidates.append(decision)
            }
            let ordered = candidates.enumerated().sorted { lhs, rhs in
                let left = recents.firstIndex(of: lhs.element.id) ?? Int.max
                let right = recents.firstIndex(of: rhs.element.id) ?? Int.max
                return left == right ? lhs.offset < rhs.offset : left < right
            }.map(\.element)
            var seen = Set<String>()
            let models = ordered.filter { seen.insert($0.modelID).inserted }
            return RemoteProviderRow(preset: preset, connection: connection, models: models,
                                     discoveryErrors: store.discoveryErrors) { id in
                store.modelCatalog.releaseDate(provider: preset, modelID: id)
            }
        }
        var rows = connections.map { row(AIProviderPreset.matching(provider: $0.provider, baseURL: $0.baseURL), connection: $0) }
        for preset in AIProviderPreset.allCases where AIProviderCategory.remote.contains(preset) {
            guard preset.provider != .openAIDecisions else { continue }
            let configured = preset == .adapter(.openAI)
                ? connections.contains(where: \.sharesOpenAIDecisions)
                : rows.contains { $0.preset == preset }
            if !configured { rows.append(row(preset, connection: nil)) }
        }
        var matching = rows.filter { row in
            (requiredCapabilities.isEmpty || !row.models.isEmpty)
                && (category == nil || row.preset?.category == category || !row.models.isEmpty) && (query.isEmpty
                || row.name.localizedStandardContains(query)
                || row.preset?.displayName.localizedStandardContains(query) == true
                || row.models.contains { $0.displayName.localizedStandardContains(query) || $0.modelID.localizedStandardContains(query) })
        }
        for tool in toolProviders {
            capabilities.formUnion(tool.capabilities)
            if tool.matches(query, category: category, requiredCapabilities: requiredCapabilities) {
                matching.append(RemoteProviderRow(tool: tool))
            }
        }
        return (remoteSortOrder.isEmpty ? matching : matching.sorted(using: remoteSortOrder), capabilities.sorted())
    }

    private func setUpProvider(_ row: RemoteProviderRow) {
        if let tool = row.toolProvider { tool.setup() }
        else { providerSetup = row }
    }

    private func remoteProviderTable(_ rows: [RemoteProviderRow]) -> some View {
        Table(rows, selection: $selection, sortOrder: $remoteSortOrder) {
            TableColumn("Provider", sortUsing: RemoteProviderSort(column: .provider)) { row in
                Text(row.name).lineLimit(1).truncationMode(.tail)
            }.width(min: 160, ideal: 200, max: 240)
            TableColumn("Models", sortUsing: RemoteProviderSort(column: .models)) { row in
                Text(row.modelNames).lineLimit(1).truncationMode(.tail)
                    .help(row.toolProvider?.models ?? row.models.map { model in
                        let context = model.context?.summary ?? "Context limit unknown"
                        let date = store.modelCatalog.releaseDate(provider: model.displayProvider, modelID: model.modelID)
                        let tags = remoteTags(model).filter { $0 != "Tools" }.map { " · " + $0 }.joined()
                        return "\(model.displayName) · \(context)" + tags + (date.map { " · Released \($0)" } ?? "")
                    }.joined(separator: "\n"))
            }.width(min: 180, max: .infinity)
            TableColumn("Latest Model Release", sortUsing: RemoteProviderSort(column: .released, order: .reverse)) { row in
                Text(row.latestRelease ?? "—").monospacedDigit().foregroundStyle(.secondary)
            }.width(158)
            TableColumn("Status", sortUsing: RemoteProviderSort(column: .status)) { row in
                Text(row.status).foregroundStyle(.secondary)
            }.width(130)
        }
        .scrollIndicators(.never, axes: .horizontal)
        .accessibilityLabel("Remote Providers")
        .contextMenu(forSelectionType: String.self) { ids in
            if let row = rows.first(where: { ids.contains($0.id) }) {
                if row.toolProvider == nil {
                    Button("Show Models…") { providerModels = row }.disabled(row.models.isEmpty)
                }
                Button("Set Up Provider…") { setUpProvider(row) }
                if let connection = row.connection {
                    Button("Export Provider…", systemImage: "square.and.arrow.up") { providerExport = connection }
                }
                let weights = Set(row.models.compactMap { store.modelCatalog.huggingFaceWeightsURL(for: $0) })
                ForEach(weights.sorted(by: { $0.absoluteString < $1.absoluteString }), id: \.self) { url in
                    Button("\(url.lastPathComponent) Weights on Hugging Face") { openURL(url) }
                }
                if let connection = row.connection {
                    Button("Remove Connection…", role: .destructive) { removing = connection }
                }
            }
        } primaryAction: { ids in
            if let row = rows.first(where: { ids.contains($0.id) }) { setUpProvider(row) }
        }
    }

    private func remoteFilters(capabilities: [String]) -> some View {
        HStack(alignment: .top, spacing: 0) {
            WrappingHStackLayout(spacing: 6) {
                ForEach(capabilities, id: \.self) { tag in
                    ModelPickerFilterButton(title: tag, isSelected: requiredCapabilities.contains(tag)) {
                        requiredCapabilities.formSymmetricDifference([tag])
                    }
                    .help("Filter by all selected capabilities.")
                }
                if category != nil || !requiredCapabilities.isEmpty {
                    Button("Clear") {
                        category = nil
                        requiredCapabilities.removeAll()
                    }
                    .buttonStyle(.borderless)
                    .frame(height: 26)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.trailing, 8)

            HStack(spacing: 6) {
                ForEach(AIModelCategory.allCases) { type in
                    ModelPickerFilterButton(title: type.title, isSelected: category == type) {
                        category = category == type ? nil : type
                    }
                }
            }
            .fixedSize()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Model Type")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { Divider().accessibilityHidden(true) }
    }

    private var remoteModels: some View {
        let (providers, capabilities) = remoteCatalog
        let selectedProvider = providers.first { $0.id == selection }
        return VStack(spacing: 0) {
            remoteFilters(capabilities: capabilities)
            remoteProviderTable(providers)
        }
        .navigationTitle(location.title)
        .searchable(text: $query, placement: .toolbar, prompt: "Search Providers")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("New Remote Model…", systemImage: "plus") { showsCustomSetup = true }
                    .help("New Remote Model…")
                Button("Set Up Provider…", systemImage: "pencil") {
                    if let selectedProvider { setUpProvider(selectedProvider) }
                }
                .disabled(selectedProvider == nil)
                .help("Set Up Provider…")
                Button("Import…", systemImage: "square.and.arrow.down") { showsImport = true }
                    .help("Import Providers…")
            }
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            if location == .local { localCatalog }
            else { remoteModels }
            if let error = store.error ?? (location == .local ? modelSettingsError : nil) {
                Text(error).foregroundStyle(.red).textSelection(.enabled).padding()
            }
            if location == .local, let error = runtime.error ?? decisionInventoryError {
                HStack {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                    Button("Retry") { inventoryRevision += 1 }
                }.padding()
            }
        }
        .onChange(of: decisionFilterRequest, initial: true) {
            if decisionFilterRequest != nil {
                requiredCapabilities.removeAll()
                if location == .local { localKind = .decision; localReset = decisionFilterRequest }
                else { category = .decision }
                selection = nil
                decisionFilterRequest = nil
            }
        }
        .sheet(item: $editingConnection, onDismiss: { inventoryRevision += 1 }) { connection in
            ModelsProviderEditor(store: store, localModels: runtime, existing: connection,
                                 providerOptions: [.adapter(connection.provider)],
                                 quantizedKVCacheModelIDs: quantizedKVCacheModelIDs)
        }
        .onChange(of: store.modelDownloads.completedDownloads) {
            if location == .local { inventoryRevision += 1 }
        }
        .sheet(item: $ollamaDetails) { listing in
            OllamaListingDetails(listing: listing, store: store) { ollamaDetails = nil }
        }
        .sheet(item: $providerModels) { row in
            if let preset = row.preset {
                ProviderModelsSheet(
                    models: row.models.map { DiscoveredAIModel(id: $0.modelID, displayName: $0.displayName, context: $0.context) },
                    recentModelIDs: store.recentIDs, connectionID: row.connection?.id, title: row.name, provider: preset,
                    releaseDate: row.latestRelease == nil ? nil : { store.modelCatalog.releaseDate(provider: preset, modelID: $0) },
                    capabilities: { id in row.models.first { $0.modelID == id }.map { remoteTags($0).filter { $0 != "Tools" } } ?? [] }
                )
            }
        }
        .sheet(item: $providerSetup) { row in
            ModelsProviderEditor(store: store, localModels: runtime, existing: row.connection,
                                 initialPreset: row.preset, remoteOnly: true, exportSelection: $editorExport)
                .sheet(item: $editorExport) { ProviderExportSheet(store: store, connection: $0) }
        }
        .sheet(isPresented: $showsCustomSetup) {
            ModelsProviderEditor(store: store, localModels: runtime, existing: nil, remoteOnly: true)
        }
        .sheet(isPresented: $showsImport) { ConfigurationTransferSheet(store: store) }
        .sheet(isPresented: $showsHuggingFaceImport) { HuggingFaceImportSheet(store: store) }
        .sheet(item: $providerExport) { ProviderExportSheet(store: store, connection: $0) }
        .confirmationDialog("Remove this connection?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        )) {
            Button("Remove Connection", role: .destructive) {
                guard let connection = removing else { return }
                removing = nil
                Task {
                    await store.remove(connection)
                    if connection.provider == .fritz && !store.connections.contains(where: { $0.id == connection.id }) {
                        runtime.stop(connection.modelID)
                    }
                }
            }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: { Text("All models using this connection will need setup again.") }
        .task { await store.refresh() }
    }

    private func refreshInventory() async {
        async let decisions: Void = refreshDecisionInventory()
        await runtime.refresh()
        await decisions
    }

    private func refreshDecisionInventory() async {
        do {
            let inventory = try await LocalModelInventory.load("decisionModels.list", from: store.agent)
            guard !Task.isCancelled else { return }
            installedDecisionIDs = inventory.installedIDs
            decisionInventoryError = nil
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            installedDecisionIDs = nil
            decisionInventoryError = error.localizedDescription
        }
    }

    private func status(_ model: ChatModelOption) -> String? {
        if let id = model.connectionID {
            return store.discoveryErrors[id] == nil ? "Ready" : "Needs Setup"
        }
        if isDownloaded(model) != nil { return nil }
        return (model.category == .decision ? decisionInventoryError : runtime.error) == nil
            ? "Checking…" : "Unavailable"
    }
}

private struct OllamaListingDetails: View {
    let listing: OllamaModelListing
    let store: ModelsStore
    let close: () -> Void
    @State private var requestID: String?
    @State private var status: String?
    @State private var progress: Double?
    @State private var error: String?
    @State private var installed: Bool?
    @State private var cancelling = false
    @State private var statusCheck = 0

    private var modelID: String { "\(listing.id):\(listing.referenceVariant?.tag ?? "latest")" }

    private struct InstallationStatus: Decodable {
        let installed: Bool
    }

    var body: some View {
        FritzDialog(listing.name, separatesActions: true) {
            VStack(alignment: .leading, spacing: 14) {
                let tag = listing.referenceVariant?.tag ?? "latest"
                if let summary = ModelGuidance.lookup(.adapter(.ollama), modelID: "\(listing.id):\(tag)").reasoningSummary {
                    Text(summary).fixedSize(horizontal: false, vertical: true)
                }
                if let description = listing.description {
                    Text(description).fixedSize(horizontal: false, vertical: true)
                }
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    detail("Model ID", listing.id)
                    detail("Family", listing.family)
                    if let date = listing.releaseDate { detail("Released", date) }
                    detail("Type", listing.kind.rawValue)
                    detail("Source", "Ollama Library")
                    detail("Variant", listing.referenceVariant?.tag ?? "Unlisted")
                    detail("Capabilities", listing.capabilities.isEmpty ? "Unlisted" : listing.capabilitySummary)
                    if let inputs = listing.referenceVariant?.inputs, !inputs.isEmpty {
                        detail("Inputs", inputs.joined(separator: ", "))
                    }
                    detail("Download size", listing.libraryDownloadSize)
                    detail("RAM", listing.libraryMemoryDetails)
                    detail("Context", listing.libraryContextDetails)
                    detail("KV cache", listing.libraryCacheDetails)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if requestID != nil {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .accessibilityLabel("Ollama download progress")
                }
                if let status { Text(status).foregroundStyle(.secondary) }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .textSelection(.enabled)
            .padding(.horizontal, 24)
        } actions: {
            Link("Open on Ollama", destination: listing.url)
                .buttonStyle(FritzButtonStyle())
            if let requestID {
                Button("Cancel Download") {
                    cancelling = true
                    status = "Cancelling…"
                    store.agent.cancel(requestID, waitForCompletion: true)
                }
                .disabled(cancelling)
                .keyboardShortcut(.cancelAction)
            } else {
                Button("Close", action: close)
                    .keyboardShortcut(.cancelAction)
                if installed == false {
                    Button("Install in Ollama") {
                        error = nil
                        progress = nil
                        status = "Connecting to Ollama on this Mac…"
                        requestID = UUID().uuidString
                    }
                    .buttonStyle(FritzButtonStyle(.primary))
                } else if installed == nil, error != nil {
                    Button("Retry") {
                        statusCheck += 1
                    }
                }
            }
        }
        .padding(.top, 12)
        .frame(width: 500)
        .fritzFittedSheet()
        .task(id: statusCheck) { await checkInstallation() }
        .task(id: requestID) {
            if let requestID { await install(requestID) }
        }
    }

    private func checkInstallation() async {
        error = nil
        status = "Checking Ollama on this Mac…"
        do {
            let result = try await store.agent.request("ollamaModels.status", params: ["modelId": modelID],
                                                       as: InstallationStatus.self)
            try Task.checkCancellation()
            installed = result.installed
            status = result.installed ? "Installed in Ollama." : nil
        } catch {
            guard !Task.isCancelled else { return }
            status = nil
            self.error = error.localizedDescription
        }
    }

    private func install(_ id: String) async {
        let agent = store.agent
        defer {
            requestID = nil
            cancelling = false
        }
        do {
            if cancelling { throw CancellationError() }
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                for try await data in agent.stream(method: "ollamaModels.install", params: ["modelId": modelID], id: id) {
                    try Task.checkCancellation()
                    let event = try JSONDecoder().decode(AgentEvent.self, from: data)
                    if event.type == "result" { return }
                    if event.type == "progress", !cancelling {
                        status = event.message
                        progress = event.progress
                    }
                }
                try Task.checkCancellation()
                throw AgentFailure(message: "Ollama did not confirm the installation. Try again.")
            } onCancel: {
                Task { @MainActor in agent.cancel(id) }
            }
            installed = true
            status = "Installed in Ollama."
        } catch is CancellationError {
            status = "Download cancelled."
        } catch {
            status = nil
            self.error = error.localizedDescription
        }
        if installed == true { await store.refresh() }
    }

    private func detail(_ label: String, _ value: String) -> some View {
        GridRow(alignment: .top) {
            Text(label).foregroundStyle(.secondary)
            Text(value).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private func ollamaSizeInBytes(_ size: String) -> Double? {
    let parts = size.split(separator: " ")
    guard parts.count == 2, let amount = Double(parts[0]) else { return nil }
    switch parts[1] {
    case "KB": return amount * 1_000
    case "MB": return amount * 1_000_000
    case "GB": return amount * 1_000_000_000
    case "TB": return amount * 1_000_000_000_000
    default: return nil
    }
}

private extension OllamaModelListing {
    var rowID: String { "ollama:\(id)" }

    var searchTerms: [String] {
        [id, name, family, kind.rawValue, description, capabilitySummary].compactMap { $0 }
    }

    var catalogRow: LocalModelRow {
        LocalModelRow(id: rowID, name: name, kind: kind.rawValue, family: family,
                      help: [id, description].compactMap { $0 }.joined(separator: "\n"),
                      searchTerms: searchTerms, capabilities: catalogCapabilities,
                      releaseDate: releaseDate, status: "Ollama Library",
                      reference: .init(
                        download: .init(libraryDownloadSize, libraryDownloadDetails,
                                        referenceVariant?.downloadSizes.first.flatMap(ollamaSizeInBytes)),
                        memory: .init(libraryMemoryEstimate, libraryMemoryDetails, libraryMemoryBytes),
                        context: .init(libraryContextWindow, libraryContextDetails, libraryContextTokens.map(Double.init))))
    }

    var libraryDownloadSize: String {
        guard let sizes = referenceVariant?.downloadSizes, let first = sizes.first else { return "—" }
        guard sizes.count > 1, let last = sizes.last else { return first }
        let lower = first.split(separator: " ", maxSplits: 1)
        if lower.count == 2, last.hasSuffix(" \(lower[1])") { return "\(lower[0])–\(last)" }
        return "\(first)–\(last)"
    }

    var libraryDownloadDetails: String {
        guard let variant = referenceVariant else { return "Ollama did not publish a download size." }
        return "\(libraryDownloadSize) for \(id):\(variant.tag) on Ollama."
    }

    var libraryMemoryBytes: Double? {
        referenceVariant?.downloadSizes.last.flatMap(ollamaSizeInBytes)
    }

    var libraryMemoryEstimate: String {
        guard let bytes = libraryMemoryBytes else { return "—" }
        return compactRAM(bytes / 1_073_741_824)
    }

    var libraryMemoryDetails: String {
        guard let size = referenceVariant?.downloadSizes.last else { return "Unlisted" }
        return "About \(size) for model weights, estimated from the download size. Runtime overhead varies."
    }

    var libraryContextWindow: String { referenceVariant?.contextWindow ?? "—" }

    var libraryContextTokens: UInt64? {
        guard let tokens = referenceVariant?.contextWindow else { return nil }
        switch tokens.last {
        case "K": return UInt32(tokens.dropLast()).map { UInt64($0) * 1_000 }
        case "M": return UInt32(tokens.dropLast()).map { UInt64($0) * 1_000_000 }
        default: return UInt64(tokens)
        }
    }

    var libraryContextDetails: String {
        guard let variant = referenceVariant, let context = variant.contextWindow else {
            return "Ollama did not publish a context limit."
        }
        return "\(context) tokens supported by the \(variant.tag) tag. The allocated context depends on Ollama settings."
    }

    var libraryCacheDetails: String {
        kind == .embedding ? "Not applicable to embeddings." : "Managed by the Ollama runtime."
    }
}

private extension OllamaModelListing.Kind {
    var filterTitle: String {
        switch self {
        case .embedding: "Embeddings"
        default: category?.title ?? rawValue
        }
    }
}
