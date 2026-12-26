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

/// Both layouts share one selection. The host owns the selection's target
/// and the transfer, so removing a detail row never cancels a download.
public struct LocalModelsCatalog<Sources: View, Kinds: View, Actions: View, Details: View>: View {
    private let rows: [LocalModelRow]
    private let capabilities: Set<String>
    private let allowsDownloadFilters: Bool
    private let clearHostFilters: (() -> Void)?
    private let resetID: UUID?
    private let openFile: (() -> Void)?
    private let importStatus: String?
    private let importModel: () -> Void
    private let isRefreshingCatalog: Bool
    private let refreshCatalog: (@MainActor () async -> String?)?
    private let sources: Sources
    private let kinds: Kinds
    private let actions: (String) -> Actions
    private let details: (String) -> Details
    @Environment(\.scenePhase) private var scenePhase
    @State private var hardware = LocalModelHardware.current
    @Binding private var selection: String?
    @State private var query = ""
    @State private var catalogCurrent = false
    @State private var refreshError: String?
    @State private var lineWidth: CGFloat?
    @State private var showingArchive = false
    @State private var requiredCapabilities: Set<String> = []
    @AppStorage("localModels.layout") private var layout: LocalModelLayout = .list
    @AppStorage("localModels.sortOrder") private var localSortData: Data?
    @AppStorage("localModels.downloadFilter") private var downloadFilter: DownloadFilter = .all
    @AppStorage("localModels.runnableOnly") private var runnableOnly = false
    @AppStorage("localModels.abliteratedOnly") private var abliteratedOnly = false

    /// The host supplies its current activity and a manual check that returns
    /// a user-facing error on failure, or nil once the catalog is current.
    public init(rows: [LocalModelRow], selection: Binding<String?>, capabilities: Set<String>? = nil,
                allowsDownloadFilters: Bool = true, clearHostFilters: (() -> Void)? = nil,
                resetID: UUID? = nil, openFile: (() -> Void)? = nil,
                importStatus: String? = nil, importModel: @escaping () -> Void,
                isRefreshingCatalog: Bool = false, refreshCatalog: (@MainActor () async -> String?)? = nil,
                @ViewBuilder sources: () -> Sources = { EmptyView() },
                @ViewBuilder kinds: () -> Kinds = { EmptyView() },
                @ViewBuilder actions: @escaping (String) -> Actions = { _ in EmptyView() },
                @ViewBuilder details: @escaping (String) -> Details) {
        self.rows = rows
        self._selection = selection
        self.capabilities = capabilities ?? Set(rows.flatMap(\.capabilities))
        self.allowsDownloadFilters = allowsDownloadFilters
        self.clearHostFilters = clearHostFilters
        self.resetID = resetID
        self.openFile = openFile
        self.importStatus = importStatus
        self.importModel = importModel
        self.isRefreshingCatalog = isRefreshingCatalog
        self.refreshCatalog = refreshCatalog
        self.sources = sources()
        self.kinds = kinds()
        self.actions = actions
        self.details = details
    }

    // Existing explicit column choices survive the change of default.
    private var sortOrder: [LocalModelSort] {
        guard let localSortData else { return [] }
        return (try? JSONDecoder().decode([LocalModelSort].self, from: localSortData)) ?? []
    }

    private func sort(by column: LocalModelSort.Column) {
        let current = sortOrder.first
        let reverse = current?.column == column ? current?.order == .forward : column == .released
        let sort = LocalModelSort(column: column, order: reverse ? .reverse : .forward)
        localSortData = try? JSONEncoder().encode([sort])
    }

    public var body: some View {
        let active = rows.lazy.compactMap { $0.cache?.active }.first
        let sort = sortOrder
        let results = LocalModelResults(rows, hardware: hardware, layout: layout, sort: sort, query: query,
            archive: showingArchive, capabilities: requiredCapabilities, runnable: runnableOnly && allowsDownloadFilters,
            abliterated: abliteratedOnly && allowsDownloadFilters, download: allowsDownloadFilters ? downloadFilter : .all)
        let ids = results.rows.map(\.id)
        VStack(spacing: 0) {
            modelFilters
            LocalModelLine(hardware: hardware, sortedBy: sort.first, sort: self.sort)
                .frame(width: ids.isEmpty ? nil : lineWidth)
                .padding(.leading, 16).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            list(results, sort: sort.first)
                .overlay {
                    if ids.isEmpty {
                        ContentUnavailableView {
                            Label("No Matching Models", systemImage: "magnifyingglass")
                        } actions: {
                            FritzButton("Clear Search and Filters") {
                                query = ""
                                clearFilters()
                            }
                        }
                    }
                }
        }
        .navigationTitle(showingArchive ? "Archived Models" : "Local Models")
        .searchable(text: $query, placement: .toolbar, prompt: "Search Models")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $layout) {
                    ForEach(LocalModelLayout.allCases, id: \.self) { layout in
                        Text(layout.rawValue).tag(layout)
                    }
                }
                .labelsHidden().pickerStyle(.segmented)
                .help("Show a single list or group the same results by family")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if let refreshCatalog {
                    Button("Refresh Catalog", systemImage: catalogCurrent ? "checkmark" : "arrow.clockwise") {
                        hardware = .current(replacing: active)
                        catalogCurrent = false
                        Task {
                            refreshError = await refreshCatalog()
                            catalogCurrent = refreshError == nil
                        }
                    }
                    .keyboardShortcut("r")
                    .disabled(isRefreshingCatalog)
                    .symbolEffect(.rotate, options: .repeating, isActive: isRefreshingCatalog)
                    .help(isRefreshingCatalog ? "Refreshing Catalog…" : catalogCurrent ? "Catalog Is Up to Date" : "Refresh Catalog")
                }
                Button("Pick a Random Model", systemImage: "shuffle") {
                    selection = results.randomID(excluding: selection)
                }
                .disabled(ids.isEmpty || (ids.count == 1 && ids.first == selection))
                .help("Show a random model from these results")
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
            }
        }
        // Keep one memory snapshot while browsing. Download progress and
        // individual tokens must not reorder the list under the selection.
        .onChange(of: scenePhase, initial: true) {
            if scenePhase == .active { hardware = .current(replacing: active) }
        }
        .onChange(of: active) { hardware = .current(replacing: active) }
        .task(id: catalogCurrent) {
            guard catalogCurrent else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            catalogCurrent = false
        }
        .alert("Couldn’t Refresh Catalog", isPresented: Binding(
            get: { refreshError != nil }, set: { if !$0 { refreshError = nil } }
        )) { Button("OK") {} } message: { Text(refreshError ?? "") }
        .onChange(of: ids, initial: true) {
            if let selection, !ids.contains(selection) { self.selection = nil }
        }
        .onChange(of: resetID) {
            showingArchive = false
            requiredCapabilities.removeAll()
            selection = nil
        }
        .onChange(of: allowsDownloadFilters) {
            if !allowsDownloadFilters { clearDownloadFilters() }
        }
    }

    private struct DetailID: Hashable { let model: String }

    private func list(_ results: LocalModelResults, sort: LocalModelSort?) -> some View {
        ScrollViewReader { proxy in
            List(selection: $selection) {
                ForEach(results.groups) { group in
                    Section {
                        ForEach(group.rows) { row in
                            modelRow(row, sort: sort)
                        }
                    } header: {
                        if let title = group.title {
                            HStack(spacing: 6) {
                                Text(title)
                                if group.id == .picks {
                                    Text("· Passed all 3 chat checks").fontWeight(.regular).foregroundStyle(.secondary)
                                } else {
                                    Text(group.rows.count, format: .number).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: !results.groups.isEmpty))
            .accessibilityLabel("Local Models")
            .onKeyPress(keys: [.escape, .leftArrow]) { _ in
                guard selection != nil else { return .ignored }
                selection = nil
                return .handled
            }
            .task(id: selection) {
                guard let selection else { return }
                // Wait for AppKit to finish changing selection and inserting the
                // detail before scrolling. A later selection cancels this reveal.
                await Task.yield()
                guard !Task.isCancelled else { return }
                // When moving up the list, keep the summary above the detail
                // visible below the pinned section header.
                proxy.scrollTo(DetailID(model: selection), anchor: .bottom)
            }
            // Give each section structure its own outline. Rebuilding the
            // list also reveals the current selection in the new layout.
            .id(layout)
        }
    }

    @ViewBuilder private func modelRow(_ row: LocalModelRow, sort: LocalModelSort?) -> some View {
        let expanded = selection == row.id
        LocalModelLine(row: row, hardware: hardware, sortedBy: sort, expanded: expanded,
                       toggle: { selection = expanded ? nil : row.id })
            // The list may reserve a gutter for a persistent scrollbar.
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                if width > 0, lineWidth != width { lineWidth = width }
            }
            .id(row.id)
            .tag(row.id)
            .contextMenu {
                Button(expanded ? "Collapse Details" : "Show Details") {
                    selection = expanded ? nil : row.id
                }
                actions(row.id)
                Divider()
                Menu("Filter Models") { localFilterOptions }
            }
        if expanded {
            details(row.id)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 22).padding(.trailing, 6).padding(.vertical, 8)
                .selectionDisabled()
                .id(DetailID(model: row.id))
        }
    }

    private var modelFilters: some View {
        let active = requiredCapabilities.count + (abliteratedOnly ? 1 : 0)
            + (!showingArchive && downloadFilter != .all ? 1 : 0)
        let current = sortOrder.first
        return HStack(spacing: 8) {
            sources
            LocalModelSortMenu(column: current?.column) { column in
                if let column { sort(by: column) }
                else { localSortData = nil }
            }
            .fixedSize()
            .help("For This Mac favors compatible models with strong chat checks, then matching Mac tests and newer releases.")
            ModelPickerFilterButton(title: "Runnable", isSelected: runnableOnly) { runnableOnly.toggle() }
                .disabled(!allowsDownloadFilters)
                .help("Meets hardware requirements and fits the estimated memory budget at the reference context")
            Menu(active == 0 ? "Filters" : "Filters (\(active))") { localFilterOptions }
                .fixedSize().help("Filter by capabilities, download status and more")
            Spacer(minLength: 0)
            if Kinds.self == EmptyView.self {
                let mac = hardware.chip.map { "\($0) · \(hardware.memoryGB) GB" } ?? hardware.summary
                let budget = hardware.metalAvailable
                    ? "\(hardware.formattedBudget(requiresMetal: true)) for models" : "Metal unavailable"
                Label("\(mac) · \(budget)", systemImage: "cpu")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    .help("Estimated budget for one model after allowing for other apps and Metal reserves. Chat checks again at load time.")
            } else {
                kinds
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { Divider().accessibilityHidden(true) }
    }

    private func clearFilters() {
        showingArchive = false
        clearHostFilters?()
        clearDownloadFilters()
        requiredCapabilities.removeAll()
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

    private func clearDownloadFilters() {
        downloadFilter = .all
        runnableOnly = false
        abliteratedOnly = false
    }

    @ViewBuilder
    private var localFilterOptions: some View {
        if showingArchive || clearHostFilters != nil || downloadFilter != .all
            || runnableOnly || abliteratedOnly || !requiredCapabilities.isEmpty {
            Button("Clear Filters", action: clearFilters)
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
            .help("Meets hardware requirements and fits the estimated memory budget at the reference context")
            .disabled(!allowsDownloadFilters)
        Toggle("Abliterated", isOn: $abliteratedOnly)
            .disabled(!allowsDownloadFilters)
    }
}

// Keep the same items under the pointer while the catalog updates during menu tracking.
private struct LocalModelSortMenu: NSViewRepresentable {
    let column: LocalModelSort.Column?
    let choose: (LocalModelSort.Column?) -> Void
    private var title: String { column?.title ?? "For This Mac" }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSPopUpButton {
        let menu = NSMenu()
        func add(_ column: LocalModelSort.Column?) {
            let item = menu.addItem(withTitle: column?.title ?? "For This Mac",
                                    action: #selector(Coordinator.select(_:)), keyEquivalent: "")
            item.representedObject = column
            item.target = context.coordinator
        }
        add(nil)
        menu.addItem(.separator())
        for column in LocalModelSort.Column.allCases { add(column) }
        let icon = NSImage(systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: "Sort by")
        return NSPopUpButton(title: title, image: icon, pullDownMenu: menu)
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.choose = choose
        if button.title != title { button.title = title }
    }

    @MainActor final class Coordinator: NSObject {
        var choose: ((LocalModelSort.Column?) -> Void)?

        @objc func select(_ item: NSMenuItem) {
            choose?(item.representedObject as? LocalModelSort.Column)
        }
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
