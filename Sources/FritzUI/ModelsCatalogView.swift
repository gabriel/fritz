import Fritz
import SwiftUI
import UniformTypeIdentifiers

public enum ModelsLocation: String, CaseIterable, Identifiable {
    case local, remote
    public var id: Self { self }
    public var title: String { self == .local ? "Local Models" : "Remote Models" }
    public func contains(_ model: ChatModelOption) -> Bool {
        AIProviderCategory.local.contains(model.displayProvider) == (self == .local)
    }
}

/// One catalog list per location. Catalog membership never implies readiness.
public struct ModelsCatalogView: View {
    @Bindable private var store: ModelsStore
    @Bindable private var runtime: ModelsLocalRuntime
    let location: ModelsLocation
    let automaticContextFits: [Bool: [String: UInt32]]
    let quantizedKVCacheModelIDs: Binding<Set<String>>?
    let modelSettingsError: String?
    let onUseModel: ((ChatModelOption) -> Void)?
    @State private var query = ""
    @State private var category: AIModelCategory?
    @State private var downloadFilter: DownloadFilter = .all
    @State private var runnableOnly = false
    @State private var abliteratedOnly = false
    @State private var scoreFilter: LocalModelScoreFilter = .all
    @State private var ollamaCapability: String?
    @State private var expandedLocalFamilies: Set<String> = []
    @State private var collapsedSearchFamilies: Set<String> = []
    private let hardware = LocalModelHardware.current
    @State private var inventoryRevision = 0
    @State private var installedDecisionIDs: Set<String>?
    @State private var decisionInventoryError: String?
    @State private var selection: String?
    @State private var setup: LocalModelSetup?
    @State private var ollamaDetails: OllamaModelListing?
    @State private var providerSetup: RemoteProviderRow?
    @State private var showsCustomSetup = false
    @State private var showsImport = false
    @State private var showsHuggingFaceImport = false
    @State private var showsGGUFImport = false
    @State private var ggufImport: URL?
    @State private var export: ProviderTextExport?
    @State private var confirmsExport = false
    @State private var removing: ProviderConnection?

    public init(store: ModelsStore, runtime: ModelsLocalRuntime, location: ModelsLocation,
                automaticContextFits: [Bool: [String: UInt32]] = [:],
                quantizedKVCacheModelIDs: Binding<Set<String>>? = nil, modelSettingsError: String? = nil,
                onUseModel: ((ChatModelOption) -> Void)? = nil) {
        self.store = store; self.runtime = runtime; self.location = location
        self.automaticContextFits = automaticContextFits
        self.quantizedKVCacheModelIDs = quantizedKVCacheModelIDs
        self.modelSettingsError = modelSettingsError
        self.onUseModel = onUseModel
    }

    private struct LocalModelSetup: Identifiable {
        let model: ChatModelOption
        let onUseModel: ((ChatModelOption) -> Void)?
        var id: String { model.id }
    }

    private func presentSetup(for model: ChatModelOption) {
        setup = LocalModelSetup(model: model, onUseModel: onUseModel)
    }

    private enum DownloadFilter: String, CaseIterable {
        case all = "All Download States"
        case downloaded = "Downloaded"
        case notDownloaded = "Not Downloaded"
    }

    private func isDownloaded(_ model: ChatModelOption) -> Bool? {
        if model.category == .decision { return installedDecisionIDs?.contains(model.modelID) }
        guard runtime.hasCheckedInventory else { return nil }
        return runtime.installedIDs.contains(model.modelID)
    }

    private func matchesDownloadFilter(_ model: ChatModelOption) -> Bool {
        switch downloadFilter {
        case .all: true
        case .downloaded: isDownloaded(model) == true
        case .notDownloaded: isDownloaded(model) == false
        }
    }

    private struct LocalModelRow: Identifiable {
        let model: ChatModelOption
        let descriptor: NativeModelDescriptor?
        let status: String
        let isRunning: Bool
        var id: String { model.id }
        var family: String { descriptor?.family ?? model.displayProvider.displayName }
    }

    private enum LocalModelTableRow: Identifiable {
        case model(LocalModelRow)
        case family(String, [LocalModelTableRow])
        case ollama(OllamaModelListing)

        var id: String {
            switch self {
            case .model(let row): row.id
            case .family(let name, _): "family:\(name)"
            case .ollama(let listing): "ollama:\(listing.id)"
            }
        }

        var modelRow: LocalModelRow? {
            if case .model(let row) = self { return row }
            return nil
        }

        var family: String {
            switch self {
            case .model(let row): row.family
            case .family(let name, _): name
            case .ollama(let listing): listing.family
            }
        }

        var ollamaListing: OllamaModelListing? {
            if case .ollama(let listing) = self { return listing }
            return modelRow?.descriptor?.ollamaListing
        }
    }

    private var localRows: [LocalModelRow] {
        let descriptors = Dictionary(uniqueKeysWithValues: store.nativeModelCatalog.map { ($0.id, $0) })
        let recents = store.recentIDs
        let sessions = runtime.sessions
        let models = store.availableModels.filter {
            location.contains($0) && (category == nil || $0.category == category)
                && matchesDownloadFilter($0) && (query.isEmpty
                    || $0.displayName.localizedStandardContains(query)
                    || $0.modelID.localizedStandardContains(query)
                    || descriptors[$0.modelID]?.ollamaListing?.capabilitySummary.localizedStandardContains(query) == true
                    || (descriptors[$0.modelID]?.family ?? $0.displayProvider.displayName)
                        .localizedStandardContains(query))
        }
        return models.compactMap { model in
            let descriptor = descriptors[model.modelID]
            guard scoreFilter.includes(descriptor?.benchmarkScore?.points),
                  matchesOllamaCapability(descriptor?.ollamaListing),
                  !runnableOnly || descriptor.map(hardware.canRun) == true,
                  !abliteratedOnly || descriptor?.isAbliterated == true else { return nil }
            // Read observable status while building the rows, before Table renders its cells.
            let isRunning = sessions[model.modelID]?.status == .running
            let status = store.modelDownloads[model.modelID]?.activeStatus
                ?? (isRunning ? ModelsRuntimeSession.Status.running.title : self.status(model))
            return LocalModelRow(model: model, descriptor: descriptor, status: status, isRunning: isRunning)
        }.sorted {
            let left = recents.firstIndex(of: $0.id) ?? Int.max
            let right = recents.firstIndex(of: $1.id) ?? Int.max
            return left < right
        }
    }

    private var ollamaRows: [LocalModelTableRow] {
        guard downloadFilter == .all, scoreFilter == .all,
              !runnableOnly, !abliteratedOnly else { return [] }
        return NativeModelDescriptor.ollamaCatalog.compactMap { listing in
            guard category == nil || listing.kind.category == category,
                  matchesOllamaCapability(listing),
                  query.isEmpty || listing.id.localizedStandardContains(query)
                    || listing.name.localizedStandardContains(query)
                    || listing.family.localizedStandardContains(query)
                    || listing.kind.rawValue.localizedStandardContains(query)
                    || listing.description?.localizedStandardContains(query) == true
                    || listing.capabilitySummary.localizedStandardContains(query) else { return nil }
            return .ollama(listing)
        }
    }

    private func matchesOllamaCapability(_ listing: OllamaModelListing?) -> Bool {
        guard let ollamaCapability else { return true }
        return listing?.capabilities.contains(ollamaCapability) == true
    }

    private func localTableRows(_ rows: [LocalModelTableRow]) -> [LocalModelTableRow] {
        let families = Dictionary(grouping: rows, by: \.family)
        var shownFamilies = Set<String>()
        // Keep the order of each family's first model and the order within it.
        return rows.compactMap { row in
            guard shownFamilies.insert(row.family).inserted, let siblings = families[row.family] else { return nil }
            return .family(row.family, siblings)
        }
    }

    private var selected: ChatModelOption? {
        guard let selection else { return nil }
        return localRows.first { $0.id == selection && isFamilyExpanded($0.family) }?.model
    }

    private func isFamilyExpanded(_ family: String) -> Bool {
        query.isEmpty ? expandedLocalFamilies.contains(family) : !collapsedSearchFamilies.contains(family)
    }

    private func setFamiliesExpanded(_ families: Set<String>, models: [LocalModelTableRow], expanded: Bool) {
        if query.isEmpty {
            if expanded { expandedLocalFamilies.formUnion(families) }
            else { expandedLocalFamilies.subtract(families) }
        } else {
            if expanded { collapsedSearchFamilies.subtract(families) }
            else { collapsedSearchFamilies.formUnion(families) }
        }
        if !expanded, models.contains(where: { $0.id == selection }) { selection = nil }
    }

    private var familyDisclosureMenu: some View {
        let rows = localRows.map(LocalModelTableRow.model) + ollamaRows
        let families = Set(rows.map(\.family))
        return Menu {
            Button("Expand All") { setFamiliesExpanded(families, models: rows, expanded: true) }
                .disabled(!families.contains { !isFamilyExpanded($0) })
            Button("Collapse All") { setFamiliesExpanded(families, models: rows, expanded: false) }
                .disabled(!families.contains(where: isFamilyExpanded))
        } label: {
            Label("Model Family Disclosure", systemImage: "chevron.up.chevron.down")
        }
        .help("Expand or Collapse Model Families")
        .disabled(families.isEmpty)
    }

    private var connections: [ProviderConnection] {
        store.connections.filter {
            AIProviderCategory.local.contains(AIProviderPreset.matching(provider: $0.provider, baseURL: $0.baseURL)) == (location == .local)
        }
    }

    private struct RemoteProviderRow: Identifiable {
        let id: String
        let name: String
        let preset: AIProviderPreset
        let connection: ProviderConnection?
        let models: [ChatModelOption]
        var modelNames: String { models.map(\.displayName).joined(separator: ", ") }
    }

    private var remoteProviders: [RemoteProviderRow] {
        let available = store.availableModels.filter { ModelsLocation.remote.contains($0) }
        let recents = store.recentIDs
        func row(_ preset: AIProviderPreset, connection: ProviderConnection?) -> RemoteProviderRow {
            let candidates = available.filter {
                $0.displayProvider == preset && ($0.connectionID == nil || $0.connectionID == connection?.id)
            }
            let ordered = candidates.enumerated().sorted { lhs, rhs in
                let left = recents.firstIndex(of: lhs.element.id) ?? Int.max
                let right = recents.firstIndex(of: rhs.element.id) ?? Int.max
                return left == right ? lhs.offset < rhs.offset : left < right
            }.map(\.element)
            var seen = Set<String>()
            return RemoteProviderRow(id: connection?.id.uuidString ?? "provider:\(preset.id)",
                                     name: connection?.name ?? preset.displayName, preset: preset,
                                     connection: connection, models: ordered.filter { seen.insert($0.modelID).inserted })
        }
        var rows = connections.map { row(AIProviderPreset.matching(provider: $0.provider, baseURL: $0.baseURL), connection: $0) }
        for preset in AIProviderPreset.allCases where AIProviderCategory.remote.contains(preset) {
            if !rows.contains(where: { $0.preset == preset }) { rows.append(row(preset, connection: nil)) }
        }
        return rows.filter { row in
            (category == nil || row.preset.category == category) && (query.isEmpty
                || row.name.localizedStandardContains(query)
                || row.preset.displayName.localizedStandardContains(query)
                || row.models.contains { $0.displayName.localizedStandardContains(query) || $0.modelID.localizedStandardContains(query) })
        }
    }

    private var selectedProvider: RemoteProviderRow? { remoteProviders.first { $0.id == selection } }

    private var remoteProviderTable: some View {
        Table(remoteProviders, selection: $selection) {
            TableColumn("Provider") { row in
                Text(row.name).lineLimit(1).truncationMode(.tail)
            }.width(240)
            TableColumn("Models") { row in
                Text(row.modelNames).lineLimit(1).truncationMode(.tail).help(row.models.map { "\($0.displayName) · \($0.context?.summary ?? "Context limit unknown")" }.joined(separator: "\n"))
            }.width(min: 240, max: .infinity)
            TableColumn("Status") { row in
                Text(row.connection.map { store.discoveryErrors[$0.id] == nil ? "Ready" : "Needs Setup" } ?? "Setup Required")
                    .foregroundStyle(.secondary)
            }.width(140)
        }
        .scrollIndicators(.never, axes: .horizontal)
        .accessibilityLabel("Remote Providers")
        .contextMenu(forSelectionType: String.self) { ids in
            if let row = remoteProviders.first(where: { ids.contains($0.id) }) {
                Button("Set Up Provider…") { providerSetup = row }
                if let connection = row.connection {
                    Button("Remove Connection…", role: .destructive) { removing = connection }
                }
            }
        } primaryAction: { ids in
            providerSetup = remoteProviders.first { ids.contains($0.id) }
        }
    }

    private var localModelTable: some View {
        let rows = localRows
        let listings = ollamaRows
        let families = localTableRows(rows.map(LocalModelTableRow.model) + listings)
        return Table(of: LocalModelTableRow.self, selection: $selection) {
            TableColumn("Name") { row in
                switch row {
                case .model(let model):
                    Text(model.model.displayName).lineLimit(1).truncationMode(.tail).help(model.model.modelID)
                case .family(let name, _):
                    Label(name, systemImage: "folder").lineLimit(1)
                case .ollama(let listing):
                    Text(listing.name).lineLimit(1).help(listing.id)
                }
            }.width(min: 170, ideal: 180)
            TableColumn("Type") { row in
                if let model = row.modelRow?.model {
                    Text(model.category == .llm ? "LLM" : "Decision")
                } else if case .ollama(let listing) = row {
                    Text(listing.kind == .embedding ? "Embed" : listing.kind.rawValue)
                        .help(listing.kind.rawValue)
                }
            }.width(55)
            TableColumn("Description") { row in
                if case .ollama(let listing) = row {
                    Text(listing.description ?? "—").lineLimit(1)
                        .help(listing.description ?? "Ollama did not publish a description.")
                }
            }.width(min: 125, ideal: 145)
            TableColumn("Capabilities") { row in
                if let listing = row.ollamaListing, !listing.capabilities.isEmpty {
                    Text(listing.capabilitySummary)
                        .lineLimit(1)
                        .help("Capabilities listed by Ollama: \(listing.capabilitySummary)")
                } else if case .ollama = row {
                    Text("—").foregroundStyle(.secondary)
                        .help("Ollama did not list capabilities for this model.")
                }
            }.width(min: 95, ideal: 102)
            TableColumn("Status") { row in
                if let model = row.modelRow {
                    Text(model.status)
                        .foregroundStyle(model.isRunning ? .green : .secondary)
                } else if case .ollama = row {
                    Text("Ollama Library").foregroundStyle(.secondary)
                }
            }
            .width(min: 100, ideal: 106)
            TableColumn("Size") { row in
                if let size = row.modelRow?.descriptor?.size {
                    Text(compactSize(size))
                        .monospacedDigit()
                } else if case .ollama(let listing) = row {
                    Text(listing.libraryDownloadSize).lineLimit(1).monospacedDigit()
                        .help(listing.libraryDownloadDetails)
                }
            }
            .width(66)
            TableColumn("RAM") { row in
                if case .ollama(let listing) = row {
                    Text(listing.libraryMemoryEstimate).lineLimit(1).monospacedDigit()
                        .help(listing.libraryMemoryDetails)
                } else if let model = row.modelRow {
                    if let memory = model.descriptor?.memoryGB, memory > 0 {
                        let amount = "\(memory.formatted()) GB"
                        Text(amount)
                            .monospacedDigit()
                            .help("\(amount) RAM recommended to run this model")
                    } else {
                        Text("—")
                            .foregroundStyle(.secondary)
                            .help("RAM recommendation unavailable")
                            .accessibilityLabel("RAM recommendation unavailable")
                    }
                }
            }
            .width(76)
            TableColumn("Context") { row in
                if let model = row.modelRow {
                    let context = localContext(for: model)
                    Text(context.title)
                        .lineLimit(1)
                        .help(context.details)
                        .accessibilityLabel(context.details)
                } else if case .ollama(let listing) = row {
                    Text(listing.libraryContextWindow).lineLimit(1)
                        .help(listing.libraryContextDetails)
                }
            }.width(96)
            TableColumn("KV Cache") { row in
                if let model = row.modelRow, model.model.provider == .fritz {
                    let quantized = isKVCacheQuantized(model.model.modelID)
                    let advised = model.descriptor?.recommendsQuantizedKVCache(on: hardware) == true
                    Text(quantized ? "8-bit" : advised ? "8-bit advised" : "Standard")
                        .foregroundStyle(!quantized && advised ? .orange : .secondary)
                        .help(kvCacheDetails(for: model, advised: advised))
                } else if case .ollama(let listing) = row {
                    Text(listing.kind == .embedding ? "N/A" : "Ollama")
                        .help(listing.libraryCacheDetails)
                }
            }.width(100)
        } rows: {
            ForEach(families) { row in
                if case .family(let name, let models) = row {
                    DisclosureTableRow(row, isExpanded: Binding(
                        get: { isFamilyExpanded(name) },
                        set: { setFamiliesExpanded([name], models: models, expanded: $0) }
                    )) {
                        ForEach(models) { TableRow($0) }
                    }
                } else {
                    TableRow(row)
                }
            }
        }
        .accessibilityLabel("Local Models")
        .onChange(of: query) { collapsedSearchFamilies.removeAll() }
        .contextMenu(forSelectionType: String.self) { ids in
            if let listing = listings.first(where: { ids.contains($0.id) })?.ollamaListing {
                Button("Model Details…") { ollamaDetails = listing }
            }
            if let id = ids.first, let row = rows.first(where: { $0.id == id }) {
                Button("Set Up Model…") { presentSetup(for: row.model) }
                if let listing = row.descriptor?.ollamaListing {
                    Button("Ollama Details…") { ollamaDetails = listing }
                }
                if let transfer = store.modelDownloads[row.model.modelID], transfer.isDownloading {
                    Button("Stop Download") { transfer.stopDownload() }
                }
                if let score = row.descriptor?.benchmarkScore {
                    Link("View Benchmark Result", destination: score.sourceURL)
                }
                if let connectionID = row.model.connectionID,
                   let connection = store.connections.first(where: { $0.id == connectionID }) {
                    Button("Remove Connection…", role: .destructive) { removing = connection }
                }
            }
        } primaryAction: { ids in
            if let id = ids.first, let row = rows.first(where: { $0.id == id }) { presentSetup(for: row.model) }
            if let listing = listings.first(where: { ids.contains($0.id) })?.ollamaListing {
                ollamaDetails = listing
            }
        }
    }

    private func isKVCacheQuantized(_ modelID: String) -> Bool {
        quantizedKVCacheModelIDs?.wrappedValue.contains(modelID) == true
    }

    private func kvCacheDetails(for row: LocalModelRow, advised: Bool) -> String {
        let id = row.model.modelID
        var details = advised
            ? "On this Mac, an 8-bit chat KV cache can help this model fit in memory."
            : "An 8-bit chat KV cache uses less memory."
        if let standard = automaticContextFits[false]?[id],
           let quantized = automaticContextFits[true]?[id] {
            details += " Automatic last fit \(standard.formatted()) tokens with Standard and \(quantized.formatted()) with 8-bit."
        }
        return details
    }

    private func localContext(for row: LocalModelRow) -> (title: String, details: String) {
        let context = row.descriptor?.context ?? row.model.context
        guard let maximum = context?.windowTokens ?? context?.inputTokens else {
            return ("Unknown", "Context limit unknown")
        }
        guard row.model.category == .llm else {
            return (ModelContext.compactTokenCount(UInt64(maximum)), context?.summary ?? "Context limit unknown")
        }
        let modelID = row.model.modelID
        let fit = automaticContextFits[isKVCacheQuantized(modelID)]?[modelID]
        let target = context?.automaticWindowTokens ?? maximum
        let available = fit ?? target
        let maximumTitle = ModelContext.compactTokenCount(UInt64(maximum))
        let availableTitle = ModelContext.compactTokenCount(UInt64(available))
        let title = available == maximum ? maximumTitle : "\(availableTitle)/\(maximumTitle)"
        let maximumDetails = "Model maximum: \(maximum.formatted()) tokens."
        if let fit {
            return (title,
                    "Last Automatic fit on this Mac: \(fit.formatted()) tokens. \(maximumDetails) Available memory can change between chats.")
        }
        return (title,
                "Automatic target: up to \(target.formatted()) tokens. \(maximumDetails) Fritz checks available memory when the chat starts.")
    }

    private func compactSize(_ bytes: UInt64) -> String {
        let number = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0))
        switch bytes {
        case 999_500_000...: return "\((Double(bytes) / 1_000_000_000).formatted(number))G"
        case 999_500...: return "\((Double(bytes) / 1_000_000).formatted(number))M"
        case 1_000...: return "\((Double(bytes) / 1_000).formatted(number))K"
        default: return "\(bytes.formatted())B"
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            if location == .local {
                localModelTable.task(id: inventoryRevision) { await refreshInventory() }
            } else {
                remoteProviderTable
            }
            if location == .local, ggufImport != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Importing GGUF…")
                    Button("Stop Import") { ggufImport = nil }
                }.padding()
            }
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
        .navigationTitle(location.title)
        .searchable(text: $query, placement: .toolbar,
                    prompt: location == .local ? "Search Models" : "Search Providers")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                filterMenu
                if location == .remote {
                    Button("New Remote Model…", systemImage: "plus") { showsCustomSetup = true }
                        .help("New Remote Model…")
                } else {
                    familyDisclosureMenu
                    Menu {
                        Button("Import GGUF…") { showsGGUFImport = true }.disabled(ggufImport != nil)
                        Button("Import from Hugging Face…") { showsHuggingFaceImport = true }
                    } label: {
                        if let status = store.huggingFaceImport.transfer?.activeStatus {
                            Label(status, systemImage: "square.and.arrow.down")
                                .labelStyle(.titleAndIcon)
                        } else {
                            Label("Import Local Model", systemImage: "square.and.arrow.down")
                        }
                    }
                    .help("Import Local Model")
                }
                Button(location == .local ? "Set Up Model…" : "Set Up Provider…", systemImage: "pencil") {
                    if location == .local {
                        if let selected { presentSetup(for: selected) }
                    } else { providerSetup = selectedProvider }
                }
                .disabled(location == .local ? selected == nil : selectedProvider == nil)
                .help(location == .local ? "Set Up Model…" : "Set Up Provider…")
                if location == .remote {
                    Menu {
                        Button("Import…") { showsImport = true }
                        Button("Export…") { confirmsExport = true }.disabled(connections.isEmpty)
                    } label: { Label("Import and Export", systemImage: "ellipsis") }
                    .help("Import and Export")
                }
            }
        }
        .sheet(item: $setup, onDismiss: { inventoryRevision += 1 }) { setup in
            let model = setup.model
            let connection = store.setupConnection(for: model)
            let initialModel = model.connectionID != nil && connection?.modelID == model.modelID ? nil : model
            ModelsProviderEditor(store: store, localModels: runtime, existing: connection,
                                 initialModel: initialModel, providerOptions: [model.displayProvider],
                                 quantizedKVCacheModelIDs: quantizedKVCacheModelIDs) { saved in
                guard initialModel != nil, saved.category == .llm else { return }
                let selected = ChatModelOption(connection: saved,
                    model: DiscoveredAIModel(id: saved.modelID, displayName: model.displayName))
                setup.onUseModel?(selected)
            }
        }
        .onChange(of: store.modelDownloads.completedDownloads) {
            if location == .local { inventoryRevision += 1 }
        }
        .sheet(item: $ollamaDetails) { listing in
            OllamaListingDetails(listing: listing, store: store, onUseModel: onUseModel) { ollamaDetails = nil }
        }
        .fileImporter(isPresented: $showsGGUFImport, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url): ggufImport = url
            case .failure(let error): store.error = error.localizedDescription
            }
        }
        .task(id: ggufImport) {
            guard let url = ggufImport else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
                if !Task.isCancelled, ggufImport == url { ggufImport = nil }
            }
            do {
                let result: LocalModelEvent.Result = try await store.agent.request(
                    "localModels.ggufImport", params: ["path": url.path]
                )
                guard result.installed == true else { throw AgentFailure(message: "The GGUF was not imported.") }
                try Task.checkCancellation()
                await store.refreshImportedModels()
                inventoryRevision += 1
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { store.error = error.localizedDescription }
            }
        }
        .sheet(item: $providerSetup) { row in
            ModelsProviderEditor(store: store, localModels: runtime, existing: row.connection,
                                 initialPreset: row.preset, remoteOnly: true)
        }
        .sheet(isPresented: $showsCustomSetup) {
            ModelsProviderEditor(store: store, localModels: runtime, existing: nil, remoteOnly: true)
        }
        .sheet(isPresented: $showsImport) { ConfigurationTransferSheet(store: store) }
        .sheet(isPresented: $showsHuggingFaceImport) { HuggingFaceImportSheet(store: store) }
        .sheet(item: $export) { ConfigurationTransferSheet(store: store, exported: $0) }
        .confirmationDialog("Export", isPresented: $confirmsExport) {
            Button("Export Without Keys") { exportConnections(keys: false) }
            Button("Export Including API Keys") { exportConnections(keys: true) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Included API keys will be readable in the export.") }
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

    private var filterMenu: some View {
        let isActive = category != nil || downloadFilter != .all || runnableOnly || abliteratedOnly
            || scoreFilter != .all || ollamaCapability != nil
        return Menu {
            if isActive {
                Button("Clear") {
                    category = nil
                    downloadFilter = .all
                    runnableOnly = false
                    abliteratedOnly = false
                    scoreFilter = .all
                    ollamaCapability = nil
                }
                Divider()
            }
            Picker("Model Type", selection: $category) {
                Text("All Model Types").tag(nil as AIModelCategory?)
                ForEach(AIModelCategory.allCases) { category in
                    Text(category.title).tag(category as AIModelCategory?)
                }
            }
            if location == .local {
                Divider()
                Picker("Ollama Capability", selection: $ollamaCapability) {
                    Text("All Capabilities").tag(nil as String?)
                    ForEach(NativeModelDescriptor.ollamaCapabilities, id: \.self) { capability in
                        Text(capability.capitalized).tag(capability as String?)
                    }
                }
                Picker("Download Status", selection: $downloadFilter) {
                    ForEach(DownloadFilter.allCases, id: \.self) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                Toggle("Runnable on This Mac", isOn: $runnableOnly)
                    .help("Matches recommended RAM and Metal requirements")
                Toggle("Abliterated", isOn: $abliteratedOnly)
                LocalModelScorePicker(selection: $scoreFilter, catalog: store.nativeModelCatalog)
                Divider()
                Link("Score Methodology", destination: LocalModelScoreCell.methodology)
            }
        } label: {
            Label("Filter Models", systemImage: isActive
                  ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .menuOrder(.fixed)
        .menuIndicator(.hidden)
        .help("Filter Models")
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

    private func status(_ model: ChatModelOption) -> String {
        if let id = model.connectionID {
            return store.discoveryErrors[id] == nil ? "Ready" : "Needs Setup"
        }
        if let downloaded = isDownloaded(model) { return downloaded ? "Downloaded" : "Not Downloaded" }
        return (model.category == .decision ? decisionInventoryError : runtime.error) == nil
            ? "Checking…" : "Unavailable"
    }
    private func exportConnections(keys: Bool) {
        do { export = ProviderTextExport(text: try store.exportProviders(connections, includeKeys: keys), includesKeys: keys) }
        catch { store.error = error.localizedDescription }
    }
}

private struct OllamaListingDetails: View {
    let listing: OllamaModelListing
    let store: ModelsStore
    let onUseModel: ((ChatModelOption) -> Void)?
    let close: () -> Void
    @State private var selectsModel = false
    @State private var useError: String?

    private var modelID: String { "ollama-\(listing.id)" }
    private var transfer: ModelTransfer? { store.modelDownloads[modelID] }
    private var installed: Bool { store.nativeModelCatalog.contains { $0.id == modelID } }

    var body: some View {
        FritzDialog(listing.name, separatesActions: true) {
            VStack(alignment: .leading, spacing: 14) {
                if let description = listing.description {
                    Text(description).fixedSize(horizontal: false, vertical: true)
                }
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    detail("Model ID", listing.id)
                    detail("Family", listing.family)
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
                if let transfer {
                    switch transfer.state {
                    case .checking where transfer.isDownloading:
                        ProgressView("Preparing download…").progressViewStyle(.linear)
                    case let .downloading(downloaded, total, rate):
                        ModelDownloadProgress(downloaded: downloaded, total: total, bytesPerSecond: rate, showsTitle: true)
                    case let .failed(message):
                        Text(message).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    default: EmptyView()
                    }
                }
                if let useError { Text(useError).foregroundStyle(.red) }
            }
            .textSelection(.enabled)
            .padding(.horizontal, 24)
        } actions: {
            if listing.kind == .llm, listing.referenceVariant != nil {
                if let transfer, transfer.isDownloading {
                    Button("Stop Download") { transfer.stopDownload() }
                } else if installed {
                    Button("Use Model") { selectsModel = true }.disabled(selectsModel)
                } else {
                    Button("Download") { _ = store.modelDownloads.transfer(for: listing, store: store).install() }
                }
            }
            Link("Open on Ollama", destination: listing.url)
                .buttonStyle(FritzButtonStyle())
            Button("Close", action: close)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.top, 12)
        .frame(width: 500)
        .fritzFittedSheet()
        .task(id: selectsModel) {
            guard selectsModel else { return }
            defer { if !Task.isCancelled { selectsModel = false } }
            do {
                let model = ChatModelOption(id: "catalog:\(modelID)", displayName: listing.name,
                                            provider: .fritz, modelID: modelID)
                guard let ready = try await store.prepareLocalModel(model) else {
                    throw AgentFailure(message: "Download this model before using it.")
                }
                try Task.checkCancellation()
                onUseModel?(ready)
                close()
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { useError = error.localizedDescription }
            }
        }
    }

    private func detail(_ label: String, _ value: String) -> some View {
        GridRow(alignment: .top) {
            Text(label).foregroundStyle(.secondary)
            Text(value).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private extension OllamaModelListing {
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

    var libraryMemoryEstimate: String {
        referenceVariant?.downloadSizes.last.map { "≈\($0)" } ?? "—"
    }

    var libraryMemoryDetails: String {
        guard let size = referenceVariant?.downloadSizes.last else { return "Unlisted" }
        return "About \(size) for model weights, estimated from the download size. Runtime overhead varies."
    }

    var libraryContextWindow: String { referenceVariant?.contextWindow ?? "—" }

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
