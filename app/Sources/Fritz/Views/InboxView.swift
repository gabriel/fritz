import Fritz
import FritzUI
import SwiftUI
import Network
import UserNotifications

enum InboxItem: Identifiable {
    enum ID: Hashable {
        case request(UUID), linear(UUID)
    }

    case request(InboxRequest)
    case linear(LinearNotification)

    var id: ID {
        switch self {
        case .request(let request): .request(request.id)
        case .linear(let row): .linear(row.id)
        }
    }

    static func timeline(requests: [InboxRequest], notifications: [LinearNotification]) -> [Self] {
        let items = requests.map { ($0.updated, Self.request($0)) }
            + notifications.map { ($0.timestamp ?? .distantPast, Self.linear($0)) }
        return items.sorted { $0.0 > $1.0 }.map(\.1)
    }
}

struct InboxView: View {
    let state: FritzState
    let openModels: (ModelsLocation) -> Void
    private var workspace: WorkspaceStore { state.workspace }
    private var canUseRequestActions: Bool { workspace.canSave && !workspace.isEditing }
    @State private var selection: InboxItem.ID?
    @State private var tab: InboxTab = .open
    @State private var filter: ProjectFilter = .all
    @State private var projects: [FritzProject] = []
    @State private var showsCapture = false
    @State private var captureProjectID: UUID?
    @State private var projectError: String?
    @State private var source: Source = .all
    @State private var linearDetail: LinearNotification?
    @Environment(\.scenePhase) private var phase

    private enum Source: String, Hashable { case all = "All Sources", fritz = "Fritz", github = "GitHub", linear = "Linear" }

    private var sources: [Source] {
        var options: [Source] = [.all, .fritz]
        if state.github.hasCredential || workspace.inbox.requests.contains(where: { $0.github != nil }) {
            options.append(.github)
        }
        if state.linear.connection != nil { options.append(.linear) }
        return options
    }

    private var linearRows: [LinearNotification] {
        guard source == .all || source == .linear else { return [] }
        if case .project = filter { return [] }
        return state.linear.rows.filter { row in
            let snoozed = state.linear.isSnoozed(row)
            switch tab {
            case .open: return !snoozed && !state.linear.isRead(row)
            case .history: return !snoozed && state.linear.isRead(row)
            case .snoozed: return snoozed
            }
        }
    }
    @State private var showsGitHub = false
    @State private var gitHubPullID: String?

    private enum InboxTab: CaseIterable {
        case open, snoozed, history

        var title: LocalizedStringKey {
            switch self {
            case .open: "Open"
            case .snoozed: "Snoozed"
            case .history: "History"
            }
        }
    }

    private enum ProjectFilter: Hashable {
        case all, standalone, project(UUID)
    }

    private var rows: [InboxRequest] {
        guard source != .linear else { return [] }
        return workspace.inbox.requests.filter { request in
            if source == .github && request.github == nil { return false }
            if source == .fritz && request.github != nil { return false }
            let project = availableProject(request)
            let includesStatus = switch tab {
            case .open: request.needsAttention || request.status == .acting || request.status == .monitoring
            case .snoozed: request.isSnoozed
            case .history: !request.status.needsAttention && request.status != .acting && request.status != .monitoring
            }
            guard includesStatus else { return false }
            switch filter {
            case .all: return true
            case .standalone: return project == nil
            case .project(let id): return project?.id == id
            }
        }
    }

    var body: some View {
        let items = InboxItem.timeline(requests: rows, notifications: linearRows)
        let selected = items.first { $0.id == selection }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text("Inbox").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                statusSelector
                if sources.count > 2 {
                    Picker("Source", selection: $source) {
                        ForEach(sources, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().fixedSize()
                }
                projectSelector
                Button("GitHub", systemImage: "arrow.triangle.branch") {
                    gitHubPullID = nil
                    showsGitHub = true
                }
                .buttonStyle(FritzButtonStyle(.floating))
                .accessibilityLabel("GitHub Pull Requests")
                Button("New Request", systemImage: "plus") {
                    if case .project(let id) = filter { captureProjectID = id }
                    else { captureProjectID = nil }
                    showsCapture = true
                }
                    .buttonStyle(FritzButtonStyle(.floatingPrimary))
                    .disabled(!workspace.inbox.isAvailable)
            }
            .modifier(FritzGlassControlGroup())
            .padding(14)

            if let error = workspace.inbox.error ?? projectError ?? state.linear.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).textSelection(.enabled).padding(.horizontal, 14)
            }

            List(items, selection: $selection) { item in
                switch item {
                case .linear(let row): linearRow(row).tag(item.id)
                case .request(let request): requestRow(request).tag(item.id)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .alternatingRowBackgrounds(.disabled)
            .overlay {
                if items.isEmpty {
                    Text(tab == .history ? "No resolved requests" : tab == .snoozed ? "No snoozed requests" : "No open requests")
                        .foregroundStyle(.secondary)
                        .allowsHitTesting(false)
                }
            }

            if case .linear(let row) = selected {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Label(row.title, systemImage: row.eventIcon).font(.headline)
                    HStack(spacing: 8) {
                        Text(linearSubtitle(row, includeIssue: true))
                        if let date = row.timestamp { Text(date.formatted(date: .abbreviated, time: .shortened)) }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    if let comment = row.comment { Text(comment.body).lineLimit(5).textSelection(.enabled) }
                    HStack {
                        if row.destination != nil {
                            Button(row.issue == nil ? "View Project" : "View Issue") { linearDetail = row }
                                .buttonStyle(FritzButtonStyle(.floatingPrimary))
                        }
                        if let url = row.comment?.url ?? row.issue?.url ?? row.project?.url, url.scheme == "https" {
                            Link("Open in Linear", destination: url)
                        }
                        if !state.linear.isRead(row) { Button("Mark as Read in Fritz") { state.linear.triage(row, read: true) } }
                        Menu("More") {
                            if state.linear.isSnoozed(row) { Button("Unsnooze") { state.linear.triage(row) } }
                            else {
                                Button("Snooze for One Hour") {
                                    state.linear.triage(row, until: .now.addingTimeInterval(3600))
                                }
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .padding(.horizontal, 6)
                        .fixedSize()
                        .modifier(LinearGlassSurface(interactive: true))
                    }
                    .buttonStyle(FritzButtonStyle(.floating))
                    .modifier(FritzGlassControlGroup())
                }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
            if case .request(let request) = selected {
                Divider()
                detail(request)
                    .id(request.id)
                    .padding(14)
            }
            if state.linear.connection != nil {
                HStack {
                    if let date = state.linear.syncedAt { Text("Linear updated \(date, style: .relative) ago").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Button("Refresh Linear", systemImage: "arrow.clockwise") { Task { await state.linear.refresh(manual: true) } }
                        .buttonStyle(FritzButtonStyle(.floating, size: .small))
                        .disabled(state.linear.refreshing)
                }.padding(.horizontal, 14).padding(.vertical, 6)
            }
        }
        .sheet(item: $linearDetail) { row in
            if let route = row.destination, state.linear.connection != nil {
                LinearBrowserView(state: state, initial: route).frame(minWidth: 540, minHeight: 420)
            }
        }
        .onChange(of: sources) { _, options in
            if !options.contains(source) { source = .all }
        }
        .task(id: state.linear.connection) {
            linearDetail = nil
            guard state.linear.connection != nil else { return }
            await state.linear.refresh()
            let monitor = NWPathMonitor()
            let paths = AsyncStream<NWPath.Status> { continuation in
                monitor.pathUpdateHandler = { continuation.yield($0.status) }
                continuation.onTermination = { _ in monitor.cancel() }
                monitor.start(queue: DispatchQueue(label: "dev.fritz.linear.reachability"))
            }
            var previous: NWPath.Status?
            for await status in paths {
                if let previous, previous != .satisfied, status == .satisfied { await state.linear.refresh() }
                previous = status
            }
        }
        .onChange(of: phase) { _, next in
            if next == .active { Task { await state.linear.refresh() } }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            Task { await state.linear.refresh() }
        }
        .background(FritzWindowStyle.workspaceBackground)
        .task(id: workspace.inboxProjectRevision) {
            do {
                projects = try await workspace.repository.inboxProjects()
                projectError = nil
                if case .project(let id) = filter, !projects.contains(where: { $0.id == id }) {
                    filter = .all
                }
            } catch { projectError = error.localizedDescription }
        }
        .sheet(isPresented: $showsGitHub) {
            GitHubPullRequestsView(state: state, projects: projects, selection: $gitHubPullID)
                .frame(minWidth: 690, idealWidth: 850, minHeight: 490, idealHeight: 570)
        }
        .sheet(isPresented: $showsCapture) {
            InboxCaptureSheet(projects: projects, state: state, openModels: openModels, projectID: $captureProjectID) { projectID in
                tab = .open
                if source != .fritz { source = .all }
                if filter != .all { filter = projectID.map(ProjectFilter.project) ?? .standalone }
                selection = nil
            }
        }
    }

    @ViewBuilder private var statusSelector: some View {
        if #available(macOS 26.0, *) {
            HStack(spacing: 0) {
                ForEach(InboxTab.allCases, id: \.self) { option in
                    Button {
                        tab = option
                    } label: {
                        Text(option.title)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .background {
                                if tab == option {
                                    Capsule().fill(.tint.opacity(0.24))
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(tab == option ? .isSelected : [])
                }
            }
            .padding(3)
            .glassEffect()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("View")
            .fixedSize()
        } else {
            Picker("View", selection: $tab) {
                ForEach(InboxTab.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
        }
    }

    @ViewBuilder private var projectSelector: some View {
        if #available(macOS 26.0, *) {
            Menu {
                projectPicker.pickerStyle(.inline)
            } label: {
                projectFilterTitle
                    .lineLimit(1)
                    .frame(maxWidth: 130)
            }
            .menuStyle(.borderlessButton)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .glassEffect(.regular.interactive())
            .accessibilityLabel("Project")
            .accessibilityValue(projectFilterTitle)
            .fixedSize()
        } else {
            projectPicker.labelsHidden().fixedSize()
        }
    }

    private var projectFilterTitle: Text {
        switch filter {
        case .all:
            Text("All Projects")
        case .standalone:
            Text("No project")
        case .project(let id):
            if let project = projects.first(where: { $0.id == id }) {
                Text(project.name)
            } else {
                Text("All Projects")
            }
        }
    }

    private var projectPicker: some View {
        Picker("Project", selection: $filter) {
            Text("All Projects").tag(ProjectFilter.all)
            Text("No project").tag(ProjectFilter.standalone)
            ForEach(projects) { project in
                Text(project.name).tag(ProjectFilter.project(project.id))
            }
        }
    }

    private func linearRow(_ row: LinearNotification) -> some View {
        let unread = !state.linear.isRead(row)
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: row.eventIcon)
                .foregroundStyle(unread ? Color.accentColor : .secondary)
                .frame(width: 18)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if let issue = row.issue?.identifier {
                        Text(issue).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Text(row.title).fontWeight(unread ? .semibold : .regular).lineLimit(1)
                }
                Text(linearSubtitle(row)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let comment = row.comment {
                    Text(comment.body).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if let date = row.timestamp {
                Text(date, style: .relative)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            if unread {
                Circle().fill(Color.accentColor).frame(width: 6, height: 6).padding(.top, 5)
                    .accessibilityLabel("Unread")
            }
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }

    private func linearSubtitle(_ row: LinearNotification, includeIssue: Bool = false) -> String {
        ["Linear", includeIssue ? row.issue?.identifier : nil, row.actor?.name,
         row.issue == nil && row.project == nil ? nil : row.eventName]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func availableProject(_ request: InboxRequest) -> FritzProject? {
        projects.first { $0.id == request.projectID }
    }

    private func requestRow(_ request: InboxRequest) -> some View {
        let subtitle = request.github.map { "\($0.repository)#\($0.number) · \($0.reason.label)" }
            ?? "\(availableProject(request)?.name ?? "No project") · \(request.nextStep)"
        return VStack(alignment: .leading, spacing: 4) {
            Text(request.title)
                .lineLimit(2)
            HStack {
                Text(subtitle)
                    .lineLimit(1)
                Spacer()
                Text(request.updated, format: .relative(presentation: .named))
                    .fixedSize(horizontal: true, vertical: false)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private func detail(_ request: InboxRequest) -> some View {
        if request.status == .pending, let approval = request.approval {
            IntegrationApprovalView(approval: approval, answer: {
                workspace.resolveInboxApproval(request, approved: true, answer: $0)
            }, usesGlass: true) { workspace.resolveInboxApproval(request, approved: $0) }
        } else {
            ScrollView {
                Text(request.title).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 100)
            if let condition = request.condition {
                Text("\(condition.tab.url.absoluteString) · Every \(condition.minutes) min")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                if request.status == .monitoring {
                    Text("Next check \(condition.nextCheck, format: .relative(presentation: .named))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let outcome = request.outcome {
                Text(outcome).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        HStack {
            if let thread = request.threadID {
                Button("Open in Chat") {
                    Task { await workspace.openInboxChat(thread, entryID: request.entryID) }
                }
            }
            if let thread = request.startedThreadID {
                Button(request.threadID == nil ? "Open in Chat" : "Open Started Chat") {
                    Task { await workspace.openInboxChat(thread, entryID: nil) }
                }
            }
            Spacer()
            if request.status == .monitoring || request.status == .paused {
                Button("Stop Checking") { state.inboxConditions.stop(request.id) }
            }
            if request.status == .paused {
                Button("Resume Checking") {
                    if workspace.inbox.update(request.id, status: .monitoring) { state.inboxConditions.start() }
                }
            }
            if request.status == .matched {
                Button("Mark as Read") { workspace.inbox.update(request.id, status: .finished, outcome: request.outcome) }
            }
            if request.isSnoozed {
                Button("Unsnooze") { workspace.inbox.snooze(request.id, until: nil) }
            } else if request.status == .captured || request.status == .interrupted {
                snoozeMenu(for: request)
            }
            if let github = request.github {
                Link("Open on GitHub", destination: github.url)
                if github.active, state.github.pulls.contains(where: { $0.id == github.pullID }) {
                    Button("View Pull Request") {
                        gitHubPullID = github.pullID
                        showsGitHub = true
                    }
                }
                if request.status == .captured {
                    Button("Mark as Read") { workspace.inbox.update(request.id, status: .finished) }
                }
            } else if request.status == .captured {
                Button("Decline") { workspace.inbox.update(request.id, status: .declined) }
                Button("Start in Chat") {
                    guard let model = state.inboxDefaultModel else { return }
                    Task { await workspace.startInboxChat(request, projectID: availableProject(request)?.id, model: model) }
                }
                .buttonStyle(FritzButtonStyle(.floatingPrimary))
                .disabled(state.inboxDefaultModel == nil)
                .help(state.inboxDefaultModel == nil ? "Choose a default chat model in New Request." : "Open the request as a draft.")
            }
            if request.status == .interrupted, let thread = request.threadID {
                Button("Decline") { workspace.inbox.update(request.id, status: .declined) }
                Button("Review again in Chat") {
                    Task { await workspace.openInboxChat(thread, entryID: request.entryID, retry: request) }
                }.buttonStyle(FritzButtonStyle(.floatingPrimary))
            }
        }
        .buttonStyle(FritzButtonStyle(.floating))
        .modifier(FritzGlassControlGroup())
        .disabled(!canUseRequestActions)
    }

    @ViewBuilder private func snoozeMenu(for request: InboxRequest) -> some View {
        let menu = Menu("Snooze") {
            Button("For One Hour") {
                workspace.inbox.snooze(request.id, until: .now.addingTimeInterval(3600))
            }
            Button("Until Tomorrow") {
                let calendar = Calendar.current
                let today = calendar.startOfDay(for: .now)
                if let tomorrow = calendar.date(byAdding: .day, value: 1, to: today),
                   let morning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) {
                    workspace.inbox.snooze(request.id, until: morning)
                }
            }
        }
        .fixedSize()

        if #available(macOS 26.0, *) {
            menu
                .menuStyle(.borderlessButton)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .glassEffect(.regular.interactive(canUseRequestActions))
        } else {
            menu
        }
    }
}

private struct InboxCaptureSheet: View {
    let projects: [FritzProject]
    let state: FritzState
    let openModels: (ModelsLocation) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var text = ""
    @Binding var projectID: UUID?
    let didCapture: (UUID?) -> Void
    @State private var saveForLater = false
    @State private var reference: TabSelection?
    @State private var minutes = 5
    @State private var isSubmitting = false
    @State private var modelError: String?

    private var request: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private struct TabSelection: Hashable {
        let id: ChatMentionItem.ID
        let address: String

        init(_ item: ChatMentionItem) {
            id = item.id
            address = item.detail
        }
    }

    private var selectedTab: ChatMentionItem? {
        state.browserTabs.mentionItems.first { TabSelection($0) == reference }
    }

    private var needsModel: Bool { reference != nil || !saveForLater }

    private var modelPicker: some View {
        let installedIDs = state.providers.installedLocalModelIDs
        let models = state.inboxModels.map {
            ChatModelPickerPopover.item($0, installedLocalIDs: installedIDs, includesConnectionName: true)
        }
        let modelsByID = Dictionary(models.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ModelPickerField(
            "Default model", models: models, selectedModelID: state.inboxDefaultModel?.id,
            recentModels: state.providers.recentModels.compactMap { modelsByID[$0.id] },
            configureModels: { openModels(.remote) }, configureLocalModels: { openModels(.local) }
        ) { model in
            do {
                try state.settings.setInboxModel(model.id)
                modelError = nil
                state.workspace.error = nil
            } catch { modelError = error.localizedDescription }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("Request", text: $text, axis: .vertical)
                .lineLimit(3...8).focused($focused)
            Picker("Project", selection: $projectID) {
                Text("No project").tag(nil as UUID?)
                ForEach(projects) { project in
                    Text(project.name).tag(Optional(project.id))
                }
            }
            Picker("Check a tab", selection: $reference) {
                Text("None").tag(nil as TabSelection?)
                if let reference, selectedTab == nil {
                    Text("Tab unavailable").tag(Optional(reference))
                }
                ForEach(state.browserTabs.mentionItems) { item in
                    Text("\(item.name) — \(item.detail)").tag(Optional(TabSelection(item)))
                }
            }
            modelPicker
            if needsModel && state.inboxModels.isEmpty {
                if state.providers.isLoading {
                    ProgressView("Loading models…").controlSize(.small)
                } else {
                    Text("Set up a chat model to start requests.").foregroundStyle(.secondary)
                }
            }
            if reference != nil {
                Picker("Check every", selection: $minutes) {
                    ForEach([1, 5, 15, 60], id: \.self) { Text("\($0) min").tag($0) }
                }
                Text("Fritz reads the live tab with the selected model and notifies you once the condition is met.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Toggle("Save for Later", isOn: $saveForLater).toggleStyle(.checkbox)
            }
            if let error = modelError ?? state.workspace.inbox.error {
                Text(error).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(FritzButtonStyle(.floating))
                    .keyboardShortcut(.cancelAction)
                Button(reference != nil ? "Start Checking" : saveForLater ? "Save Request" : "Start Request", action: submit)
                    .buttonStyle(FritzButtonStyle(.floatingPrimary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(request.isEmpty || (reference != nil && selectedTab == nil)
                        || (needsModel && (state.inboxDefaultModel == nil || !state.agent.isRunning))
                        || !state.workspace.canSave || state.workspace.isEditing)
            }
            .modifier(FritzGlassControlGroup())
        }
        .disabled(isSubmitting)
        .padding(20)
        .frame(width: 440)
        .onAppear { focused = true }
    }

    private func submit() {
        guard !isSubmitting else { return }
        let model = state.inboxDefaultModel
        if reference != nil {
            guard let model else { return }
            isSubmitting = true
            Task {
                defer { isSubmitting = false }
                // Finish the system permission sheet before the first check can match.
                do { _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
                catch { state.workspace.inbox.error = error.localizedDescription }
                guard let tab = selectedTab, let url = URL(string: tab.detail) else {
                    modelError = "The referenced tab changed. Choose the tab again."
                    return
                }
                let condition = InboxCondition(tab: .init(id: tab.id.value, title: tab.name, url: url),
                                               modelID: model.id, minutes: minutes)
                state.browserTabs.saveSession()
                guard state.browserTabs.sessionError == nil else {
                    modelError = state.browserTabs.sessionError
                    return
                }
                guard state.workspace.inbox.monitor(request, projectID: projectID, condition: condition) else { return }
                state.inboxConditions.start()
                didCapture(projectID)
                dismiss()
            }
            return
        }
        isSubmitting = true
        let text = request
        let project = projectID
        let start = !saveForLater
        Task {
            defer { isSubmitting = false }
            if await state.workspace.submitInboxRequest(text, projectID: project, model: model, autoStart: start,
                                                        calendar: state.calendar, integrations: state.integrations) {
                if !start { didCapture(project) }
                dismiss()
            }
        }
    }
}
