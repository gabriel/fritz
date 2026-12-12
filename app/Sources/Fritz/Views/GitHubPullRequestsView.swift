import FritzUI
import SwiftUI

struct GitHubWorkspaceView: View {
    let state: FritzState
    @State private var projects: [FritzProject] = []
    @State private var selection: String?
    private let isSheet: Bool

    init(state: FritzState, initialPull: String? = nil) {
        self.state = state
        _selection = State(initialValue: initialPull)
        isSheet = initialPull != nil
    }

    var body: some View {
        GitHubPullRequestsView(state: state, projects: projects, selection: $selection, isSheet: isSheet)
            .task(id: state.workspace.inboxProjectRevision) {
                do { projects = try await state.workspace.repository.inboxProjects() }
                catch { if !Task.isCancelled { state.workspace.error = error.localizedDescription } }
            }
    }
}

struct GitHubPullRequestsView: View {
    let state: FritzState
    let projects: [FritzProject]
    @Binding var selection: String?
    var isSheet = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings
    @State private var filter: Filter = .all
    @State private var repository: String?
    @State private var search = ""
    @State private var commentDrafts: [String: String] = [:]

    private enum Filter: String, CaseIterable, Identifiable {
        case all = "All Open", authored = "Authored", assigned = "Assigned"
        case review = "Review Requested", failing = "Checks Failing"
        var id: Self { self }

        func includes(_ pull: GitHubPullRequest, login: String) -> Bool {
            switch self {
            case .all: true
            case .authored: pull.isAuthored(by: login)
            case .assigned: pull.isAssigned(to: login)
            case .review: pull.isReviewRequested(from: login)
            case .failing: pull.hasFailingChecks
            }
        }
    }

    private var github: GitHubIntegration { state.github }
    private var visiblePulls: [GitHubPullRequest] {
        guard let login = github.account?.login else { return [] }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return github.pulls.filter { pull in
            (repository == nil || pull.fullName == repository) && filter.includes(pull, login: login)
                && (query.isEmpty || "\(pull.label) \(pull.title)".localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("GitHub Pull Requests").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if github.isSyncing { ProgressView().controlSize(.small).accessibilityLabel("Syncing GitHub") }
                Button("GitHub Settings…", systemImage: "gearshape", action: showSettings)
                    .labelStyle(.iconOnly).help("GitHub Settings")
                Button("Refresh", systemImage: "arrow.clockwise") { github.refresh() }
                    .labelStyle(.iconOnly).help("Refresh pull requests")
                    .disabled(!github.hasSelection || github.isSyncing || !github.canRefresh)
                if isSheet { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
            }
            .buttonStyle(FritzButtonStyle(.floating))
            .modifier(FritzGlassControlGroup())
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 12)
            if let error = github.syncError ?? github.setupError {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }

            if github.hasSelection, let login = github.account?.login {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        filterMenu
                        Spacer()
                        searchField.frame(width: 230)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        filterMenu
                        searchField
                    }
                }
                .padding(.horizontal, 16)
                let selected = visiblePulls.first { $0.id == selection }
                GeometryReader { geometry in
                    if geometry.size.width >= 660 {
                        HSplitView {
                            pullList.frame(minWidth: 250, maxWidth: .infinity)
                            if let selected {
                                pullDetail(selected, login: login)
                                    .frame(minWidth: 360, maxWidth: .infinity)
                            }
                        }
                    } else if let selected {
                        pullDetail(selected, login: login)
                    } else {
                        pullList
                    }
                }

                if let lastSync = github.lastSync {
                    Text("Last synced \(lastSync, format: .relative(presentation: .named))")
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)
                }
            } else {
                Spacer()
                Text(github.account == nil ? "Connect a GitHub account in Settings." : "Select organizations or repositories in GitHub Settings.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    .padding(.horizontal, 16)
                Spacer()
            }
        }
        .onChange(of: github.account?.id) { commentDrafts.removeAll() }
        .onChange(of: github.pulls.map(\.id)) { _, ids in
            let open = Set(ids)
            commentDrafts = commentDrafts.filter { open.contains($0.key) }
        }
        .onChange(of: github.selectedRepositories.map(\.fullName)) { _, names in
            if let repository, !names.contains(repository) { self.repository = nil }
        }
    }

    private var filterMenu: some View {
        Menu {
            Picker("Filter", selection: $filter) {
                ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.inline)
            Picker("Repository", selection: $repository) {
                Text("All Repositories").tag(String?.none)
                ForEach(github.selectedRepositories) { repo in
                    Text(repo.fullName).tag(Optional(repo.fullName))
                }
            }
            if let repo = github.selectedRepositories.first(where: { $0.fullName == repository }) {
                Divider()
                Link(repo.fullName, destination: repo.url)
                Link("Issues", destination: repo.url.appending(path: "issues"))
                Link("Actions", destination: repo.url.appending(path: "actions"))
            }
        } label: {
            Label([filter.rawValue, repository].compactMap { $0 }.joined(separator: " · "),
                  systemImage: "line.3.horizontal.decrease")
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .modifier(LinearGlassSurface(interactive: true, fallbackFill: true))
        .help("Filter pull requests by status or repository")
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search pull requests", text: $search)
                .textFieldStyle(.plain)
            if !search.isEmpty {
                Button("Clear search", systemImage: "xmark.circle.fill") { search = "" }
                    .labelStyle(.iconOnly).buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .modifier(LinearGlassSurface(fallbackFill: true))
    }

    private var pullList: some View {
        List(visiblePulls, selection: $selection) { pull in
            HStack(spacing: 12) {
                Image(systemName: "arrow.triangle.pull")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(pull.title).font(.body.weight(.medium)).lineLimit(2)
                    Text(pull.label).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if pull.hasFailingChecks {
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                        .accessibilityLabel("Checks failing")
                        .help("Checks failing")
                }
                if let updated = try? Date.ISO8601FormatStyle().parse(pull.updatedAt) {
                    Text(updated, format: .relative(presentation: .numeric, unitsStyle: .abbreviated))
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).fixedSize()
                        .help("Updated \(updated.formatted())")
                }
            }
            .padding(.vertical, 5)
            .tag(pull.id)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .overlay {
            if visiblePulls.isEmpty {
                Text(github.isSyncing ? "Syncing pull requests…" : "No matching pull requests")
                    .foregroundStyle(.secondary).allowsHitTesting(false)
            }
        }
    }

    private func pullDetail(_ pull: GitHubPullRequest, login: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button("Pull Requests", systemImage: "chevron.left") { selection = nil }
                .buttonStyle(FritzButtonStyle(.floating))
                .padding(.horizontal, 12)
            let draft = Binding(
                get: { commentDrafts[pull.id] ?? "" },
                set: { commentDrafts[pull.id] = $0.isEmpty ? nil : $0 }
            )
            GitHubPullDetail(pull: pull, login: login, state: state, projects: projects, comment: draft) {
                if isSheet { dismiss() }
            }
            .id(pull.id)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func showSettings() {
        state.selectSettings(.github)
        if isSheet { dismiss() }
        openSettings()
    }
}

private struct GitHubPullDetail: View {
    let pull: GitHubPullRequest
    let login: String
    let state: FritzState
    let projects: [FritzProject]
    @Binding var comment: String
    let didOpenChat: () -> Void
    @State private var runs: [GitHubRun] = []
    @State private var runError: String?
    @State private var isLoadingRuns = false
    @State private var runRevision = 0
    @State private var selectedProject: UUID?
    @State private var actionError: String?
    @State private var result: String?
    @State private var action: Task<Void, Never>?
    @State private var rerunConfirmation: GitHubRun?
    @State private var reviewConfirmation: GitHubClient.Review?
    @State private var confirmsMerge = false
    @State private var linearIssue: LinearIssueReference?

    private struct LinearIssueReference: Identifiable {
        let id: String
        let connection: LinearIdentity
    }

    private var github: GitHubIntegration { state.github }
    private var workspace: WorkspaceStore { state.workspace }
    private var repairProjects: [FritzProject] {
        projects.filter { $0.directory != nil && workspace.isAvailable($0) }
    }
    private var canAct: Bool { action == nil && !github.isWriting && !github.isConfiguring }
    private var commentText: String { comment.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(pull.title).font(.headline).textSelection(.enabled)
                HStack {
                    Link(pull.label, destination: pull.url)
                    if let author = pull.author { Text("by \(author.login)").foregroundStyle(.secondary) }
                }
                if let connection = state.linear.connection {
                    ForEach(pull.linearIssueKeys, id: \.self) { key in
                        Button("View \(key) in Linear", systemImage: "link") {
                            linearIssue = LinearIssueReference(id: key, connection: connection)
                        }
                        .buttonStyle(.link)
                    }
                }
                HStack {
                    if pull.isAssigned(to: login) { Text("Assigned to you") }
                    if pull.isReviewRequested(from: login) { Text("Review requested") }
                    if pull.reviewDecision == "CHANGES_REQUESTED" { Text("Changes requested") }
                }
                .font(.caption).foregroundStyle(.secondary)

                HStack {
                    Link("Checks", destination: pull.checksURL)
                    Text(checkStatus).foregroundStyle(pull.hasFailingChecks ? .red : .secondary)
                }
                if isLoadingRuns { ProgressView("Loading workflow runs…").controlSize(.small) }
                if let runError {
                    Text(runError).foregroundStyle(.red)
                    Button("Reload Workflow Runs") { runRevision += 1 }
                }
                ForEach(runs) { run in
                    HStack {
                        if run.htmlURL.scheme == "https", run.htmlURL.host == "github.com" {
                            Link(run.name, destination: run.htmlURL)
                        } else {
                            Text(run.name)
                        }
                        Spacer()
                        Text((run.conclusion ?? run.status).replacingOccurrences(of: "_", with: " ").capitalized)
                            .foregroundStyle(.secondary)
                        if run.canRerun {
                            Button("Rerun Failed Jobs…") { rerunConfirmation = run }
                                .disabled(!canAct)
                        }
                    }
                }

                Divider()
                if repairProjects.isEmpty {
                    Text("Attach a local checkout to a Fritz project to start a repair.")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Project checkout", selection: $selectedProject) {
                        Text("Choose Project").tag(UUID?.none)
                        ForEach(repairProjects) { Text($0.name).tag(Optional($0.id)) }
                    }
                    Button("Prepare Repair in Chat") { prepareRepair() }
                        .disabled(!canAct || !workspace.canSave || workspace.isEditing
                                  || selectedProject == nil || state.inboxDefaultModel == nil)
                    if state.inboxDefaultModel == nil {
                        Text("Choose an Inbox or default chat model to prepare a repair.")
                            .foregroundStyle(.secondary)
                    }
                }

                Divider()
                let assigned = pull.isAssigned(to: login)
                Button(assigned ? "Unassign Me" : "Assign to Me") {
                    perform("Assignment updated.") { try await github.assign(!assigned, pull: pull) }
                }
                .disabled(!canAct || github.isSyncing)

                TextField("Comment or review", text: $comment, axis: .vertical).lineLimit(2...5)
                HStack {
                    Button("Post Comment") {
                        let text = commentText
                        perform("Comment posted.") {
                            try await github.comment(text, on: pull)
                            if commentText == text { comment = "" }
                        }
                    }
                    .disabled(!canAct || commentText.isEmpty)
                    Menu("Review") {
                        Button("Approve…") { reviewConfirmation = .approve }
                        Button("Request Changes…") { reviewConfirmation = .requestChanges }.disabled(commentText.isEmpty)
                    }
                    .disabled(!canAct || pull.isAuthored(by: login))
                    Spacer()
                    Button("Merge Pull Request…") { confirmsMerge = true }
                        .disabled(!canAct || github.isSyncing)
                }
                if let actionError { Text(actionError).foregroundStyle(.red).textSelection(.enabled) }
                if let result { Text(result).foregroundStyle(.secondary) }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: RunLoad(head: pull.headRefOid, revision: runRevision)) { await loadRuns() }
        .onDisappear { action?.cancel() }
        .onChange(of: state.linear.connection) { linearIssue = nil }
        .sheet(item: $linearIssue) { issue in
            if state.linear.connection == issue.connection {
                LinearBrowserView(state: state, initial: .issue(issue.id, nil), fromPull: true)
                    .frame(minWidth: 540, minHeight: 420)
            }
        }
        .confirmationDialog("Rerun Failed Jobs?", isPresented: Binding(
            get: { rerunConfirmation != nil }, set: { if !$0 { rerunConfirmation = nil } }
        ), presenting: rerunConfirmation) { run in
            Button("Rerun Failed Jobs") {
                perform("GitHub accepted the rerun.") {
                    try await github.rerun(run, for: pull)
                    runRevision += 1
                }
            }
        } message: { run in
            Text("\(pull.fullName) · \(run.name)")
        }
        .confirmationDialog("Submit Review?", isPresented: Binding(
            get: { reviewConfirmation != nil }, set: { if !$0 { reviewConfirmation = nil } }
        ), presenting: reviewConfirmation) { review in
            Button(review.title) {
                let text = commentText
                perform("Review submitted.") {
                    try await github.review(review, text: text, pull: pull)
                    if commentText == text { comment = "" }
                }
            }
        } message: { _ in
            Text(pull.label)
        }
        .confirmationDialog("Merge Pull Request?", isPresented: $confirmsMerge, titleVisibility: .visible) {
            Button("Merge Pull Request", role: .destructive) {
                perform("Pull request merged.") { try await github.merge(pull) }
            }
        } message: {
            Text("Merge \(pull.label) at commit \(pull.headRefOid.prefix(12)).")
        }
    }

    private struct RunLoad: Equatable {
        let head: String
        let revision: Int
    }

    private var checkStatus: String {
        switch pull.statusCheckRollup?.state {
        case "FAILURE", "ERROR": "Failing"
        case "SUCCESS": "Passing"
        case "PENDING", "EXPECTED": "Pending"
        default: "No reported status"
        }
    }

    private func loadRuns() async {
        isLoadingRuns = true
        runError = nil
        runs = []
        do {
            let loaded = try await github.runs(for: pull)
            try Task.checkCancellation()
            runs = loaded
            isLoadingRuns = false
        } catch where Task.isCancelled {}
        catch {
            runError = error.localizedDescription
            isLoadingRuns = false
        }
    }

    private func perform(_ success: String?, operation: @escaping @MainActor () async throws -> Void) {
        guard canAct else { return }
        actionError = nil
        result = nil
        action = Task {
            defer { action = nil }
            do {
                try await operation()
                try Task.checkCancellation()
                result = success
            } catch where Task.isCancelled {}
            catch { actionError = error.localizedDescription }
        }
    }

    private func prepareRepair() {
        guard let project = repairProjects.first(where: { $0.id == selectedProject }),
              let directory = project.directory, let model = state.inboxDefaultModel else { return }
        perform(nil) {
            try await GitHubRepair.verifyCheckout(for: pull, in: directory)
            let context = try await github.repairContext(for: pull)
            try Task.checkCancellation()
            let draft = GitHubRepair.draft(for: pull, context: context)
            guard github.pulls.contains(where: { $0.id == pull.id && $0.headRefOid == pull.headRefOid }),
                  workspace.canSave, !workspace.isEditing else {
                throw GitHubAPIError("The pull request or workspace has changed. Refresh and try again.")
            }
            let inbox = workspace.inbox
            let existing = inbox.requests.first {
                $0.github?.pullID == pull.id && $0.github?.active == true && $0.status == .captured
            }
            let id = existing?.id ?? UUID()
            if existing == nil {
                guard inbox.capture("Repair \(pull.label): \(pull.title)", projectID: project.id, id: id) else {
                    throw GitHubAPIError(inbox.error ?? "Could not prepare the repair request.")
                }
            }
            guard let request = inbox.requests.first(where: { $0.id == id }) else { return }
            await workspace.startInboxChat(request, projectID: project.id, model: model, draft: draft)
            if workspace.selectedThreadID == id { didOpenChat() }
        }
    }
}
