import FormsUI
import FritzUI
import SwiftUI
import UniformTypeIdentifiers

struct ProjectsSidebar: View {
    let workspace: WorkspaceStore
    @Binding var editor: ProjectEditorRequest?
    @State private var collapsed: Set<UUID> = []

    private var selection: Binding<UUID?> {
        Binding(get: { workspace.selectedChat?.threadID }, set: { id in
            guard let id, id != workspace.selectedChat?.threadID,
                  workspace.sessions.contains(where: { $0.id == id && !$0.archived }) else { return }
            Task { await workspace.switchChat(to: id) }
        })
    }

    var body: some View {
        let chats = Dictionary(grouping: workspace.sessions.filter { !$0.archived }, by: \.projectID)
        ScrollViewReader { proxy in
            List(selection: selection) {
                group(nil, chats: chats[ChatRepository.standaloneID] ?? [])
                if !workspace.projects.isEmpty {
                    Section("Projects") {
                        ForEach(workspace.projects) { project in
                            group(project, chats: chats[project.id] ?? [])
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .disabled(!workspace.canSwitchChat)
            .onChange(of: workspace.selectedChat?.threadID, initial: true) {
                guard let chat = workspace.selectedChat else { return }
                collapsed.remove(chat.projectID)
                proxy.scrollTo(chat.threadID)
            }
        }
        .onChange(of: workspace.selectedChat?.isResponding) { previous, responding in
            if previous == true && responding == false {
                Task {
                    do { try await workspace.refreshSessions() }
                    catch { workspace.error = error.localizedDescription }
                }
            }
        }
        .toolbar {
            Button("New Project", systemImage: "folder.badge.plus") { editor = ProjectEditorRequest() }
                .help("New Project (⇧⌘N)")
                .disabled(!workspace.canSwitchChat)
        }
    }

    private func group(_ project: FritzProject?, chats: [ChatRepository.Session]) -> some View {
        let id = project?.id ?? ChatRepository.standaloneID
        let name = project?.name ?? "Chats"
        return DisclosureGroup(isExpanded: Binding(
            get: { !collapsed.contains(id) },
            set: { if $0 { collapsed.remove(id) } else { collapsed.insert(id) } }
        )) {
            ForEach(chats) { chat in
                Text(verbatim: chat.title).lineLimit(1)
                    .help(chat.title)
                    .tag(chat.id)
            }
        } label: {
            HStack {
                Label(name, systemImage: project == nil ? "bubble.left.and.bubble.right" : "folder")
                    .lineLimit(1)
                    .help(project?.folder?.path ?? name)
                Spacer(minLength: 2)
                if let project {
                    Button("Project Settings", systemImage: "ellipsis.circle") {
                        editor = ProjectEditorRequest(project: project)
                    }
                    .labelStyle(.iconOnly)
                    .help("Project Settings")
                    .accessibilityLabel("Settings for \(name)")
                }
                Button("New Chat", systemImage: "square.and.pencil") {
                    Task { await workspace.switchChat(in: id) }
                }
                .labelStyle(.iconOnly)
                .disabled(workspace.selectedChat?.projectID == id && !workspace.canStartChat)
                .help(project == nil ? "New Chat Outside a Project" : "New Chat in \(name)")
                .accessibilityLabel(project == nil ? "New Chat Outside a Project" : "New Chat in \(name)")
            }
            .buttonStyle(FritzButtonStyle(.inline))
            .contextMenu {
                Button("New Chat", systemImage: "square.and.pencil") {
                    Task { await workspace.switchChat(in: id) }
                }
                .disabled(workspace.selectedChat?.projectID == id && !workspace.canStartChat)
                if let project {
                    Button("Project Settings…", systemImage: "gearshape") {
                        editor = ProjectEditorRequest(project: project)
                    }
                }
            }
        }
    }
}

struct ProjectEditorRequest: Identifiable {
    let id = UUID()
    var project: FritzProject?
    var orchestration = false
}

struct ProjectEditor: View {
    let state: FritzState
    let creating: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var draft: FritzProject
    @State private var usesFolder: Bool
    @State private var choosingFolder = false
    @State private var orchestration: Bool
    @State private var custom: Bool
    @State private var policy: OrchestrationSetup
    @State private var setup: DecisionSetup?
    @State private var saving = false
    @State private var error: String?

    init(state: FritzState, request: ProjectEditorRequest) {
        self.state = state
        creating = request.project == nil
        _draft = State(initialValue: request.project ?? FritzProject())
        _usesFolder = State(initialValue: creating || request.project?.folder != nil)
        _orchestration = State(initialValue: request.orchestration)
        let override = request.project?.configuration.orchestration
        _custom = State(initialValue: override != nil)
        _policy = State(initialValue: override ?? state.settings.orchestrationSetup)
    }

    var body: some View {
        FritzDialog(creating ? "New Project" : "Project Settings · \(draft.name)", separatesActions: true) {
            Picker("Project Settings", selection: $orchestration) {
                Text("General").tag(false)
                Text("Orchestration").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 260)
            .frame(maxWidth: .infinity)
            if orchestration {
                Toggle("Customize Orchestration", isOn: $custom)
                    .toggleStyle(.switch)
                    .padding(.horizontal, 24)
                if custom {
                    FritzOrchestrationSettingsView(state: state, setup: $setup,
                                                   projectID: creating ? nil : draft.id,
                                                   policy: projectPolicy)
                } else {
                    Text("Using app defaults from Settings → Orchestration.")
                        .foregroundStyle(.secondary).padding(.horizontal, 24)
                }
            } else {
                general
            }
            if let error {
                Text(error).foregroundStyle(.red).padding(.horizontal, 24)
            }
        } actions: {
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(creating ? "Create Project" : "Save", action: save)
                .keyboardShortcut(.defaultAction)
                .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !state.workspace.canSwitchChat)
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .padding(.top, 12)
        .frame(width: 540, height: 480)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            do {
                let folder = try result.get()
                draft.folder = folder
                if draft.name.isEmpty { draft.name = folder.lastPathComponent }
                error = nil
            } catch { self.error = error.localizedDescription }
        }
    }

    private var projectPolicy: Binding<OrchestrationSetup> {
        Binding(get: { policy }, set: { value in
            policy = value
            if !value.routing.configured { policy.workers = false }
        })
    }

    private var general: some View {
        GroupedForm {
            Section {
                FormRow("Name") {
                    TextField("Name", text: $draft.name, prompt: Text("Project name"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
                FormToggle("Project Folder", isOn: $usesFolder)
                if usesFolder {
                    let path = (draft.folder ?? FritzProject.defaultFolder(name: draft.name)).path
                    HStack {
                        Text((path as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle).help(path)
                        Spacer()
                        if draft.folder != nil {
                            Button("Use Default") { draft.folder = nil }
                        }
                        Button("Choose…") { choosingFolder = true }
                    }
                }
            } footer: {
                if usesFolder {
                    Text("Chats in this project have read-only access. Folder instructions and requested files can reach the model.")
                }
            }
            Section {
                TextField("Project instructions", text: $draft.instructions, axis: .vertical)
                    .lineLimit(3...6)
                    .textFieldStyle(.roundedBorder)
            } header: {
                Text("Instructions")
            } footer: {
                Text("Leave blank to use the default chat instructions.")
            }
        }
    }

    private func save() {
        var project = draft
        let createFolder = usesFolder && draft.folder == nil
        project.folder = usesFolder ? draft.folder ?? FritzProject.defaultFolder(name: draft.name) : nil
        project.configuration.orchestration = custom ? policy : nil
        saving = true
        Task {
            defer { saving = false }
            do {
                try await state.workspace.saveProject(project, creatingFolder: createFolder)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
