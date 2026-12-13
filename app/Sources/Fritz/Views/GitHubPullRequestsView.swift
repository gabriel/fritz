import FritzUI
import SwiftUI

struct GitHubWorkspaceView: View {
    let state: FritzState
    @State private var selection: String?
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

            if github.hasSelection, github.account != nil {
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
                pullList
                if let lastSync = github.lastSync {
                    Text("Last synced \(lastSync, format: .relative(presentation: .named))")
                        .font(.caption)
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
            let selected = selection == pull.id
            ItemMessageRow(state: state, item: .pull(pull), selected: selected) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(pull.title).fontWeight(.medium).lineLimit(selected ? 2 : 1)
                    HStack(spacing: 8) {
                        Text(pull.label).lineLimit(1)
                        if pull.hasFailingChecks {
                            Label("Checks failing", systemImage: "exclamationmark.circle")
                                .foregroundStyle(.orange)
                        }
                        Spacer(minLength: 0)
                        if let updated = try? Date.ISO8601FormatStyle().parse(pull.updatedAt) {
                            Text(updated, format: .relative(presentation: .numeric, unitsStyle: .abbreviated))
                                .monospacedDigit().lineLimit(1)
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Color(nsColor: .tertiarySystemFill), in: Capsule())
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    if selected {
                        HStack {
                            Text(pull.summary).lineLimit(1).foregroundStyle(.secondary)
                            Link("Open on GitHub", destination: pull.url).fixedSize()
                        }
                        .font(.caption)
                    }
                }
            }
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

    private func showSettings() {
        state.selectSettings(.github)
        openSettings()
    }
}
