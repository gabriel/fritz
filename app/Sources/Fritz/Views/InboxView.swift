import Fritz
import FritzUI
import SwiftUI

struct InboxView: View {
    let state: FritzState
    let openModels: (ModelsLocation) -> Void
    private var workspace: WorkspaceStore { state.workspace }
    private var canUseRequestActions: Bool { workspace.canSave && !workspace.isEditing }
    @State private var selection: UUID?
    @State private var tab: InboxTab = .open
    @State private var filter: ProjectFilter = .all
    @State private var projects: [FritzProject] = []
    @State private var showsCapture = false
    @State private var projectError: String?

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
        workspace.inbox.requests.filter { request in
            let project = availableProject(request)
            let includesStatus = switch tab {
            case .open: request.needsAttention || [.acting, .watching, .watchPaused].contains(request.status)
            case .snoozed: request.isSnoozed
            case .history: !request.status.needsAttention && ![.acting, .watching, .watchPaused].contains(request.status)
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
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text("Inbox").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                statusSelector
                projectSelector
                Button("New Request", systemImage: "plus") { showsCapture = true }
                    .buttonStyle(FritzButtonStyle(.floatingPrimary))
                    .disabled(!workspace.inbox.isAvailable)
            }
            .modifier(FritzGlassControlGroup())
            .padding(14)

            if let error = workspace.inbox.error ?? projectError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).textSelection(.enabled).padding(.horizontal, 14)
            }

            Table(rows, selection: $selection) {
                TableColumn("Request") { request in
                    Text(request.title).lineLimit(1)
                }.width(min: 140, ideal: 300)
                TableColumn("Project") { request in
                    Text(availableProject(request)?.name ?? "No project").lineLimit(1)
                }.width(min: 84, ideal: 140)
                TableColumn("Next Step") { request in
                    Text(request.nextStep).lineLimit(1)
                }.width(min: 115, ideal: 150)
                TableColumn("Updated") { request in
                    Text(request.updated, format: .relative(presentation: .named))
                }.width(min: 65, ideal: 95)
            }
            .alternatingRowBackgrounds(.disabled)
            .overlay {
                if rows.isEmpty {
                    Text(tab == .history ? "No resolved requests" : tab == .snoozed ? "No snoozed requests" : "No open requests")
                        .foregroundStyle(.secondary)
                        .allowsHitTesting(false)
                }
            }

            if let request = rows.first(where: { $0.id == selection }) {
                Divider()
                detail(request)
                    .id(request.id)
                    .padding(14)
            }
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
        .sheet(isPresented: $showsCapture) {
            InboxCaptureSheet(projects: projects, state: state, openModels: openModels)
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

    private func availableProject(_ request: InboxRequest) -> FritzProject? {
        projects.first { $0.id == request.projectID }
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
            if let watch = request.watch {
                Text(watch.url.absoluteString).textSelection(.enabled)
                if request.status == .watching {
                    Text("Next check \(watch.nextCheck.formatted()) · Every \(watch.minutes) min").foregroundStyle(.secondary)
                    if let issue = watch.issue { Text(issue).foregroundStyle(.orange) }
                }
            }
            if let outcome = request.outcome {
                ScrollView { Text(outcome).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                    .frame(maxHeight: 160).foregroundStyle(.secondary)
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
            if request.status == .sectionChanged {
                Button("Mark Reviewed") { workspace.inbox.update(request.id, status: .finished) }
            }
            if request.status == .watching || request.status == .watchPaused {
                Button("Stop Watching") { workspace.inbox.update(request.id, status: .finished) }
                if request.status == .watching {
                    Button("Pause") { workspace.inbox.update(request.id, status: .watchPaused) }
                    Button("Check Now") { Task { await workspace.inbox.check(request.id) } }
                        .disabled(workspace.inbox.checkingID != nil)
                } else {
                    Button("Resume") { workspace.inbox.update(request.id, status: .watching) }
                }
            }
            if request.isSnoozed {
                Button("Unsnooze") { workspace.inbox.snooze(request.id, until: nil) }
            } else if request.status == .captured || request.status == .interrupted {
                snoozeMenu(for: request)
            }
            if request.status == .captured {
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
    @State private var projectID: UUID?
    @State private var website = false
    @State private var saveForLater = false
    @State private var isSubmitting = false
    @State private var modelError: String?

    private var request: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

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
            Picker("Request type", selection: $website) {
                Text("Chat").tag(false)
                Text("Website Watch").tag(true)
            }.pickerStyle(.segmented)
            if !website {
                TextField("Request", text: $text, axis: .vertical)
                    .lineLimit(3...8).focused($focused)
            }
            Picker("Project", selection: $projectID) {
                Text("No project").tag(nil as UUID?)
                ForEach(projects) { project in
                    Text(project.name).tag(Optional(project.id))
                }
            }
            if website {
                SectionWatchForm(inbox: state.workspace.inbox, projectID: projectID)
            } else {
                modelPicker
                if state.inboxModels.isEmpty {
                    if state.providers.isLoading {
                        ProgressView("Loading models…").controlSize(.small)
                    } else {
                        Text("Set up a chat model to accept requests.").foregroundStyle(.secondary)
                    }
                }
                Toggle("Save for Later", isOn: $saveForLater).toggleStyle(.checkbox)
                if let error = modelError ?? state.workspace.inbox.error {
                    Text(error).foregroundStyle(.red)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .buttonStyle(FritzButtonStyle(.floating))
                        .keyboardShortcut(.cancelAction)
                    Button(saveForLater ? "Save Request" : "Start Request", action: submit)
                        .buttonStyle(FritzButtonStyle(.floatingPrimary))
                        .keyboardShortcut(.defaultAction)
                        .disabled(request.isEmpty || state.inboxDefaultModel == nil || !state.agent.isRunning
                            || !state.workspace.canSave || state.workspace.isEditing)
                }
                .modifier(FritzGlassControlGroup())
            }
        }
        .disabled(isSubmitting)
        .padding(20)
        .frame(width: 440)
        .onAppear { focused = true }
    }

    private func submit() {
        guard !isSubmitting, let model = state.inboxDefaultModel else { return }
        isSubmitting = true
        let text = request
        let project = projectID
        let start = !saveForLater
        Task {
            defer { isSubmitting = false }
            if await state.workspace.submitInboxRequest(text, projectID: project, model: model, autoStart: start,
                                                        calendar: state.calendar, integrations: state.integrations) {
                dismiss()
            }
        }
    }
}
