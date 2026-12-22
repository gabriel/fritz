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
    let quantizedKVCacheModelIDs: Binding<Set<String>>?
    let modelSettingsError: String?
    let onUseModel: ((ChatModelOption) -> Void)?
    @State private var query = ""
    @State private var remoteSortOrder: [RemoteProviderSort] = []
    @AppStorage("localModels.sortOrder") private var localSortData: Data?
    @State private var category: AIModelCategory?
    @AppStorage("localModels.kind") private var localKind: OllamaModelListing.Kind?
    @AppStorage("localModels.source") private var localSource: LocalSource = .fritz
    @AppStorage("localModels.downloadFilter") private var downloadFilter: DownloadFilter = .all
    @AppStorage("localModels.runnableOnly") private var runnableOnly = false
    @AppStorage("localModels.abliteratedOnly") private var abliteratedOnly = false
    @State private var requiredCapabilities: Set<String> = []
    private let hardware = LocalModelHardware.current
    @State private var inventoryRevision = 0
    @State private var installedDecisionIDs: Set<String>?
    @State private var decisionInventoryError: String?
    @State private var selection: String?
    @State private var setup: LocalModelSetup?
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
                quantizedKVCacheModelIDs: Binding<Set<String>>? = nil, modelSettingsError: String? = nil,
                onUseModel: ((ChatModelOption) -> Void)? = nil) {
        self.store = store; self.runtime = runtime; self.location = location
        self.toolProviders = toolProviders
        self._decisionFilterRequest = decisionFilterRequest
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

    private enum LocalSource: String {
        case all, fritz, ollama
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
        let quantizedKVCache: Bool
        let automaticContextFit: UInt32?
        var id: String { model.id }
        var kind: OllamaModelListing.Kind { model.category == .decision ? .decision : .llm }
        var context: ModelContext? { descriptor?.context ?? model.context }
        var maximumContext: UInt32? { context?.windowTokens ?? context?.inputTokens }
        var contextTokens: UInt32? {
            kind == .llm ? automaticContextFit ?? maximumContext : maximumContext
        }
    }

    private enum LocalModelTableRow: Identifiable {
        case model(LocalModelRow)
        case ollama(OllamaModelListing)

        var id: String {
            switch self {
            case .model(let row): row.id
            case .ollama(let listing): "ollama:\(listing.id)"
            }
        }

        var modelRow: LocalModelRow? {
            if case .model(let row) = self { return row }
            return nil
        }

        var name: String {
            switch self {
            case .model(let row): row.model.displayName
            case .ollama(let listing): listing.name
            }
        }

        var releaseDate: String? {
            switch self {
            case .model(let row): row.descriptor?.releaseDate
            case .ollama(let listing): listing.releaseDate
            }
        }

        var status: String { modelRow?.status ?? "Ollama Library" }

        var downloadBytes: Double? {
            switch self {
            case .model(let row): row.descriptor.map { Double($0.size) }
            case .ollama(let listing): listing.referenceVariant?.downloadSizes.first.flatMap(ollamaSizeInBytes)
            }
        }

        var memoryBytes: Double? {
            switch self {
            case .model(let row): row.descriptor?.estimatedMemoryBytes(quantized: row.quantizedKVCache)
            case .ollama(let listing): listing.libraryMemoryBytes
            }
        }

        var contextTokens: UInt64? {
            switch self {
            case .model(let row): row.contextTokens.map(UInt64.init)
            case .ollama(let listing): listing.libraryContextTokens
            }
        }

        var ollamaListing: OllamaModelListing? {
            if case .ollama(let listing) = self { return listing }
            return modelRow?.descriptor?.ollamaListing
        }
    }

    private struct LocalModelSort: SortComparator, Codable {
        enum Column: String, Codable {
            case name, released, status, download, memory, context
        }

        let column: Column
        var order: SortOrder = .forward

        func compare(_ lhs: LocalModelTableRow, _ rhs: LocalModelTableRow) -> ComparisonResult {
            switch column {
            case .name: compareValues(lhs.name, rhs.name, using: { $0.localizedStandardCompare($1) })
            case .released: compareValues(lhs.releaseDate, rhs.releaseDate)
            case .status: compareValues(lhs.status, rhs.status, using: { $0.localizedStandardCompare($1) })
            case .download: compareValues(lhs.downloadBytes, rhs.downloadBytes)
            case .memory: compareValues(lhs.memoryBytes, rhs.memoryBytes)
            case .context: compareValues(lhs.contextTokens, rhs.contextTokens)
            }
        }
    }

    private var localSortOrder: Binding<[LocalModelSort]> {
        Binding {
            if let localSortData, let sort = try? JSONDecoder().decode([LocalModelSort].self, from: localSortData) {
                return sort
            }
            return [LocalModelSort(column: .released, order: .reverse)]
        } set: { sort in
            localSortData = try? JSONEncoder().encode(sort)
        }
    }

    private var localRows: [LocalModelRow] {
        let descriptors = Dictionary(uniqueKeysWithValues: store.nativeModelCatalog.map { ($0.id, $0) })
        let sessions = runtime.sessions
        let models = store.availableModels.filter {
            location.contains($0) && (localKind == nil || localKind?.category == $0.category)
                && matchesDownloadFilter($0) && (query.isEmpty
                    || $0.displayName.localizedStandardContains(query)
                    || $0.modelID.localizedStandardContains(query)
                    || $0.guidance.details.localizedStandardContains(query)
                    || descriptors[$0.modelID]?.catalogCapabilities.joined(separator: " ").localizedStandardContains(query) == true
                    || descriptors[$0.modelID]?.ollamaListing?.matchesCatalogSearch(query) == true
                    || (descriptors[$0.modelID]?.family ?? $0.displayProvider.displayName)
                        .localizedStandardContains(query))
        }
        return models.compactMap { model in
            let descriptor = descriptors[model.modelID]
            guard localSource != .ollama || descriptor?.isFromOllama == true,
                  requiredCapabilities.isSubset(of: descriptor?.catalogCapabilities ?? []),
                  !runnableOnly || descriptor.map(hardware.canRun) == true,
                  !abliteratedOnly || descriptor?.isAbliterated == true else { return nil }
            // Read observable status while building the rows, before Table renders its cells.
            let isRunning = sessions[model.modelID]?.status == .running
            let status = store.modelDownloads[model.modelID]?.activeStatus
                ?? (isRunning ? ModelsRuntimeSession.Status.running.title : self.status(model))
            let quantized = isKVCacheQuantized(model.modelID)
            return LocalModelRow(model: model, descriptor: descriptor, status: status, isRunning: isRunning,
                                 quantizedKVCache: quantized,
                                 automaticContextFit: automaticContextFits[quantized]?[model.modelID])
        }
    }

    private var ollamaRows: [LocalModelTableRow] {
        guard localSource != .fritz, downloadFilter == .all,
              !runnableOnly, !abliteratedOnly else { return [] }
        return NativeModelDescriptor.standaloneOllamaListings.compactMap { listing in
            guard localKind == nil || listing.kind == localKind,
                  requiredCapabilities.isSubset(of: listing.catalogCapabilities),
                  query.isEmpty || listing.matchesCatalogSearch(query) else { return nil }
            return .ollama(listing)
        }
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

    private var localCapabilityOptions: some View {
        let options = Set(store.nativeModelCatalog.flatMap(\.catalogCapabilities)
                          + NativeModelDescriptor.standaloneOllamaListings.flatMap(\.catalogCapabilities))
        return Group {
            if !requiredCapabilities.isEmpty {
                Button("Clear Capabilities") { requiredCapabilities.removeAll() }
                Divider()
            }
            ForEach(options.union(requiredCapabilities).sorted(), id: \.self) { tag in
                Toggle(tag, isOn: Binding(
                    get: { requiredCapabilities.contains(tag) },
                    set: { selected in
                        if selected { requiredCapabilities.insert(tag) }
                        else { requiredCapabilities.remove(tag) }
                    }))
            }
        }
    }

    private var selected: ChatModelOption? {
        localRows.first { $0.id == selection }?.model
    }

    private var selectedOllamaListing: OllamaModelListing? {
        ollamaRows.first { $0.id == selection }?.ollamaListing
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

    private var localModelTable: some View {
        let rows = localRows
        let listings = ollamaRows
        let sortOrder = localSortOrder
        let tableRows = (rows.map(LocalModelTableRow.model) + listings)
            .sorted(using: sortOrder.wrappedValue + [LocalModelSort(column: .name)])
        return Table(tableRows, selection: $selection, sortOrder: sortOrder) {
            TableColumn("Model", sortUsing: LocalModelSort(column: .name)) { row in
                switch row {
                case .model(let model):
                    modelName(model.model.displayName, type: model.kind.rawValue,
                              unverified: model.descriptor?.runtimeVerified == false)
                        .help([model.model.modelID, model.model.guidance.details].joined(separator: "\n"))
                case .ollama(let listing):
                    modelName(listing.name, type: listing.kind.rawValue)
                        .help([listing.id, listing.description].compactMap { $0 }.joined(separator: "\n"))
                }
            }.width(min: 180, max: .infinity)
            TableColumn("Capabilities") { row in
                let tags = row.modelRow?.descriptor?.catalogCapabilities ?? row.ollamaListing?.catalogCapabilities ?? []
                capabilityCell(tags)
            }.width(114)
            TableColumn("Released", sortUsing: LocalModelSort(column: .released)) { row in
                Text(row.releaseDate ?? "—")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }.width(82)
            TableColumn("Status", sortUsing: LocalModelSort(column: .status)) { row in
                if let model = row.modelRow {
                    Text(model.status)
                        .foregroundStyle(model.isRunning ? .green : .secondary)
                        .lineLimit(1)
                        .help(model.status)
                } else {
                    Text(row.status).foregroundStyle(.secondary)
                }
            }.width(106)
            TableColumn("Download", sortUsing: LocalModelSort(column: .download)) { row in
                if let descriptor = row.modelRow?.descriptor {
                    Text(compactSize(descriptor.size))
                        .help("\(descriptor.size.formatted()) bytes to download")
                        .monospacedDigit()
                } else if case .ollama(let listing) = row {
                    Text(listing.libraryDownloadSize)
                        .help(listing.libraryDownloadDetails)
                        .monospacedDigit()
                }
            }.width(66)
            TableColumn("Est. RAM", sortUsing: LocalModelSort(column: .memory)) { row in
                if let model = row.modelRow, let descriptor = model.descriptor {
                    let estimate = localMemory(for: descriptor, quantized: model.quantizedKVCache)
                    Text(estimate.title)
                        .help(estimate.details)
                        .accessibilityLabel(estimate.details)
                        .monospacedDigit()
                        .lineLimit(1)
                } else if case .ollama(let listing) = row {
                    Text(listing.libraryMemoryEstimate)
                        .help(listing.libraryMemoryDetails)
                        .accessibilityLabel(listing.libraryMemoryDetails)
                        .monospacedDigit()
                        .lineLimit(1)
                } else if row.modelRow != nil {
                    Text("—").help("RAM estimate unavailable.")
                }
            }.width(71)
            TableColumn("Context", sortUsing: LocalModelSort(column: .context)) { row in
                if let model = row.modelRow {
                    let context = localContext(for: model)
                    HStack(spacing: 6) {
                        Text(context.title)
                            .help(context.details)
                            .accessibilityLabel(context.details)
                        if model.model.provider == .fritz {
                            let quantized = model.quantizedKVCache
                            let advised = model.descriptor?.recommendsQuantizedKVCache(on: hardware) == true
                            let cache = quantized ? "8-bit" : advised ? "8-bit advised" : "Standard"
                            Text(cache)
                                .font(.caption)
                                .foregroundStyle(!quantized && advised ? .orange : .secondary)
                                .help(kvCacheDetails(for: model, advised: advised))
                                .accessibilityLabel("KV cache: \(cache)")
                        }
                    }
                    .lineLimit(1)
                } else if case .ollama(let listing) = row {
                    Text(listing.libraryContextWindow).lineLimit(1)
                        .help(listing.libraryContextDetails)
                }
            }.width(131)

        }
        .scrollIndicators(.never, axes: .horizontal)
        .accessibilityLabel("Local Models")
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
                if let connectionID = row.model.connectionID,
                   let connection = store.connections.first(where: { $0.id == connectionID }) {
                    Button("Remove Connection…", role: .destructive) { removing = connection }
                }
            }
            if !ids.isEmpty { Divider() }
            Menu("Filter Models") { localFilterOptions }
        } primaryAction: { ids in
            if let id = ids.first, let row = rows.first(where: { $0.id == id }) { presentSetup(for: row.model) }
            if let listing = listings.first(where: { ids.contains($0.id) })?.ollamaListing {
                ollamaDetails = listing
            }
        }
    }

    private func capabilityCell(_ tags: [String]) -> some View {
        let summary = tags.joined(separator: ", ")
        return HStack(spacing: 4) {
            if tags.contains("Emulated tools") { Text("Emulated") }
            else if tags.contains("Native tools") { Text("Native") }
            else if tags.contains("Tools") { Text("Tools") }
            if tags.contains("Verified tools") { Image(systemName: "checkmark.seal.fill").foregroundStyle(.green) }
            if tags.contains("Reasoning") { Image(systemName: "brain") }
            if tags.contains("Vision") { Image(systemName: "eye") }
            if tags.contains("Coding") { Image(systemName: "chevron.left.forwardslash.chevron.right") }
            if tags.contains("Audio") { Image(systemName: "waveform") }
            if tags.isEmpty { Text("—") }
        }
        .font(.caption).lineLimit(1).foregroundStyle(.secondary)
        .help(summary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary)
    }

    private func modelName(_ name: String, type: String, unverified: Bool = false) -> some View {
        HStack(spacing: 6) {
            Text(name)
            Text(unverified ? "\(type) · Unverified" : type)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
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

    private func localMemory(for model: NativeModelDescriptor, quantized: Bool) -> (title: String, details: String) {
        let gibibyte = 1_073_741_824.0
        let weights = Double(model.residentWeightBytes) / gibibyte
        let weightsTitle = compactRAM(weights)
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2))
        guard let cache = model.kvCacheEstimate else {
            return (weightsTitle, "About \(weights.formatted(format)) GiB for model weights. Cache and compute memory estimates are unavailable.")
        }

        let context = "\(cache.tokens.formatted()) tokens"
        func details(for cacheBytes: UInt64, mode: String) -> String {
            let cacheSize = Double(cacheBytes) / gibibyte
            let total = (weights + cacheSize).formatted(format)
            return "\(mode) uses about \(total) GiB (\(cacheSize.formatted(format)) GiB for the KV cache)."
        }

        let standard = details(for: cache.standardBytes, mode: "Standard")
        let overhead = "Compute buffers and other runtime allocations add memory."
        let estimate = "At \(context), \(standard)"
        if let quantizedBytes = cache.quantizedBytes {
            let title = compactRAM(model.estimatedMemoryBytes(quantized: quantized) / gibibyte)
            return ((quantized ? "≅" : "") + title,
                    "\(estimate) \(details(for: quantizedBytes, mode: "8-bit")) \(overhead)")
        }
        if quantized {
            return (weightsTitle, "8-bit KV cache estimate unavailable. The displayed value covers model weights. \(estimate) \(overhead)")
        }
        return (compactRAM(model.estimatedMemoryBytes(quantized: false) / gibibyte), "\(estimate) \(overhead)")
    }

    private func localContext(for row: LocalModelRow) -> (title: String, details: String) {
        let context = row.context
        guard let maximum = row.maximumContext, let available = row.contextTokens else {
            return ("Unknown", "Context limit unknown")
        }
        guard row.model.category == .llm else {
            return (ModelContext.compactTokenCount(UInt64(maximum)), context?.summary ?? "Context limit unknown")
        }
        let maximumTitle = ModelContext.compactTokenCount(UInt64(maximum))
        let availableTitle = ModelContext.compactTokenCount(UInt64(available))
        let title = available == maximum ? maximumTitle : "\(availableTitle)/\(maximumTitle)"
        let maximumDetails = "Model maximum: \(maximum.formatted()) tokens."
        if let fit = row.automaticContextFit {
            return (title,
                    "Last Automatic fit on this Mac: \(fit.formatted()) tokens. \(maximumDetails) Available memory can change between chats.")
        }
        return (title, "\(maximumDetails) Automatic fits the context to available memory when the model loads.")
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

    private func modelFilters(capabilities: [String]) -> some View {
        HStack(alignment: location == .local ? .center : .top, spacing: 0) {
            if location == .local {
                HStack(spacing: 6) {
                    ModelPickerFilterButton(title: "Local", isSelected: localSource == .fritz) {
                        setLocalSource(localSource == .fritz ? .all : .fritz)
                    }
                    .help("Filter Fritz-managed models")
                    ModelPickerFilterButton(title: "Ollama", isSelected: localSource == .ollama) {
                        setLocalSource(localSource == .ollama ? .all : .ollama)
                    }
                    .help("Filter Ollama-sourced models and Library listings")
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Source")

                ModelPickerFilterButton(title: "Runnable", isSelected: runnableOnly) {
                    runnableOnly.toggle()
                }
                .disabled(localSource == .ollama)
                .help("Runnable on this Mac")
                .padding(.leading, 12)

                Menu(requiredCapabilities.isEmpty ? "Capabilities" : "Capabilities (\(requiredCapabilities.count))") {
                    localCapabilityOptions
                }
                .fixedSize()
                .padding(.leading, 8)
                .help("Filter by all selected capabilities. Local GGUFs use text only. Verified tools passed a call and result check.")
                Spacer(minLength: 8)
            } else {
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
            }

            HStack(spacing: 6) {
                if location == .local {
                    ForEach(OllamaModelListing.Kind.allCases, id: \.self) { kind in
                        ModelPickerFilterButton(title: kind.filterTitle, isSelected: localKind == kind) {
                            localKind = localKind == kind ? nil : kind
                        }
                    }
                } else {
                    ForEach(AIModelCategory.allCases) { type in
                        ModelPickerFilterButton(title: type.title, isSelected: category == type) {
                            category = category == type ? nil : type
                        }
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

    public var body: some View {
        let (providers, capabilities) = remoteCatalog
        let selectedProvider = providers.first { $0.id == selection }
        VStack(spacing: 0) {
            modelFilters(capabilities: capabilities)
            if location == .local {
                localModelTable.task(id: inventoryRevision) { await refreshInventory() }
            } else {
                remoteProviderTable(providers)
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
        .onChange(of: decisionFilterRequest, initial: true) {
            if decisionFilterRequest != nil {
                requiredCapabilities.removeAll()
                if location == .local { localKind = .decision }
                else { category = .decision }
                selection = nil
                decisionFilterRequest = nil
            }
        }
        .navigationTitle(location.title)
        .searchable(text: $query, placement: .toolbar,
                    prompt: location == .local ? "Search Models" : "Search Providers")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if location == .remote {
                    Button("New Remote Model…", systemImage: "plus") { showsCustomSetup = true }
                        .help("New Remote Model…")
                } else {
                    Button {
                        showsHuggingFaceImport = true
                    } label: {
                        if let status = store.huggingFaceImport.transfer?.activeStatus {
                            Label(status, systemImage: "square.and.arrow.down")
                                .labelStyle(.titleAndIcon)
                        } else {
                            Label("Import from Hugging Face…", systemImage: "square.and.arrow.down")
                        }
                    }
                    .help("Import from Hugging Face…")
                }
                let listing = location == .local ? selectedOllamaListing : nil
                let setupTitle = if listing != nil { "Model Details…" }
                    else if location == .local { "Set Up Model…" }
                    else { "Set Up Provider…" }
                Button(setupTitle, systemImage: listing == nil ? "pencil" : "info.circle") {
                    if location == .local {
                        if let listing { ollamaDetails = listing }
                        else if let selected { presentSetup(for: selected) }
                    } else if let selectedProvider { setUpProvider(selectedProvider) }
                }
                .disabled(location == .local ? selected == nil && listing == nil : selectedProvider == nil)
                .help(setupTitle)
                if location == .remote {
                    Button("Import…", systemImage: "square.and.arrow.down") { showsImport = true }
                        .help("Import Providers…")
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
                guard initialModel?.category == .llm, saved.category == .llm else { return }
                let selected = ChatModelOption(connection: saved,
                    model: DiscoveredAIModel(id: saved.modelID, displayName: model.displayName))
                setup.onUseModel?(selected)
            }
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

    private func setLocalSource(_ source: LocalSource) {
        switch source {
        case .all, .fritz:
            break
        case .ollama:
            downloadFilter = .all
            runnableOnly = false
            abliteratedOnly = false
        }
        localSource = source
    }

    @ViewBuilder
    private var localFilterOptions: some View {
        if localKind != nil || localSource != .all || downloadFilter != .all
            || runnableOnly || abliteratedOnly || !requiredCapabilities.isEmpty {
            Button("Clear") {
                localKind = nil
                localSource = .all
                downloadFilter = .all
                runnableOnly = false
                abliteratedOnly = false
                requiredCapabilities.removeAll()
            }
            Divider()
        }
        Menu("Capabilities") { localCapabilityOptions }
        Picker("Download Status", selection: $downloadFilter) {
            ForEach(DownloadFilter.allCases, id: \.self) { filter in
                Text(filter.rawValue).tag(filter)
            }
        }
        .disabled(localSource == .ollama)
        Toggle("Runnable on This Mac", isOn: $runnableOnly)
            .help("Matches recommended RAM and Metal requirements")
            .disabled(localSource == .ollama)
        Toggle("Abliterated", isOn: $abliteratedOnly)
            .disabled(localSource == .ollama)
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

private extension NativeModelDescriptor {
    func estimatedMemoryBytes(quantized: Bool) -> Double {
        let cacheBytes = quantized ? kvCacheEstimate?.quantizedBytes : kvCacheEstimate?.standardBytes
        return Double(residentWeightBytes) + Double(cacheBytes ?? 0)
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

private func compactRAM(_ gibibytes: Double) -> String {
    let rounded = (gibibytes * 2).rounded() / 2
    return rounded.formatted(.number.precision(.fractionLength(0...1))) + "G"
}

private extension OllamaModelListing {
    func matchesCatalogSearch(_ query: String) -> Bool {
        id.localizedStandardContains(query)
            || name.localizedStandardContains(query)
            || family.localizedStandardContains(query)
            || kind.rawValue.localizedStandardContains(query)
            || description?.localizedStandardContains(query) == true
            || capabilitySummary.localizedStandardContains(query)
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

private extension SortComparator {
    func compareValues<Value: Comparable>(
        _ lhs: Value?, _ rhs: Value?,
        using compare: (Value, Value) -> ComparisonResult = { lhs, rhs in
            if lhs < rhs { return .orderedAscending }
            return rhs < lhs ? .orderedDescending : .orderedSame
        }
    ) -> ComparisonResult {
        guard let lhs else { return rhs == nil ? .orderedSame : .orderedDescending }
        guard let rhs else { return .orderedAscending }
        return order == .forward ? compare(lhs, rhs) : compare(rhs, lhs)
    }
}
