import Fritz
import FritzUI
import SwiftUI

struct InboxView: View {
    let state: FritzState
    let openModels: (ModelsLocation) -> Void
    private var workspace: WorkspaceStore { state.workspace }
    @State private var selection: UUID?
    @State private var tab: InboxTab = .open
    @State private var filter: ProjectFilter = .all
    @State private var projects: [FritzProject] = []
    @State private var showsCapture = false
    @State private var projectError: String?

    private enum InboxTab { case open, snoozed, history }

    private enum ProjectFilter: Hashable {
        case all, standalone, project(UUID)
    }

    private var rows: [InboxRequest] {
        workspace.inbox.requests.filter { request in
            let project = availableProject(request)
            let includesStatus = switch tab {
            case .open: request.needsAttention || request.status == .acting
            case .snoozed: request.isSnoozed
            case .history: !request.status.needsAttention && request.status != .acting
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
                Picker("View", selection: $tab) {
                    Text("Open").tag(InboxTab.open)
                    Text("Snoozed").tag(InboxTab.snoozed)
                    Text("History").tag(InboxTab.history)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                .modifier(InboxGlassPicker())
                Picker("Project", selection: $filter) {
                    Text("All Projects").tag(ProjectFilter.all)
                    Text("No project").tag(ProjectFilter.standalone)
                    ForEach(projects) { project in
                        Text(project.name).tag(ProjectFilter.project(project.id))
                    }
                }
                .labelsHidden()
                .fixedSize()
                .modifier(InboxGlassPicker())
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
        .clipShape(RoundedRectangle(cornerRadius: FritzWindowStyle.cornerRadius, style: .continuous))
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
            if request.isSnoozed {
                Button("Unsnooze") { workspace.inbox.snooze(request.id, until: nil) }
            } else if request.status == .captured || request.status == .interrupted {
                Menu("Snooze") {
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
                .modifier(InboxGlassPicker())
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
        .disabled(workspace.isEditing || !workspace.canSave)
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
    @State private var autoStart = true
    @State private var isSubmitting = false
    @State private var modelError: String?

    private var request: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Request").font(.headline)
            TextField("Request", text: $text, axis: .vertical)
                .lineLimit(3...8).focused($focused)
            Picker("Project", selection: $projectID) {
                Text("No project").tag(nil as UUID?)
                ForEach(projects) { project in
                    Text(project.name).tag(Optional(project.id))
                }
            }
            .modifier(InboxGlassPicker())
            Picker("Default model", selection: Binding(
                get: { state.inboxDefaultModel?.id },
                set: { id in
                    guard let id else { return }
                    do {
                        try state.settings.setInboxModel(id)
                        modelError = nil
                        state.workspace.error = nil
                    } catch { modelError = error.localizedDescription }
                }
            )) {
                Text("Choose a chat model").tag(nil as String?)
                ForEach(state.inboxModels) { model in
                    Text([model.displayName, model.connectionName].compactMap { $0 }.joined(separator: " · "))
                        .tag(Optional(model.id))
                }
            }
            .disabled(state.inboxModels.isEmpty)
            .modifier(InboxGlassPicker())
            if state.inboxModels.isEmpty {
                if state.providers.isLoading {
                    ProgressView("Loading models…").controlSize(.small)
                } else {
                    Text("Set up a chat model to accept requests.").foregroundStyle(.secondary)
                    HStack {
                        Button("Local Models") { openModels(.local) }
                        Button("Remote Models") { openModels(.remote) }
                    }
                    .buttonStyle(FritzButtonStyle(.floating))
                    .modifier(FritzGlassControlGroup())
                }
            }
            Toggle("Auto start", isOn: $autoStart).toggleStyle(.checkbox)
            if let error = modelError ?? state.workspace.inbox.error {
                Text(error).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(FritzButtonStyle(.floating))
                    .keyboardShortcut(.cancelAction)
                Button(autoStart ? "Start Request" : "Save Request", action: submit)
                    .buttonStyle(FritzButtonStyle(.floatingPrimary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(request.isEmpty || state.inboxDefaultModel == nil || !state.agent.isRunning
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
        guard !isSubmitting, let model = state.inboxDefaultModel else { return }
        isSubmitting = true
        let text = request
        let project = projectID
        let start = autoStart
        Task {
            defer { isSubmitting = false }
            if await state.workspace.submitInboxRequest(text, projectID: project, model: model, autoStart: start,
                                                        calendar: state.calendar, integrations: state.integrations) {
                dismiss()
            }
        }
    }
}

private struct InboxGlassPicker: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.padding(4).glassEffect(.regular, in: .capsule)
        } else {
            content
        }
    }
}
