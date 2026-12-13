import Fritz
import FritzUI
import SettingsUI
import SwiftUI

struct LinearSettingsView: View {
    let store: LinearStore
    @AppStorage("linearOAuthClientID") private var clientID = LinearStore.testClientID
    var body: some View {
        SettingsForm {
            Section {
                if let connection = store.connection {
                    LabeledContent("Workspace", value: connection.name)
                    LabeledContent("Access", value: store.canWrite ? "Read and write" : "Read only")
                    Button("Reconnect Linear…") {
                        Task { await store.connect(clientID: clientID, enableWriting: store.canWrite) }
                    }
                    if !store.canWrite {
                        Button("Enable Writing…") {
                            Task { await store.connect(clientID: clientID, enableWriting: true) }
                        }
                    }
                    Button("Disconnect Linear") { Task { await store.disconnect() } }
                } else {
                    Button("Connect Linear…") { Task { await store.connect(clientID: clientID) } }
                        .disabled(store.authorizing || !store.ready)
                }
                DisclosureGroup("OAuth Application") {
                    TextField("Client ID", text: $clientID)
                        .textFieldStyle(.roundedBorder)
                }
            } footer: {
                if let error = store.error { Text(error).foregroundStyle(.secondary) }
            }
        }
        .disabled(store.authorizing || store.disconnecting)
        .task { if !store.ready { await store.restore() } }
    }
}

enum LinearCollection: String, CaseIterable {
    case issues = "Issues"
    case projects = "Projects"
    case teams = "Teams"
    var method: String { rawValue.lowercased() }
    var icon: String {
        switch self {
        case .issues: "circle.inset.filled"
        case .projects: "square.stack"
        case .teams: "person.2"
        }
    }
}

private enum LinearIssueScope: String, CaseIterable {
    case active = "Active"
    case backlog = "Backlog"
    case all = "All Issues"

    var stateTypes: [String] {
        switch self {
        case .active: ["triage", "unstarted", "started"]
        case .backlog: ["backlog"]
        case .all: []
        }
    }
}

struct LinearBrowserView: View {
    let state: FritzState
    private var store: LinearStore { state.linear }
    @State private var category: LinearCollection = .issues
    @State private var issueScope: LinearIssueScope = .active
    @State private var search = ""
    @State private var filters = LinearIssueFilters()
    @State private var showsFilters = false

    var body: some View {
        VStack(spacing: 0) {
            browserHeader
            Divider()
            LinearRecordsView(state: state, category: category, issueScope: issueScope, search: search, filters: filters)
        }
        .safeAreaInset(edge: .bottom) {
            if let date = store.offlineAsOf {
                Text("Offline · Cached \(date.formatted())").font(.caption).padding(6)
            }
        }
        .id(store.connection)
    }

    private var browserHeader: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                LinearSegments(title: "Browse", selection: $category, options: LinearCollection.allCases)

                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").accessibilityHidden(true)
                    TextField("Search \(category.method)", text: $search)
                        .textFieldStyle(.plain)
                        .foregroundStyle(.primary)
                    if !search.isEmpty {
                        Button("Clear Search", systemImage: "xmark.circle.fill") { search = "" }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                    }
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .modifier(LinearGlassSurface(fallbackFill: true))
                .frame(maxWidth: 220)
            }
            if category == .issues {
                HStack(spacing: 8) {
                    Picker("Issue Scope", selection: $issueScope) {
                        ForEach(LinearIssueScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .buttonStyle(.borderless)
                    .labelsHidden()
                    .fixedSize()
                    .padding(.horizontal, 5)
                    .modifier(LinearGlassSurface(interactive: true))

                    Button(filters.count == 0 ? "Filter" : "Filter (\(filters.count))",
                           systemImage: "line.3.horizontal.decrease") { showsFilters.toggle() }
                        .buttonStyle(FritzButtonStyle(.floating))
                        .popover(isPresented: $showsFilters) {
                            Form {
                                TextField("Team key", text: $filters.team)
                                TextField("Project", text: $filters.project)
                                TextField("Status", text: $filters.status)
                                TextField("Assignee", text: $filters.assignee)
                                Button("Clear Filters") { filters = .init() }.disabled(filters.count == 0)
                            }
                            .padding()
                            .frame(width: 290)
                        }
                    Spacer()
                }
            }
        }
        .modifier(FritzGlassControlGroup())
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private struct LinearSegments<Option: RawRepresentable & Hashable>: View where Option.RawValue == String {
    let title: String
    @Binding var selection: Option
    let options: [Option]

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(options, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}

struct LinearGlassSurface: ViewModifier {
    var interactive = false
    var fallbackFill = false

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.padding(3).glassEffect(.regular.interactive(interactive))
        } else if fallbackFill {
            content.background(.quaternary, in: Capsule())
        } else {
            content
        }
    }
}

private struct LinearIssueFilters: Hashable {
    var team = "", project = "", status = "", assignee = ""
    var count: Int { fields.count }
    var fields: [String: Any] {
        var filter: [String: Any] = [:]
        for (relation, key, value) in [
            ("team", "key", team), ("project", "name", project),
            ("state", "name", status), ("assignee", "displayName", assignee),
        ] where !value.isEmpty {
            filter[relation] = [key: ["containsIgnoreCase": value]]
        }
        return filter
    }
}

private struct LinearRecordsView: View {
    let state: FritzState
    private var store: LinearStore { state.linear }
    @State private var selection: String?
    let category: LinearCollection
    var issueScope: LinearIssueScope = .active
    var search = ""
    var filters = LinearIssueFilters()
    @State private var records: [LinearRecord] = []
    @State private var cursor: String?
    @State private var error: String?
    @State private var loading = false
    @State private var revision = UUID()

    private struct Request: Hashable {
        var category: LinearCollection
        var issueScope: LinearIssueScope
        var search: String
        var filters: LinearIssueFilters
        var writeRevision: UUID
    }
    private var request: Request {
        Request(
            category: category, issueScope: issueScope, search: search, filters: filters,
            writeRevision: store.writeRevision)
    }

    private struct StatusGroup: Hashable {
        let name: String
        let type: String?
        var rank: Int {
            switch type {
            case "triage": 0
            case "unstarted": 1
            case "started": 2
            case "backlog": 3
            case "completed": 4
            case "canceled", "duplicate": 5
            default: 6
            }
        }
    }

    private var statusGroups: [(group: StatusGroup, records: [LinearRecord])] {
        let grouped = Dictionary(grouping: records) {
            StatusGroup(name: $0.state?.name ?? "Other Issues", type: $0.state?.type)
        }
        return grouped.map { (group: $0.key, records: $0.value) }.sorted {
            let lhs = $0
            let rhs = $1
            if lhs.group.rank != rhs.group.rank { return lhs.group.rank < rhs.group.rank }
            let lhsPosition = lhs.records.compactMap { $0.state?.position }.min() ?? Double.infinity
            let rhsPosition = rhs.records.compactMap { $0.state?.position }.min() ?? Double.infinity
            if lhsPosition != rhsPosition { return lhsPosition < rhsPosition }
            return lhs.group.name.localizedStandardCompare(rhs.group.name) == .orderedAscending
        }
    }

    var body: some View {
        List(selection: $selection) {
            if category == .issues, search.isEmpty, records.contains(where: { $0.state != nil }) {
                ForEach(statusGroups, id: \.group) { section in
                    Section {
                        ForEach(section.records) { recordRow($0) }
                    } header: {
                        Text(section.group.name)
                            .font(.subheadline.weight(.semibold))
                            .textCase(nil)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
            } else {
                ForEach(records) { recordRow($0) }
            }
            if let error, !records.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(error).foregroundStyle(.secondary)
                    Button("Retry") { Task { await load(next: cursor != nil) } }
                }
            } else if cursor != nil {
                Button("Load More") { Task { await load(next: true) } }.disabled(loading)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .overlay {
            if records.isEmpty {
                if let error {
                    ContentUnavailableView {
                        Label("Couldn’t load \(category.rawValue.lowercased())", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Retry") { Task { await load(next: false) } }
                    }
                } else if loading {
                    ProgressView().accessibilityLabel("Loading \(category.rawValue.lowercased())")
                } else {
                    ContentUnavailableView(
                        category == .issues && issueScope == .active && search.isEmpty ? "No active issues" :
                            "No \(category.rawValue.lowercased())",
                        systemImage: category == .issues ? "list.bullet" : category.icon)
                }
            }
        }
        .task(id: request) {
            revision = UUID()
            selection = nil
            records = []
            cursor = nil
            loading = false
            error = nil
            if !search.isEmpty || filters != LinearIssueFilters() {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
            await load(next: false)
        }
    }

    private func recordRow(_ record: LinearRecord) -> some View {
        let selected = selection == record.id
        return ItemMessageRow(state: state, item: .record(record, category), selected: selected) {
            VStack(alignment: .leading, spacing: 5) {
                Text(record.title).fontWeight(.medium).lineLimit(selected ? 2 : 1)
                if !record.summary.isEmpty {
                    Text(record.summary).lineLimit(selected ? 2 : 1)
                        .font(.caption).foregroundStyle(.secondary)
                }
                if selected {
                    HStack {
                        if let key = record.key { Text(key) }
                        if let assignee = record.assignee { Label(assignee.name, systemImage: "person.crop.circle") }
                        if let priority = record.priorityLabel, priority != "No priority" {
                            Label(priority, systemImage: "flag")
                        }
                        if let url = record.url, url.scheme == "https" {
                            Link("Open in Linear", destination: url).foregroundStyle(.tint)
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .tag(record.id)
    }

    private func load(next: Bool) async {
        guard !loading else { return }
        let original = revision
        loading = true
        defer { if original == revision { loading = false } }
        var vars: [String: Any] = [:]
        if next { vars["after"] = cursor }
        do {
            var filter: [String: Any] = [:]
            if category == .issues {
                filter = filters.fields
                if !issueScope.stateTypes.isEmpty {
                    var stateFilter = filter["state"] as? [String: Any] ?? [:]
                    stateFilter["type"] = ["in": issueScope.stateTypes]
                    filter["state"] = stateFilter
                }
                if !search.isEmpty { vars["term"] = search }
            } else if !search.isEmpty {
                let match = ["containsIgnoreCase": search]
                filter = category == .teams ? ["or": [["name": match], ["key": match]]] : ["name": match]
            }
            vars["filter"] = filter
            let result: LinearPageResponse<LinearRecord> = try await store.read(
                category.method, variables: vars)
            let page = result.page
            guard revision == original else { return }
            let existing = Set(records.map(\.id))
            records += page.nodes.filter { !existing.contains($0.id) }
            cursor = page.pageInfo.hasNextPage ? page.pageInfo.endCursor : nil
            error = nil
        } catch {
            if original == revision && !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
