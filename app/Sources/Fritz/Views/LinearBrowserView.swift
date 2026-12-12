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

private enum LinearCollection: String, CaseIterable {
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
    func route(_ record: LinearRecord) -> LinearRoute {
        switch self {
        case .issues: .issue(record.id, nil)
        case .projects: .project(record.id)
        case .teams: .team(record.id)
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
    var initial: LinearRoute?
    var fromPull = false
    private var store: LinearStore { state.linear }
    @Environment(\.dismiss) private var dismiss
    @State private var category: LinearCollection = .issues
    @State private var issueScope: LinearIssueScope = .active
    @State private var path: [LinearRoute] = []
    @State private var search = ""
    @State private var filters = LinearIssueFilters()
    @State private var showsFilters = false
    @State private var showsNewIssue = false

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let initial {
                    detail(initial)
                } else {
                    VStack(spacing: 0) {
                        browserHeader
                        Divider()
                        LinearRecordsView(
                            store: store, category: category, issueScope: issueScope, search: search, filters: filters)
                    }
                }
            }
            .navigationDestination(for: LinearRoute.self) { route in
                detail(route)
            }
            .toolbar {
                if initial != nil {
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .sheet(isPresented: $showsNewIssue) {
            if let author = store.connection {
                LinearWriteSheet(store: store, author: author, action: .create) { id in
                    path.append(.issue(id, nil))
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let date = store.offlineAsOf {
                Text("Offline · Cached \(date.formatted())").font(.caption).padding(6)
            }
        }
        .id(store.connection)
    }

    private func detail(_ route: LinearRoute) -> some View {
        LinearDetailView(state: state, route: route, fromPull: fromPull)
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
                    if store.canWrite {
                        Button("New Issue", systemImage: "square.and.pencil") { showsNewIssue = true }
                            .buttonStyle(FritzButtonStyle(.floatingPrimary))
                    }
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
    let store: LinearStore
    let category: LinearCollection
    var issueScope: LinearIssueScope = .active
    var search = ""
    var filters = LinearIssueFilters()
    var parentID: String?
    var relation: String?
    var parentIssueFilter: String?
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
        var parentID: String?
        var relation: String?
        var writeRevision: UUID
    }
    private var request: Request {
        Request(
            category: category, issueScope: issueScope, search: search, filters: filters, parentID: parentID,
            relation: relation, writeRevision: store.writeRevision)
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
        List {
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
        let key = record.identifier ?? record.key
        let priority = record.priorityLabel.flatMap { $0 == "No priority" ? nil : $0 }
        let status = record.status ?? (search.isEmpty ? nil : record.state)
        return NavigationLink(value: category.route(record)) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if category != .issues {
                        Image(systemName: category.icon).foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                    Text(record.name).font(.headline).lineLimit(2)
                }
                if key != nil || priority != nil || record.project != nil || record.assignee != nil || status != nil {
                    HStack(spacing: 10) {
                        if let key { Text(key).monospacedDigit().fixedSize() }
                        if let project = record.project { Label(project.name, systemImage: "square.stack") }
                        if let assignee = record.assignee { Label(assignee.name, systemImage: "person.crop.circle") }
                        if let priority { Label(priority, systemImage: "flag") }
                        if let status { Text(status.name) }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            }
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
    }

    private func load(next: Bool) async {
        guard !loading else { return }
        let original = revision
        loading = true
        defer { if original == revision { loading = false } }
        var vars: [String: Any] = [:]
        if next { vars["after"] = cursor }
        do {
            let page: LinearPage<LinearRecord>
            if let relation, let parentID {
                vars["id"] = parentID
                let result: LinearParentPage<LinearRecord> = try await store.read(relation, variables: vars)
                page = result.parent.page
            } else {
                var filter: [String: Any] = [:]
                if category == .issues {
                    filter = filters.fields
                    if !issueScope.stateTypes.isEmpty {
                        var stateFilter = filter["state"] as? [String: Any] ?? [:]
                        stateFilter["type"] = ["in": issueScope.stateTypes]
                        filter["state"] = stateFilter
                    }
                    if !search.isEmpty { vars["term"] = search }
                    if let parentID, let parentIssueFilter {
                        filter[parentIssueFilter] = ["id": ["eq": parentID]]
                    }
                } else if !search.isEmpty {
                    let match = ["containsIgnoreCase": search]
                    filter = category == .teams ? ["or": [["name": match], ["key": match]]] : ["name": match]
                }
                vars["filter"] = filter
                let result: LinearPageResponse<LinearRecord> = try await store.read(
                    category.method, variables: vars)
                page = result.page
            }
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

private struct LinearDetail: Codable {
    // Earlier cached details were keyed by UUID and omitted the ID from the payload.
    let id: String?
    let name: String
    let identifier: String?
    let url: URL?
    let description: String?
    let state: LinearName?
    let status: LinearName?
    let priorityLabel: String?
    let assignee: LinearName?
    let lead: LinearName?
    let team: LinearRecord?
    let project: LinearRecord?
    let key: String?
    let startDate: String?
    let targetDate: String?
}

private struct LinearDetailView: View {
    let state: FritzState
    let route: LinearRoute
    let fromPull: Bool
    private var store: LinearStore { state.linear }
    @State private var selectedPull: GitHubPullRequest?
    @State private var detail: LinearDetail?
    @State private var error: String?
    @State private var comments: [LinearComment] = []
    @State private var cursor: String?
    @State private var commentsLoading = false
    @State private var collection: LinearCollection = .issues
    @State private var issueScope: LinearIssueScope = .active
    @State private var writeAction: LinearWriteAction?
    private var target: (String, String) {
        switch route {
        case .issue(let id, _): ("issue", id)
        case .project(let id): ("project", id)
        case .team(let id): ("team", id)
        }
    }

    var body: some View {
        Group {
            if let detail {
                VStack(spacing: 0) {
                    header(detail)
                    Divider()
                    if case .issue(_, let mention) = route {
                        GeometryReader { geometry in
                            if geometry.size.width >= 700 {
                                HStack(spacing: 0) {
                                    issueContent(detail, mention: mention, inlineProperties: false)
                                    Divider()
                                    ScrollView { properties(detail).padding(18) }
                                        .frame(width: 218)
                                }
                            } else {
                                issueContent(detail, mention: mention, inlineProperties: true)
                            }
                        }
                    } else {
                        relatedRecords(detail)
                    }
                }
            } else if let error {
                ContentUnavailableView {
                    Label("Couldn’t load this \(target.0)", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Retry") { Task { await load() } }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: store.writeRevision) { await load() }
        .sheet(item: $selectedPull) { pull in
            GitHubWorkspaceView(state: state, initialPull: pull.id)
                .frame(minWidth: 690, idealWidth: 850, minHeight: 490, idealHeight: 570)
        }
        .sheet(item: $writeAction) { action in
            if let author = store.connection {
                LinearWriteSheet(store: store, author: author, action: action) { _ in }
            }
        }
    }

    private func header(_ detail: LinearDetail) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                if let key = detail.identifier ?? detail.key {
                    Text(key).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                Text(detail.name).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
            if target.0 == "issue", store.canWrite {
                Button("Edit Issue…", systemImage: "pencil") {
                    writeAction = .edit(detail.id ?? target.1, detail.name, detail.description ?? "")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(FritzButtonStyle(.floating, shape: .circle))
                .help("Edit Issue")
            }
            if let url = detail.url, url.scheme == "https" {
                Link(destination: url) { Label("Open in Linear", systemImage: "arrow.up.right") }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.primary)
                    .frame(width: 28, height: 28)
                    .modifier(LinearGlassSurface(interactive: true))
                    .help("Open in Linear")
            }
        }
        .modifier(FritzGlassControlGroup())
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private func issueContent(_ detail: LinearDetail, mention: LinearComment?, inlineProperties: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let value = detail.description, !value.isEmpty {
                    linearText(value).frame(maxWidth: .infinity, alignment: .leading)
                }
                if !fromPull, let key = detail.identifier {
                    ForEach(state.github.pulls.filter { $0.linearIssueKeys.contains(key) }) { pull in
                        HStack {
                            Button(pull.label, systemImage: "arrow.triangle.pull") { selectedPull = pull }
                                .buttonStyle(.link)
                                .help(pull.title)
                            if pull.hasFailingChecks { Text("Checks failing").foregroundStyle(.orange) }
                        }
                    }
                }
                if inlineProperties {
                    properties(detail)
                    Divider()
                }
                HStack {
                    Text("Activity").font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if store.canWrite {
                        Button("Add Comment…", systemImage: "bubble") { writeAction = .comment(detail.id ?? target.1) }
                            .buttonStyle(FritzButtonStyle(.floating))
                    }
                }
                if let mention { commentRow(mention, highlighted: true) }
                ForEach(comments.filter { $0.id != mention?.id }) { commentRow($0) }
                if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button("Retry Comments") { Task { await loadComments() } }
                } else if cursor != nil {
                    Button("More Comments") { Task { await loadComments() } }.disabled(commentsLoading)
                } else if commentsLoading {
                    ProgressView().controlSize(.small)
                } else if comments.isEmpty && mention == nil {
                    Text("No comments").foregroundStyle(.secondary)
                }
            }
            .padding(18)
        }
    }

    private func properties(_ detail: LinearDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Properties").font(.headline).accessibilityAddTraits(.isHeader)
            if let status = detail.state ?? detail.status {
                LabeledContent("Status", value: status.name)
            }
            if let priority = detail.priorityLabel {
                Label(priority, systemImage: "flag").accessibilityLabel("Priority: \(priority)")
            }
            if let owner = detail.assignee ?? detail.lead {
                Label(owner.name, systemImage: "person.crop.circle")
                    .accessibilityLabel("\(detail.assignee == nil ? "Lead" : "Assignee"): \(owner.name)")
            }
            if let start = detail.startDate { LabeledContent("Start", value: start) }
            if let end = detail.targetDate { LabeledContent("Target", value: end) }
            if let team = detail.team {
                NavigationLink(value: LinearRoute.team(team.id)) { Label(team.name, systemImage: "person.2") }
            }
            if let project = detail.project {
                NavigationLink(value: LinearRoute.project(project.id)) {
                    Label(project.name, systemImage: "square.stack")
                }
            }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func relatedRecords(_ detail: LinearDetail) -> some View {
        let children: LinearCollection = target.0 == "project" ? .teams : .projects
        let hasProperties = detail.status != nil || detail.lead != nil || detail.startDate != nil || detail.targetDate != nil
        return VStack(spacing: 0) {
            if hasProperties || detail.description?.isEmpty == false {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let value = detail.description, !value.isEmpty { Text(value).textSelection(.enabled) }
                        if hasProperties { properties(detail) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(18)
                }
                .frame(maxHeight: 172)
            }
            HStack {
                LinearSegments(title: "Show", selection: $collection, options: [.issues, children])
                Spacer()
                if collection == .issues {
                    LinearSegments(title: "Issue Scope", selection: $issueScope, options: LinearIssueScope.allCases)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            Divider()
            LinearRecordsView(
                store: store, category: collection, issueScope: issueScope, parentID: target.1,
                relation: collection == .issues ? nil : (target.0 == "project" ? "projectTeams" : "teamProjects"),
                parentIssueFilter: target.0)
        }
    }

    private func linearText(_ text: String) -> some View {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let rendered = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        return Text(rendered)
            .textSelection(.enabled)
            .environment(\.openURL, OpenURLAction { url in
                url.scheme == "https" ? .systemAction : .discarded
            })
    }

    private func commentRow(_ comment: LinearComment, highlighted: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if let author = comment.user { Text(author.name).fontWeight(.semibold) }
                if highlighted { Text("From Inbox").foregroundStyle(.secondary) }
                Spacer()
                if let date = linearDate(comment.createdAt) {
                    Text(date, style: .relative).foregroundStyle(.secondary)
                        .help(date.formatted(date: .abbreviated, time: .shortened))
                }
            }.font(.caption)
            linearText(comment.body)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (highlighted ? Color.accentColor : Color.secondary).opacity(highlighted ? 0.10 : 0.06),
            in: RoundedRectangle(cornerRadius: 8))
    }

    private func load() async {
        detail = nil
        error = nil
        comments = []
        cursor = nil
        do {
            let result: LinearItemResponse<LinearDetail> = try await store.read(
                target.0, variables: ["id": target.1])
            detail = result.item
            if target.0 == "issue" { await loadComments() }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    private func loadComments() async {
        guard !commentsLoading else { return }
        commentsLoading = true
        defer { commentsLoading = false }
        do {
            var vars = ["id": target.1]
            vars["after"] = cursor
            let result: LinearParentPage<LinearComment> = try await store.read(
                "comments", variables: vars)
            comments += result.parent.page.nodes
            error = nil
            cursor = result.parent.page.pageInfo.hasNextPage ? result.parent.page.pageInfo.endCursor : nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

private enum LinearWriteAction: Identifiable {
    case create
    case edit(String, String, String)
    case comment(String)

    var id: String {
        switch self {
        case .create: "New Issue"
        case .edit: "Edit Issue"
        case .comment: "Add Comment"
        }
    }
}

private struct LinearWriteSheet: View {
    let store: LinearStore
    let author: LinearIdentity
    let action: LinearWriteAction
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var bodyText = ""
    @State private var teams: [LinearRecord] = []
    @State private var teamID = ""
    @State private var draftID = UUID()
    @State private var error: String?
    @State private var saving = false

    private var isComment: Bool { if case .comment = action { true } else { false } }
    private var isCreate: Bool { if case .create = action { true } else { false } }
    private var valid: Bool {
        if isComment { return !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (!isCreate || !teamID.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(action.id).font(.headline)
            Form {
                if isCreate {
                    Picker("Team", selection: $teamID) {
                        Text("Select a team").tag("")
                        ForEach(teams) { Text($0.name).tag($0.id) }
                    }
                }
                if !isComment { TextField("Title", text: $title) }
                LabeledContent(isComment ? "Comment" : "Description") {
                    TextEditor(text: $bodyText)
                        .frame(minHeight: 110)
                        .accessibilityLabel(isComment ? "Comment" : "Description")
                }
            }.disabled(saving)
            if let error { Text(error).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button(isCreate ? "Create Issue" : isComment ? "Post Comment" : "Save Changes") {
                    Task { await save() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!valid || saving || !store.canWrite || store.connection != author)
            }
        }
        .padding()
        .frame(width: 460)
        .interactiveDismissDisabled(saving)
        .task {
            switch action {
            case .create: await loadTeams()
            case .edit(_, let name, let description):
                title = name
                bodyText = description
            case .comment: break
            }
        }
    }

    private func loadTeams() async {
        do {
            var cursor: String?
            var seen = Set<String>()
            repeat {
                let result: LinearPageResponse<LinearRecord> = try await store.read(
                    "teams", variables: cursor.map { ["after": $0] } ?? [:])
                let existing = Set(teams.map(\.id))
                teams += result.page.nodes.filter { !existing.contains($0.id) }
                cursor = result.page.pageInfo.hasNextPage ? result.page.pageInfo.endCursor : nil
            } while cursor.map({ seen.insert($0).inserted }) == true
            if teams.count == 1 { teamID = teams[0].id }
            if teams.isEmpty { error = "No accessible Linear teams." }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func save() async {
        guard !saving, valid else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            let method: String
            let fields: [String: String]
            switch action {
            case .create:
                method = "createIssue"
                fields = [
                    "draftID": draftID.uuidString.lowercased(), "teamID": teamID, "title": title,
                    "description": bodyText,
                ]
            case .edit(let id, let originalTitle, let originalDescription):
                method = "updateIssue"
                var changes = ["id": id]
                if title != originalTitle { changes["title"] = title }
                if bodyText != originalDescription { changes["description"] = bodyText }
                guard changes.count > 1 else {
                    dismiss()
                    return
                }
                fields = changes
            case .comment(let id):
                method = "createComment"
                fields = ["id": id, "draftID": draftID.uuidString.lowercased(), "body": bodyText]
            }
            let receipt = try await store.write(method, fields: fields, as: author)
            onSave(receipt.id)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
