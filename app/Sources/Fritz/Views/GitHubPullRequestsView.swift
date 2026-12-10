import SwiftUI

struct GitHubWorkspaceView: View {
    let state: FritzState
    @State private var projects: [FritzProject] = []
    @State private var selection: String?

    var body: some View {
        GitHubPullRequestsView(state: state, projects: projects, selection: $selection, isSheet: false)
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
        return github.pulls.filter { pull in
            (repository == nil || pull.fullName == repository) && filter.includes(pull, login: login)
                && (search.isEmpty || "\(pull.label) \(pull.title)".localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("GitHub Pull Requests").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if github.isSyncing { ProgressView().controlSize(.small).accessibilityLabel("Syncing GitHub") }
                Button("GitHub Settings…", action: showSettings)
                Button("Refresh", systemImage: "arrow.clockwise") { github.refresh() }
                    .disabled(!github.hasSelection || github.isSyncing || !github.canRefresh)
                if isSheet { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
            }
            if let error = github.syncError ?? github.setupError {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            }

            if github.hasSelection, let login = github.account?.login {
                ViewThatFits(in: .horizontal) {
                    HStack { filters }
                    VStack(alignment: .leading) { filters }
                }
                GeometryReader { geometry in
                    if geometry.size.width >= 625 {
                        HSplitView {
                            pullList.frame(minWidth: 230)
                            detail(login: login).frame(minWidth: 345, maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else if visiblePulls.contains(where: { $0.id == selection }) {
                        VStack(alignment: .leading) {
                            Button("Pull Requests", systemImage: "chevron.left") { selection = nil }
                            detail(login: login)
                        }
                    } else {
                        pullList
                    }
                }

                if let lastSync = github.lastSync {
                    Text("Last synced \(lastSync, format: .relative(presentation: .named))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Spacer()
                Text(github.account == nil ? "Connect a GitHub account in Settings." : "Select organizations or repositories in GitHub Settings.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity)
                Spacer()
            }
        }
        .padding(16)
        .onChange(of: github.selectedRepositories.map(\.fullName)) { _, names in
            if let repository, !names.contains(repository) { self.repository = nil }
        }
    }

    @ViewBuilder private var filters: some View {
        Picker("Repository", selection: $repository) {
            Text("All Repositories").tag(String?.none)
            ForEach(github.selectedRepositories) { repo in
                Text(repo.fullName).tag(Optional(repo.fullName))
            }
        }
        Picker("Filter", selection: $filter) {
            ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
        }
        TextField("Search pull requests", text: $search)
    }

    private var pullList: some View {
        List(visiblePulls, selection: $selection) { pull in
            VStack(alignment: .leading, spacing: 4) {
                Text(pull.title).lineLimit(2)
                Text(pull.label).font(.caption).foregroundStyle(.secondary)
            }
            .padding(.vertical, 3)
            .tag(pull.id)
        }
        .overlay {
            if visiblePulls.isEmpty {
                Text(github.isSyncing ? "Syncing pull requests…" : "No matching pull requests")
                    .foregroundStyle(.secondary).allowsHitTesting(false)
            }
        }
    }

    private func detail(login: String) -> some View {
        Group {
            if let pull = visiblePulls.first(where: { $0.id == selection }) {
                GitHubPullDetail(pull: pull, login: login, state: state, projects: projects) { if isSheet { dismiss() } }
                    .id(pull.id)
            } else if let repo = github.selectedRepositories.first(where: { $0.fullName == repository }) {
                VStack(alignment: .leading, spacing: 10) {
                    Link(repo.fullName, destination: repo.url)
                    Link("Issues", destination: repo.url.appending(path: "issues"))
                    Link("Actions", destination: repo.url.appending(path: "actions"))
                    Spacer()
                }
                .padding(12)
            } else {
                Text("Select a pull request").foregroundStyle(.secondary)
            }
        }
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
    let didOpenChat: () -> Void
    @State private var runs: [GitHubRun] = []
    @State private var runError: String?
    @State private var isLoadingRuns = false
    @State private var runRevision = 0
    @State private var selectedProject: UUID?
    @State private var comment = ""
    @State private var actionError: String?
    @State private var result: String?
    @State private var action: Task<Void, Never>?
    @State private var rerunConfirmation: GitHubRun?
    @State private var reviewConfirmation: GitHubClient.Review?
    @State private var confirmsMerge = false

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
                        perform("Comment posted.") { try await github.comment(text, on: pull); comment = "" }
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
                    comment = ""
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
