import SwiftUI

enum MessageItem {
    case inbox(InboxItem)
    case pull(GitHubPullRequest)
    case record(LinearRecord, LinearCollection)

    var request: InboxRequest? {
        if case .inbox(.request(let request)) = self { return request }
        return nil
    }

    var subject: String {
        switch self {
        case .pull(let pull): pull.label
        case .record(let record, _): record.title
        case .inbox(.linear(let row)): (row.issue ?? row.project)?.title ?? row.title
        case .inbox(.request(let request)):
            request.github.map { "\($0.repository)#\($0.number)" } ?? request.title
        }
    }

    @MainActor func context(in state: FritzState) -> String {
        switch self {
        case .pull(let pull): pull.messageContext
        case .record(let record, let category): "Linear \(category.rawValue) · \(record.messageContext)"
        case .inbox(let item): item.context(in: state).messageContext
        }
    }

    @MainActor func pull(in state: FritzState) -> GitHubPullRequest? {
        if case .pull(let pull) = self { return pull }
        guard let alert = request?.github, alert.active, alert.accountID == state.github.account?.id else { return nil }
        return state.github.pulls.first { $0.id == alert.pullID && (alert.head == nil || alert.head == $0.headRefOid) }
    }

    @MainActor func trigger(in state: FritzState) -> ItemWorkflow.Trigger? {
        if let pull = pull(in: state), let account = state.github.account {
            return .checks(account: account.id, pullID: pull.id, existingFailure: pull.hasFailingChecks ? pull.headRefOid : nil)
        }
        guard let identity = state.linear.connection else { return nil }
        let record: LinearRecord?
        switch self {
        case .inbox(.linear(let row)): record = row.issue ?? row.project
        case .record(let value, let category): record = category == .teams ? nil : value
        default: record = nil
        }
        guard let record else { return nil }
        return .notification(identity: identity, recordID: record.id, after: .now)
    }
}

struct ItemMessageRow<Content: View>: View {
    let state: FritzState
    let item: MessageItem
    let selected: Bool
    @ViewBuilder let content: () -> Content
    @State private var hovered = false
    @State private var composing = false
    @State private var inspection: InboxItemContext?

    var body: some View {
        HStack(spacing: 8) {
            content().frame(maxWidth: .infinity, alignment: .leading)
            if case .inbox(let inboxItem) = item {
                Button("Debug Inbox Item", systemImage: "ladybug") {
                    inspection = inboxItem.context(in: state)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Debug Inbox Item")
                .opacity(hovered || selected || inspection != nil ? 1 : 0)
                .allowsHitTesting(hovered || selected)
                .sheet(item: $inspection) { InboxDebugSheet(context: $0) }
            }
            Button("Message Fritz", systemImage: "message") { composing = true }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Message Fritz")
                .opacity(hovered || selected || composing ? 1 : 0)
                .allowsHitTesting(hovered || selected)
                .sheet(isPresented: $composing) { ItemMessageSheet(state: state, item: item) }
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .listRowSeparatorTint(Color(nsColor: .separatorColor).opacity(0.5))
    }
}

private struct InboxDebugSheet: View {
    @Environment(\.dismiss) private var dismiss
    let context: InboxItemContext

    var body: some View {
        VStack(spacing: 12) {
            ScrollView {
                Text(verbatim: json)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding()
        .frame(width: 600, height: 460)
        .navigationTitle("Inbox Item Data")
    }

    private var json: String {
        do { return try context.debugJSON() }
        catch { return "Could not display this item. \(error.localizedDescription)" }
    }
}

private struct ItemMessageSheet: View {
    let state: FritzState
    let item: MessageItem
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var instruction = ""
    @State private var projects: [FritzProject] = []
    @State private var projectID: UUID?
    @State private var automate = false
    @State private var access: ProjectAccess = .readOnly
    @State private var error: String?
    @State private var preparing = false
    @State private var loadingProjects = true

    private var workspace: WorkspaceStore { state.workspace }
    private var project: FritzProject? { projects.first { $0.id == projectID } }
    private var text: String { instruction.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var needsCheckout: Bool { automate && item.pull(in: state) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(item.subject).font(.headline).lineLimit(2)
            TextField("Message Fritz", text: $instruction, axis: .vertical)
                .lineLimit(3...6).focused($focused)
            if let trigger = item.trigger(in: state) {
                Picker("Start", selection: $automate) {
                    Text("Now").tag(false)
                    Text(trigger.title).tag(true)
                }
            }
            Picker("Project", selection: $projectID) {
                Text("No project").tag(UUID?.none)
                ForEach(projects) { Text($0.name).tag(Optional($0.id)) }
            }
            if automate {
                if let model = state.inboxDefaultModel {
                    Text("Run once with \(model.displayName)").font(.callout)
                    if needsCheckout && project?.directory == nil {
                        Text("Choose a project with this PR checked out.").foregroundStyle(.secondary)
                    } else if project?.directory != nil {
                        Picker("Folder access", selection: $access) {
                            ForEach(ProjectAccess.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        Text(access.detail).font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("Choose a default model in Inbox → New Request.").foregroundStyle(.secondary)
                }
            }
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(automate ? "Create Workflow" : "Open in Chat") {
                    Task { await submit() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!workspace.canSave || workspace.isEditing || (projectID != nil && project == nil)
                    || (automate && (text.isEmpty || state.inboxDefaultModel == nil || item.trigger(in: state) == nil))
                    || (needsCheckout && project?.directory == nil))
            }
        }
        .disabled(preparing || loadingProjects)
        .padding(20).frame(width: 440)
        .task {
            access = state.settings.defaultProjectAccess
            do {
                projects = try await workspace.repository.inboxProjects()
                projectID = projects.first { $0.id == item.request?.projectID }?.id
            } catch { self.error = error.localizedDescription }
            loadingProjects = false
            focused = true
        }
    }

    private func submit() async {
        guard !preparing else { return }
        preparing = true
        defer { preparing = false }
        let pull = item.pull(in: state)
        let model = state.inboxDefaultModel
        do {
            var context = item.context(in: state)
            if let pull, let directory = project?.directory {
                try await GitHubRepair.verifyCheckout(for: pull, in: directory)
                if !automate {
                    let details = try await state.github.repairContext(for: pull)
                    context += "\n" + details.excerpt()
                }
            }
            if let pull, !state.github.pulls.contains(where: { $0.id == pull.id && $0.headRefOid == pull.headRefOid }) {
                error = "This pull request changed. Close this sheet and select it again."
                return
            }
            if automate {
                guard let trigger = item.trigger(in: state), let model else { return }
                let workflow = ItemWorkflow(trigger: trigger, subject: item.subject, modelID: model.id,
                                            directory: project?.directory, access: access)
                guard workspace.inbox.watch(text, projectID: projectID, workflow: workflow) else {
                    error = workspace.inbox.error ?? "Could not save this workflow."
                    return
                }
                state.inboxConditions.start()
            } else {
                let captured = item.request.flatMap { $0.status == .captured && $0.github == nil ? $0 : nil }
                let draft = if text.isEmpty, let captured { captured.title } else { itemPrompt(text, context: context) }
                await workspace.openItemChat(draft, projectID: projectID, model: model, captured: captured)
                guard workspace.destination == .chat else {
                    error = workspace.error ?? "Could not open Chat."
                    return
                }
            }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
