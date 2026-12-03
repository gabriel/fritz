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

/// One catalog list per location. Catalog membership never implies readiness.
public struct ModelsCatalogView: View {
    @Environment(\.openURL) private var openURL
    @Bindable private var store: ModelsStore
    @Bindable private var runtime: ModelsLocalRuntime
    let location: ModelsLocation
    @Binding private var decisionFilterRequest: UUID?
    let automaticContextFits: [Bool: [String: UInt32]]
    let quantizedKVCacheModelIDs: Binding<Set<String>>?
    let modelSettingsError: String?
    let onUseModel: ((ChatModelOption) -> Void)?
    @State private var query = ""
    @State private var modelSort: ModelReleaseSort = .defaultOrder
    @State private var category: AIModelCategory?
    @State private var localSource: LocalSource = .all
    @State private var showsOllamaProvider = true
    @State private var downloadFilter: DownloadFilter = .all
    @State private var runnableOnly = false
    @State private var abliteratedOnly = false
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
    @State private var providerModels: RemoteProviderRow?
    @State private var showsCustomSetup = false
    @State private var showsImport = false
    @State private var showsHuggingFaceImport = false
    @State private var export: ProviderTextExport?
    @State private var confirmsExport = false
    @State private var removing: ProviderConnection?

    public init(store: ModelsStore, runtime: ModelsLocalRuntime, location: ModelsLocation,
                decisionFilterRequest: Binding<UUID?> = .constant(nil),
                automaticContextFits: [Bool: [String: UInt32]] = [:],
                quantizedKVCacheModelIDs: Binding<Set<String>>? = nil, modelSettingsError: String? = nil,
                onUseModel: ((ChatModelOption) -> Void)? = nil) {
        self.store = store; self.runtime = runtime; self.location = location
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

    private enum LocalSource: String, CaseIterable {
        case all = "All Sources"
        case fritz = "Fritz"
        case ollama = "Ollama Library"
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

        var releaseDate: String? {
            switch self {
            case .model(let row): row.descriptor?.releaseDate
            case .ollama(let listing): listing.releaseDate
            case .family(_, let models):
                models.first?.releaseDate
            }
        }

        var ollamaListing: OllamaModelListing? {
            if case .ollama(let listing) = self { return listing }
            return modelRow?.descriptor?.ollamaListing
        }
    }

    private var localRows: [LocalModelRow] {
        guard localSource != .ollama else { return [] }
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
            guard matchesOllamaCapability(descriptor?.ollamaListing),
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
        guard localSource != .fritz, downloadFilter == .all,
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
        let ordered = families.sorted { left, right in
            left.key.localizedStandardCompare(right.key) == .orderedAscending
        }.map { name, models in
            LocalModelTableRow.family(name, modelSort.sorted(models, date: \.releaseDate))
        }
        return modelSort.sorted(ordered, date: \.releaseDate)
    }

    private var selected: ChatModelOption? {
        guard let selection else { return nil }
        return localRows.first { $0.id == selection && isFamilyExpanded($0.family) }?.model
    }

    private var selectedOllamaListing: OllamaModelListing? {
        guard let selection else { return nil }
        return ollamaRows.first { $0.id == selection && isFamilyExpanded($0.family) }?.ollamaListing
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
                                     connection: connection,
                                     models: modelSort.sorted(ordered.filter { seen.insert($0.modelID).inserted }) {
                                         store.modelCatalog.releaseDate(provider: preset, modelID: $0.modelID)
                                     })
        }
        var rows = connections.map { row(AIProviderPreset.matching(provider: $0.provider, baseURL: $0.baseURL), connection: $0) }
        for preset in AIProviderPreset.allCases where AIProviderCategory.remote.contains(preset) {
            if !rows.contains(where: { $0.preset == preset }) { rows.append(row(preset, connection: nil)) }
        }
        let matching = rows.filter { row in
            (showsOllamaProvider || row.preset.provider != .ollama)
                && (category == nil || row.preset.category == category) && (query.isEmpty
                || row.name.localizedStandardContains(query)
                || row.preset.displayName.localizedStandardContains(query)
                || row.models.contains { $0.displayName.localizedStandardContains(query) || $0.modelID.localizedStandardContains(query) })
        }
        return modelSort.sorted(matching, date: firstReleaseDate)
    }

    private func firstReleaseDate(_ row: RemoteProviderRow) -> String? {
        row.models.first.flatMap { store.modelCatalog.releaseDate(provider: row.preset, modelID: $0.modelID) }
    }

    private var selectedProvider: RemoteProviderRow? { remoteProviders.first { $0.id == selection } }

    private var remoteProviderTable: some View {
        Table(remoteProviders, selection: $selection) {
            TableColumn("Provider") { row in
                Text(row.name).lineLimit(1).truncationMode(.tail)
            }.width(240)
            TableColumn("Models") { row in
                Text(row.modelNames).lineLimit(1).truncationMode(.tail)
                    .help(row.models.map { model in
                        let context = model.context?.summary ?? "Context limit unknown"
                        let date = store.modelCatalog.releaseDate(provider: row.preset, modelID: model.modelID)
                        return "\(model.displayName) · \(context)" + (date.map { " · Released \($0)" } ?? "")
                    }.joined(separator: "\n"))
            }.width(min: 240, max: .infinity)
            TableColumn("Status") { row in
                Text(row.connection.map {
                    if store.discoveryErrors[$0.id] != nil { return "Needs Setup" }
                    return row.preset == .amazonBedrockRuntime ? "Configured" : "Ready"
                } ?? "Setup Required")
                    .foregroundStyle(.secondary)
            }.width(140)
        }
        .scrollIndicators(.never, axes: .horizontal)
        .accessibilityLabel("Remote Providers")
        .contextMenu(forSelectionType: String.self) { ids in
            if let row = remoteProviders.first(where: { ids.contains($0.id) }) {
                Button("Show Models…") { providerModels = row }.disabled(row.models.isEmpty)
                Button("Set Up Provider…") { providerSetup = row }
                let weights = Set(row.models.compactMap { store.modelCatalog.huggingFaceWeightsURL(for: $0) })
                ForEach(weights.sorted(by: { $0.absoluteString < $1.absoluteString }), id: \.self) { url in
                    Button("\(url.lastPathComponent) Weights on Hugging Face") { openURL(url) }
                }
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
            TableColumn("Model") { row in
                switch row {
                case .model(let model):
                    modelName(model.model.displayName, type: model.model.category == .llm ? "LLM" : "Decision")
                        .help(model.model.modelID)
                case .family(let name, _):
                    Label(name, systemImage: "folder").lineLimit(1).help(name)
                case .ollama(let listing):
                    modelName(listing.name, type: listing.kind.rawValue)
                        .help(listing.id)
                }
            }.width(min: 220, max: .infinity)
            TableColumn("Released") { row in
                if case .family = row {
                    EmptyView()
                } else {
                    Text(row.releaseDate ?? "—")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }.width(94)
            TableColumn("Status") { row in
                if let model = row.modelRow {
                    Text(model.status)
                        .foregroundStyle(model.isRunning ? .green : .secondary)
                        .lineLimit(1)
                        .help(model.status)
                } else if case .ollama = row {
                    Text("Ollama Library").foregroundStyle(.secondary)
                }
            }.width(148)
            TableColumn("Download") { row in
                if let descriptor = row.modelRow?.descriptor {
                    Text(compactSize(descriptor.size))
                        .help("\(descriptor.size.formatted()) bytes to download")
                        .monospacedDigit()
                } else if case .ollama(let listing) = row {
                    Text(listing.libraryDownloadSize)
                        .help(listing.libraryDownloadDetails)
                        .monospacedDigit()
                }
            }.width(76)
            TableColumn("Est. RAM") { row in
                if let descriptor = row.modelRow?.descriptor {
                    let estimate = localMemory(for: descriptor, quantized: isKVCacheQuantized(descriptor.id))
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
            }.width(122)
            TableColumn("Context") { row in
                if let model = row.modelRow {
                    let context = localContext(for: model)
                    HStack(spacing: 6) {
                        Text(context.title)
                            .help(context.details)
                            .accessibilityLabel(context.details)
                        if model.model.provider == .fritz {
                            let quantized = isKVCacheQuantized(model.model.modelID)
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
            }.width(168)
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

    private func modelName(_ name: String, type: String) -> some View {
        HStack(spacing: 6) {
            Text(name)
            Text(type)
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
        let weights = Double(model.size) / gibibyte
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
            let cacheBytes = quantized ? quantizedBytes : cache.standardBytes
            let title = compactRAM(weights + Double(cacheBytes) / gibibyte)
            return ((quantized ? "≅" : "") + title,
                    "\(estimate) \(details(for: quantizedBytes, mode: "8-bit")) \(overhead)")
        }
        if quantized {
            return (weightsTitle, "8-bit KV cache estimate unavailable. The displayed value covers model weights. \(estimate) \(overhead)")
        }
        return (compactRAM(weights + Double(cache.standardBytes) / gibibyte), "\(estimate) \(overhead)")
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
                category = .decision
                selection = nil
                decisionFilterRequest = nil
            }
        }
        .navigationTitle(location.title)
        .searchable(text: $query, placement: .toolbar,
                    prompt: location == .local ? "Search Models" : "Search Providers")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                filterMenu
                ModelReleaseSortMenu(sort: $modelSort, defaultTitle: location == .local ? "Family Name" : "Provider Order")
                if location == .remote {
                    Button("Show Models…", systemImage: "list.bullet") { providerModels = selectedProvider }
                        .disabled(selectedProvider?.models.isEmpty != false)
                        .help("Show Models for the Selected Provider")
                    Button("New Remote Model…", systemImage: "plus") { showsCustomSetup = true }
                        .help("New Remote Model…")
                } else {
                    familyDisclosureMenu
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
                    } else { providerSetup = selectedProvider }
                }
                .disabled(location == .local ? selected == nil && listing == nil : selectedProvider == nil)
                .help(setupTitle)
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
        .onChange(of: localSource) {
            switch localSource {
            case .all:
                break
            case .fritz:
                ollamaCapability = nil
            case .ollama:
                downloadFilter = .all
                runnableOnly = false
                abliteratedOnly = false
            }
        }
        .sheet(item: $ollamaDetails) { listing in
            OllamaListingDetails(listing: listing, store: store) { ollamaDetails = nil }
        }
        .sheet(item: $providerModels) { row in
            ProviderModelsSheet(
                models: row.models.map { DiscoveredAIModel(id: $0.modelID, displayName: $0.displayName, context: $0.context) },
                recentModelIDs: store.recentIDs, connectionID: row.connection?.id, title: row.name,
                releaseDate: { store.modelCatalog.releaseDate(provider: row.preset, modelID: $0) }
            )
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
        let isActive = category != nil || localSource != .all || downloadFilter != .all
            || runnableOnly || abliteratedOnly || ollamaCapability != nil || !showsOllamaProvider
        return Menu {
            if isActive {
                Button("Clear") {
                    category = nil
                    localSource = .all
                    showsOllamaProvider = true
                    downloadFilter = .all
                    runnableOnly = false
                    abliteratedOnly = false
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
                Picker("Source", selection: $localSource) {
                    ForEach(LocalSource.allCases, id: \.self) { source in
                        Text(source.rawValue).tag(source)
                    }
                }
                Divider()
                Picker("Ollama Capability", selection: $ollamaCapability) {
                    Text("All Capabilities").tag(nil as String?)
                    ForEach(NativeModelDescriptor.ollamaCapabilities, id: \.self) { capability in
                        Text(capability.capitalized).tag(capability as String?)
                    }
                }
                .disabled(localSource == .fritz)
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
            } else {
                Toggle("Show Ollama", isOn: $showsOllamaProvider)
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

private func compactRAM(_ gibibytes: Double) -> String {
    let rounded = (gibibytes * 2).rounded() / 2
    return rounded.formatted(.number.precision(.fractionLength(0...1))) + "G"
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
        guard let size = referenceVariant?.downloadSizes.last else { return "—" }
        let parts = size.split(separator: " ")
        guard parts.count == 2, let amount = Double(parts[0]) else { return "—" }
        let bytes: Double
        switch parts[1] {
        case "KB": bytes = amount * 1_000
        case "MB": bytes = amount * 1_000_000
        case "GB": bytes = amount * 1_000_000_000
        case "TB": bytes = amount * 1_000_000_000_000
        default: return "—"
        }
        return compactRAM(bytes / 1_073_741_824)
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
