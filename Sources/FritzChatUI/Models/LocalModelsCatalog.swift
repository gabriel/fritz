import FritzChatCore
import SwiftUI

/// Both apps present the same native window with their own model inventory.
public struct LocalModelsWindow<Content: View>: Scene {
    private let content: () -> Content

    public init(@ViewBuilder content: @escaping () -> Content) { self.content = content }

    public var body: some Scene {
        Window("Local Models", id: "local-models") {
            content().frame(minWidth: 860, minHeight: 400)
        }
        .defaultSize(width: 900, height: 620)
        .defaultLaunchBehavior(.suppressed)
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: true))
    }
}

/// Standalone local model browser. Hosts can add source and type filters,
/// but selection, search, sorting, setup and download filters live here.
public struct LocalModelsCatalog<Sources: View, Kinds: View, Actions: View>: View {
    private let rows: [LocalModelRow]
    private let capabilities: Set<String>
    private let allowsDownloadFilters: Bool
    private let clearHostFilters: (() -> Void)?
    private let resetID: UUID?
    private let openFile: (() -> Void)?
    private let importStatus: String?
    private let importModel: () -> Void
    private let setUp: (String) -> Void
    private let sources: Sources
    private let kinds: Kinds
    private let actions: (String) -> Actions
    private let hardware = LocalModelHardware.current
    @State private var selection: String?
    @State private var query = ""
    @State private var showingArchive = false
    @State private var requiredCapabilities: Set<String> = []
    @AppStorage("localModels.sortOrder") private var localSortData: Data?
    @AppStorage("localModels.downloadFilter") private var downloadFilter: DownloadFilter = .all
    @AppStorage("localModels.runnableOnly") private var runnableOnly = false
    @AppStorage("localModels.abliteratedOnly") private var abliteratedOnly = false

    public init(rows: [LocalModelRow], capabilities: Set<String>? = nil,
                allowsDownloadFilters: Bool = true, clearHostFilters: (() -> Void)? = nil,
                resetID: UUID? = nil, openFile: (() -> Void)? = nil,
                importStatus: String? = nil, importModel: @escaping () -> Void,
                setUp: @escaping (String) -> Void,
                @ViewBuilder sources: () -> Sources = { EmptyView() },
                @ViewBuilder kinds: () -> Kinds = { EmptyView() },
                @ViewBuilder actions: @escaping (String) -> Actions = { _ in EmptyView() }) {
        self.rows = rows
        self.capabilities = capabilities ?? Set(rows.flatMap(\.capabilities))
        self.allowsDownloadFilters = allowsDownloadFilters
        self.clearHostFilters = clearHostFilters
        self.resetID = resetID
        self.openFile = openFile
        self.importStatus = importStatus
        self.importModel = importModel
        self.setUp = setUp
        self.sources = sources()
        self.kinds = kinds()
        self.actions = actions
    }

    private enum DownloadFilter: String, CaseIterable {
        case all = "All Download States"
        case downloaded = "Downloaded"
        case notDownloaded = "Not Downloaded"
    }

    private struct LocalModelSort: SortComparator, Codable {
        enum Column: String, Codable {
            case name, released, status, download, memory, context
        }

        let column: Column
        var order: SortOrder = .forward

        func compare(_ lhs: LocalModelRow, _ rhs: LocalModelRow) -> ComparisonResult {
            switch column {
            case .name: compareValues(lhs.name, rhs.name, using: { $0.localizedStandardCompare($1) })
            case .released: compareValues(lhs.releaseDate, rhs.releaseDate)
            case .status: compareValues(lhs.status, rhs.status, using: { $0.localizedStandardCompare($1) })
            case .download: compareValues(lhs.downloadBytes, rhs.downloadBytes)
            case .memory: compareValues(lhs.memoryBytes, rhs.memoryBytes)
            case .context: compareValues(lhs.contextValue, rhs.contextValue)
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

    private var filteredRows: [LocalModelRow] {
        rows.filter { row in
            let archived = row.descriptor?.belongsInArchive(installed: row.installed == true || row.isRunning) ?? false
            guard archived == showingArchive, row.matches(query),
                  requiredCapabilities.isSubset(of: row.capabilities) else { return false }
            if runnableOnly {
                guard let model = row.descriptor,
                      hardware.canRun(memoryGB: model.memoryGB, requiresMetal: model.requiresMetal) else { return false }
            }
            if abliteratedOnly && row.descriptor?.isAbliterated != true { return false }
            if showingArchive { return true }
            switch downloadFilter {
            case .all: return true
            case .downloaded: return row.installed == true
            case .notDownloaded: return row.installed == false
            }
        }.sorted(using: localSortOrder.wrappedValue + [LocalModelSort(column: .name)])
    }

    public var body: some View {
        let visible = filteredRows
        let selected = visible.first { $0.id == selection }
        VStack(spacing: 0) {
            modelFilters
            table(visible)
        }
        .navigationTitle(showingArchive ? "Archived Models" : "Local Models")
        .searchable(text: $query, placement: .toolbar, prompt: "Search Models")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Toggle("Archived Models", systemImage: "archivebox", isOn: $showingArchive)
                    .help(showingArchive ? "Show Current Models" : "Show Archived Models")
                if let openFile {
                    Button("Open GGUF…", systemImage: "folder", action: openFile).help("Open GGUF…")
                }
                Button(action: importModel) {
                    if let importStatus {
                        Label(importStatus, systemImage: "square.and.arrow.down").labelStyle(.titleAndIcon)
                    } else {
                        Label("Import from Hugging Face…", systemImage: "square.and.arrow.down")
                    }
                }
                .help("Import from Hugging Face…")
                let info = selected?.reference != nil
                let title = info ? "Model Details…" : "Set Up Model…"
                Button(title, systemImage: info ? "info.circle" : "pencil") {
                    if let selected { setUp(selected.id) }
                }
                .disabled(selected == nil)
                .help(title)
            }
        }
        .onChange(of: showingArchive) { selection = nil }
        .onChange(of: resetID) {
            showingArchive = false
            requiredCapabilities.removeAll()
            selection = nil
        }
        .onChange(of: allowsDownloadFilters) {
            if !allowsDownloadFilters { clearDownloadFilters() }
        }
    }

    private func table(_ rows: [LocalModelRow]) -> some View {
        Table(rows, selection: $selection, sortOrder: localSortOrder) {
            TableColumn("Model", sortUsing: LocalModelSort(column: .name)) { row in
                modelName(row)
                    .help(row.help)
            }.width(min: 180, max: .infinity)
            TableColumn("Capabilities") { row in
                capabilityCell(row.capabilities)
            }.width(114)
            TableColumn("Released", sortUsing: LocalModelSort(column: .released)) { row in
                Text(row.releaseDate ?? "—").monospacedDigit().foregroundStyle(.secondary)
            }.width(82)
            TableColumn("Status", sortUsing: LocalModelSort(column: .status)) { row in
                Text(row.status)
                    .foregroundStyle(row.isRunning ? .green : .secondary)
                    .lineLimit(1)
                    .help(row.status)
            }.width(106)
            TableColumn("Download", sortUsing: LocalModelSort(column: .download)) { row in
                if let descriptor = row.descriptor {
                    Text(compactSize(descriptor.size))
                        .help("\(descriptor.size.formatted()) bytes to download")
                        .monospacedDigit()
                } else if let download = row.reference?.download {
                    Text(download.title).help(download.details).monospacedDigit()
                }
            }.width(66)
            TableColumn("Est. RAM", sortUsing: LocalModelSort(column: .memory)) { row in
                if let descriptor = row.descriptor {
                    let estimate = localMemory(for: descriptor, quantized: row.quantized)
                    Text(estimate.title).help(estimate.details).accessibilityLabel(estimate.details)
                        .monospacedDigit().lineLimit(1)
                } else if let memory = row.reference?.memory {
                    Text(memory.title).help(memory.details).accessibilityLabel(memory.details)
                        .monospacedDigit().lineLimit(1)
                } else {
                    Text("—").help("RAM estimate unavailable.")
                }
            }.width(71)
            TableColumn("Context", sortUsing: LocalModelSort(column: .context)) { row in
                if let context = row.reference?.context {
                    Text(context.title).lineLimit(1).help(context.details)
                } else {
                    let context = localContext(for: row)
                    HStack(spacing: 6) {
                        Text(context.title).help(context.details).accessibilityLabel(context.details)
                        if let cache = row.cache {
                            Text(cache.title)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .help(row.kvCacheDetails)
                                .accessibilityLabel("KV cache: \(cache.title)")
                        }
                    }
                    .lineLimit(1)
                }
            }.width(131)
        }
        .scrollIndicators(.never, axes: .horizontal)
        .accessibilityLabel("Local Models")
        .contextMenu(forSelectionType: String.self) { ids in
            if let row = rows.first(where: { ids.contains($0.id) }) {
                Button(row.reference == nil ? "Set Up Model…" : "Model Details…") { setUp(row.id) }
                actions(row.id)
                Divider()
            }
            Menu("Filter Models") { localFilterOptions }
        } primaryAction: { ids in
            if let id = ids.first { setUp(id) }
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

    private func modelName(_ row: LocalModelRow) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(row.name)
                Text(row.descriptor?.runtimeVerified == false ? "\(row.kind) · Unverified" : row.kind)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if let summary = row.descriptor?.hardwareVerifications?.first?.summary {
                Label(summary, systemImage: "checkmark.circle")
                    .labelStyle(.titleAndIcon)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Verified on \(summary)")
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private func localMemory(for model: any LocalModelMetadata, quantized: Bool) -> (title: String, details: String) {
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
        guard row.isChat else {
            return (ModelContext.compactTokenCount(UInt64(maximum)), context?.summary ?? "Context limit unknown")
        }
        let maximumTitle = ModelContext.compactTokenCount(UInt64(maximum))
        let availableTitle = ModelContext.compactTokenCount(UInt64(available))
        let title = available == maximum ? maximumTitle : "\(availableTitle)/\(maximumTitle)"
        let maximumDetails = "Model maximum: \(maximum.formatted()) tokens."
        if let active = row.cache?.active {
            return (title, "Current chat window uses \(active.contextTokens.formatted()) tokens. \(maximumDetails)")
        }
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

    private var localCapabilityOptions: some View {
        let options = capabilities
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

    private var modelFilters: some View {
        HStack(spacing: 0) {
            sources
            ModelPickerFilterButton(title: "Runnable", isSelected: runnableOnly) {
                runnableOnly.toggle()
            }
            .disabled(!allowsDownloadFilters)
            .help("Runnable on this Mac")

            if !capabilities.isEmpty || !requiredCapabilities.isEmpty {
                Menu(requiredCapabilities.isEmpty ? "Capabilities" : "Capabilities (\(requiredCapabilities.count))") {
                    localCapabilityOptions
                }
                .fixedSize()
                .padding(.leading, 8)
                .help("Filter by all selected capabilities. Local GGUFs use text only. Verified tools passed a call and result check.")
            }
            Spacer(minLength: 8)
            kinds
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { Divider().accessibilityHidden(true) }
    }

    private func clearDownloadFilters() {
        downloadFilter = .all
        runnableOnly = false
        abliteratedOnly = false
    }

    @ViewBuilder
    private var localFilterOptions: some View {
        if showingArchive || clearHostFilters != nil || downloadFilter != .all
            || runnableOnly || abliteratedOnly || !requiredCapabilities.isEmpty {
            Button("Clear") {
                showingArchive = false
                clearHostFilters?()
                clearDownloadFilters()
                requiredCapabilities.removeAll()
            }
            Divider()
        }
        Toggle("Archived Models", isOn: $showingArchive)
        if !capabilities.isEmpty { Menu("Capabilities") { localCapabilityOptions } }
        if !showingArchive {
            Picker("Download Status", selection: $downloadFilter) {
                ForEach(DownloadFilter.allCases, id: \.self) { filter in
                    Text(filter.rawValue).tag(filter)
                }
            }
            .disabled(!allowsDownloadFilters)
        }
        Toggle("Runnable on This Mac", isOn: $runnableOnly)
            .help("Matches recommended RAM and Metal requirements")
            .disabled(!allowsDownloadFilters)
        Toggle("Abliterated", isOn: $abliteratedOnly)
            .disabled(!allowsDownloadFilters)
    }
}

extension SortComparator {
    package func compareValues<Value: Comparable>(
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
