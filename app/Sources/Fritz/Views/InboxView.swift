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
        // The browser inspector can leave less space than the two pane minimums.
        ScrollView(.horizontal) {
            inboxContent
                .containerRelativeFrame(.horizontal) { width, _ in max(width, 510) }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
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

    private var inboxContent: some View {
        let items = InboxItem.timeline(requests: rows, notifications: linearRows)
        let selected = items.first { $0.id == selection }
        return VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    heading
                    Spacer()
                    filters
                    inboxActions
                }
                VStack(spacing: 10) {
                    HStack(spacing: 12) {
                        heading
                        Spacer()
                        inboxActions
                    }
                    HStack(spacing: 12) { filters }
                }
            }
            .modifier(FritzGlassControlGroup())
            .padding(14)

            if let error = workspace.inbox.error ?? projectError ?? state.linear.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).textSelection(.enabled).padding(.horizontal, 14)
            }

            HSplitView {
                inboxList(items)
                    .frame(minWidth: 220, idealWidth: 320, maxWidth: 540)
                detailPane(selected)
                    .frame(minWidth: 280, maxWidth: .infinity)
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
    }

    private var heading: some View {
        Text("Inbox").font(.headline).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var filters: some View {
        statusSelector
        if sources.count > 2 {
            Picker("Source", selection: $source) {
                ForEach(sources, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().fixedSize()
        }
        projectSelector
    }

    @ViewBuilder private var inboxActions: some View {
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

    private func inboxList(_ items: [InboxItem]) -> some View {
        List(items, selection: $selection) { item in
            Group {
                switch item {
                case .linear(let row): linearRow(row, selected: selection == item.id)
                case .request(let request): requestRow(request, selected: selection == item.id)
                }
            }
            .padding(.vertical, 7)
            .listRowSeparatorTint(Color(nsColor: .separatorColor).opacity(0.5))
            .tag(item.id)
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
    }

    private func detailPane(_ selected: InboxItem?) -> some View {
        // Keep the split pane stable while resetting scroll position and approval state.
        VStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch selected {
                    case .linear(let row): linearDetailView(row)
                    case .request(let request): detail(request)
                    case nil: EmptyView()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
            }
            .id(selected?.id)
        }
    }

    private func rowMetadata(_ subtitle: String, date: Date?, selected: Bool) -> some View {
        let layout = selected ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Text(subtitle)
                .lineLimit(selected ? 3 : 1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let date {
                Group {
                    if selected {
                        Text(date, format: .dateTime.month().day().year().hour().minute())
                    } else {
                        Text(date, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                    }
                }
                .monospacedDigit()
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color(nsColor: .tertiarySystemFill), in: Capsule())
                .layoutPriority(1)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func linearRow(_ row: LinearNotification, selected: Bool) -> some View {
        let unread = !state.linear.isRead(row)
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: row.eventIcon)
                .foregroundStyle(unread ? Color.accentColor : .secondary)
                .frame(width: 18)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(row.title).fontWeight(unread ? .semibold : .regular).lineLimit(selected ? 4 : 2)
                rowMetadata(linearSubtitle(row), date: row.timestamp, selected: selected)
                if selected, let comment = row.comment {
                    Text(comment.body).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            if unread {
                Circle().fill(Color.accentColor).frame(width: 6, height: 6).padding(.top, 5)
                    .accessibilityLabel("Unread")
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func linearDetailView(_ row: LinearNotification) -> some View {
        Label(row.title, systemImage: row.eventIcon).font(.headline)
        VStack(alignment: .leading, spacing: 4) {
            Text(linearSubtitle(row))
            if let date = row.timestamp { Text(date.formatted(date: .abbreviated, time: .shortened)) }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        if let comment = row.comment { Text(comment.body).textSelection(.enabled) }
        WrappingHStackLayout(spacing: 8) {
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
    }

    private func linearSubtitle(_ row: LinearNotification) -> String {
        ["Linear", row.issue?.identifier, row.actor?.name,
         row.issue == nil && row.project == nil ? nil : row.eventName]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func availableProject(_ request: InboxRequest) -> FritzProject? {
        projects.first { $0.id == request.projectID }
    }

    private func requestRow(_ request: InboxRequest, selected: Bool) -> some View {
        let subtitle = request.github.map { "\($0.repository)#\($0.number) · \($0.reason.label)" }
            ?? "\(availableProject(request)?.name ?? "No project") · \(request.nextStep)"
        return VStack(alignment: .leading, spacing: 5) {
            Text(request.title)
                .fontWeight(.medium)
                .lineLimit(selected ? 4 : 2)
            rowMetadata(subtitle, date: request.updated, selected: selected)
            if selected {
                Group {
                    if let until = request.snoozedUntil {
                        Text("Snoozed until \(until, format: .dateTime.month().day().hour().minute())")
                    } else if let outcome = request.outcome {
                        Text(outcome)
                    } else if let approval = request.approval, !approval.destination.isEmpty {
                        Text(approval.destination)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            }
        }
    }

    @ViewBuilder private func detail(_ request: InboxRequest) -> some View {
        if request.status == .pending, let approval = request.approval {
            IntegrationApprovalView(approval: approval, answer: {
                workspace.resolveInboxApproval(request, approved: true, answer: $0)
            }, usesGlass: true) { workspace.resolveInboxApproval(request, approved: $0) }
        } else {
            Text(request.title).font(request.github == nil ? .body : .headline).textSelection(.enabled)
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
        WrappingHStackLayout(spacing: 8) {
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
