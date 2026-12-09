import Fritz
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
                    Button("Reconnect Linear…") { Task { await store.connect(clientID: clientID) } }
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
    func route(_ record: LinearRecord) -> LinearRoute {
        switch self {
        case .issues: .issue(record.id, nil)
        case .projects: .project(record.id)
        case .teams: .team(record.id)
        }
    }
}

struct LinearBrowserView: View {
    let store: LinearStore
    var initial: LinearRoute?
    @State private var category: LinearCollection = .issues
    @State private var path: [LinearRoute] = []
    @State private var search = ""
    @State private var filters = LinearIssueFilters()
    @State private var showsFilters = false

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let initial {
                    LinearDetailView(store: store, route: initial)
                } else {
                    VStack {
                        Picker("Browse", selection: $category) {
                            ForEach(LinearCollection.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented).labelsHidden()
                        HStack {
                            TextField("Search \(category.rawValue.lowercased())", text: $search)
                            if category == .issues {
                                Button("Filter", systemImage: "line.3.horizontal.decrease") { showsFilters.toggle() }
                                    .popover(isPresented: $showsFilters) {
                                        Form {
                                            TextField("Team key", text: $filters.team)
                                            TextField("Project", text: $filters.project)
                                            TextField("Status", text: $filters.status)
                                            TextField("Assignee", text: $filters.assignee)
                                            Button("Clear Filters") { filters = .init() }
                                        }.padding().frame(width: 290)
                                    }
                            }
                        }
                        LinearRecordsView(store: store, category: category, search: search, filters: filters)
                    }.padding()
                }
            }
            .navigationDestination(for: LinearRoute.self) { route in
                LinearDetailView(store: store, route: route)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let date = store.offlineAsOf { Text("Offline · Cached \(date.formatted())").font(.caption).padding(6) }
        }
        .id(store.connection)
    }
}

private struct LinearIssueFilters: Hashable {
    var team = "", project = "", status = "", assignee = ""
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
        var search: String
        var filters: LinearIssueFilters
        var parentID: String?
        var relation: String?
    }
    private var request: Request {
        Request(category: category, search: search, filters: filters, parentID: parentID, relation: relation)
    }

    var body: some View {
        List {
            ForEach(records) { record in
                NavigationLink(value: category.route(record)) { Text(record.title) }
            }
            if cursor != nil {
                Button("Load More") { Task { await load(next: true) } }.disabled(loading)
            }
        }
        .overlay {
            if loading && records.isEmpty {
                ProgressView()
            } else if let error {
                ContentUnavailableView {
                    Text("Couldn’t load \(category.rawValue.lowercased())")
                } description: {
                    Text(error)
                } actions: {
                    Button("Retry") { Task { await load(next: cursor != nil) } }
                }
            } else if records.isEmpty {
                Text("No \(category.rawValue.lowercased())").foregroundStyle(.secondary)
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
                    if !search.isEmpty { vars["term"] = search }
                    if let parentID, let parentIssueFilter { filter[parentIssueFilter] = ["id": ["eq": parentID]] }
                } else if !search.isEmpty {
                    let match = ["containsIgnoreCase": search]
                    filter = category == .teams ? ["or": [["name": match], ["key": match]]] : ["name": match]
                }
                vars["filter"] = filter
                let result: LinearPageResponse<LinearRecord> = try await store.read(category.method, variables: vars)
                page = result.page
            }
            guard revision == original else { return }
            let existing = Set(records.map(\.id))
            records += page.nodes.filter { !existing.contains($0.id) }
            cursor = page.pageInfo.hasNextPage ? page.pageInfo.endCursor : nil
            error = nil
        } catch { if original == revision && !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

private struct LinearDetail: Codable {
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
    let store: LinearStore
    let route: LinearRoute
    @State private var detail: LinearDetail?
    @State private var error: String?
    @State private var comments: [LinearComment] = []
    @State private var cursor: String?
    @State private var commentsLoading = false
    @State private var collection: LinearCollection = .issues
    private var target: (String, String) {
        switch route {
        case .issue(let id, _): ("issue", id)
        case .project(let id): ("project", id)
        case .team(let id): ("team", id)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let detail {
                HStack {
                    Text([detail.identifier ?? detail.key, detail.name].compactMap { $0 }.joined(separator: " · "))
                        .font(.headline)
                    Spacer()
                    if let url = detail.url, url.scheme == "https" { Link("Open in Linear", destination: url) }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if let value = detail.description, !value.isEmpty { Text(value).textSelection(.enabled) }
                        if let status = detail.state ?? detail.status { LabeledContent("Status", value: status.name) }
                        if let value = detail.priorityLabel { LabeledContent("Priority", value: value) }
                        if let owner = detail.assignee { LabeledContent("Assignee", value: owner.name) }
                        if let lead = detail.lead { LabeledContent("Lead", value: lead.name) }
                        if let value = detail.startDate { LabeledContent("Start", value: value) }
                        if let value = detail.targetDate { LabeledContent("Target", value: value) }
                        if let team = detail.team { NavigationLink(team.name, value: LinearRoute.team(team.id)) }
                        if let project = detail.project {
                            NavigationLink(project.name, value: LinearRoute.project(project.id))
                        }
                        if case .issue(_, let mention) = route {
                            if let mention { commentRow(mention) }
                            ForEach(comments.filter { $0.id != mention?.id }) { commentRow($0) }
                            if cursor != nil {
                                Button("More Comments") { Task { await loadComments() } }.disabled(commentsLoading)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                if target.0 != "issue" {
                    let children: LinearCollection = target.0 == "project" ? .teams : .projects
                    Picker("Show", selection: $collection) {
                        Text("Issues").tag(LinearCollection.issues)
                        Text(children.rawValue).tag(children)
                    }.pickerStyle(.segmented)
                    LinearRecordsView(
                        store: store, category: collection, parentID: target.1,
                        relation: collection == .issues
                            ? nil : (target.0 == "project" ? "projectTeams" : "teamProjects"),
                        parentIssueFilter: target.0)
                }
            } else if error == nil {
                ProgressView()
            }
            if let error {
                Text(error).foregroundStyle(.secondary)
                Button("Retry") { Task { await load() } }
            }
        }
        .padding()
        .task(id: route) { await load() }
    }

    private func commentRow(_ comment: LinearComment) -> some View {
        VStack(alignment: .leading) {
            if let author = comment.user { Text(author.name).font(.caption).foregroundStyle(.secondary) }
            Text(comment.body).textSelection(.enabled)
        }.padding(.vertical, 4)
    }
    private func load() async {
        detail = nil
        error = nil
        comments = []
        cursor = nil
        do {
            let result: LinearItemResponse<LinearDetail> = try await store.read(target.0, variables: ["id": target.1])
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
            let result: LinearParentPage<LinearComment> = try await store.read("comments", variables: vars)
            comments += result.parent.page.nodes
            cursor = result.parent.page.pageInfo.hasNextPage ? result.parent.page.pageInfo.endCursor : nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}
