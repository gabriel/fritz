import FormsUI
import Fritz
import FritzUI
import SwiftUI
import UniformTypeIdentifiers

struct ProjectsSidebar: View {
    let workspace: WorkspaceStore
    @Binding var editor: ProjectEditorRequest?

    private var selection: Binding<UUID?> {
        Binding(get: { workspace.selectedChat?.projectID }, set: { id in
            guard let id, id != workspace.selectedChat?.projectID else { return }
            Task { await workspace.switchProject(to: id) }
        })
    }

    var body: some View {
        ScrollViewReader { proxy in
            List(selection: selection) {
                Label("Chat", systemImage: "bubble.left.and.bubble.right")
                    .tag(ChatRepository.standaloneID)
                    .id(ChatRepository.standaloneID)
                if !workspace.projects.isEmpty {
                    Section("Projects") {
                        ForEach(workspace.projects) { project in
                            row(project).tag(project.id)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .disabled(!workspace.canSwitchChat)
            .onChange(of: workspace.selectedChat?.projectID, initial: true) {
                if let id = workspace.selectedChat?.projectID { proxy.scrollTo(id) }
            }
        }
        .toolbar {
            Button("New Project", systemImage: "folder.badge.plus") { editor = ProjectEditorRequest() }
                .help("New Project (⇧⌘N)")
                .disabled(!workspace.canSwitchChat)
        }
    }

    private func row(_ project: FritzProject) -> some View {
        HStack {
            Label(project.name, systemImage: "folder")
                .lineLimit(1)
                .help(project.folder?.path ?? project.name)
            Spacer(minLength: 2)
            Button("Project Settings", systemImage: "ellipsis.circle") {
                editor = ProjectEditorRequest(project: project)
            }
            .buttonStyle(FritzButtonStyle(.inline))
            .labelStyle(.iconOnly)
            .help("Project Settings")
            .accessibilityLabel("Settings for \(project.name)")
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Project Settings…", systemImage: "gearshape") {
                editor = ProjectEditorRequest(project: project)
            }
        }
    }
}

struct ProjectEditorRequest: Identifiable {
    let id = UUID()
    var project: FritzProject?
    var suggestedName = ""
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
        _draft = State(initialValue: request.project ?? FritzProject(name: request.suggestedName))
        _usesFolder = State(initialValue: creating || request.project?.folder != nil)
        _orchestration = State(initialValue: request.orchestration)
        let override = request.project?.configuration.orchestration
        _custom = State(initialValue: override != nil)
        _policy = State(initialValue: override ?? state.settings.orchestrationSetup)
    }

    private var canSave: Bool {
        !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && state.workspace.canSwitchChat
    }

    var body: some View {
        Group {
            if creating {
                NewProjectView(providers: state.providers, localModels: state.localModels,
                               settings: state.settings, details: details, instructions: instructions,
                               canCreate: canSave, error: error, create: save)
            } else {
                settingsDialog
            }
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .padding(.top, 12)
        .frame(width: 540, height: creating ? 620 : 480)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            do {
                let folder = try result.get()
                draft.folder = folder
                if draft.name.isEmpty { draft.name = folder.lastPathComponent }
                error = nil
            } catch { self.error = error.localizedDescription }
        }
    }

    private var settingsDialog: some View {
        FritzDialog("Project Settings · \(draft.name)", separatesActions: true) {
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
                                                   projectID: draft.id,
                                                   policy: projectPolicy)
                } else {
                    Text("Using app defaults from Settings → Orchestration.")
                        .foregroundStyle(.secondary).padding(.horizontal, 24)
                }
            } else {
                GroupedForm {
                    details
                    instructions
                }
            }
            if let error {
                Text(error).foregroundStyle(.red).padding(.horizontal, 24)
            }
        } actions: {
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Save") { save(nil, custom ? policy : nil) }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
        }
    }

    private var projectPolicy: Binding<OrchestrationSetup> {
        Binding(get: { policy }, set: { value in
            policy = value
            if !value.routing.configured { policy.workers = false }
        })
    }

    private var details: some View {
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
    }

    private var instructions: some View {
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

    private func save(_ model: ChatModelOption?, _ override: OrchestrationSetup?) {
        var project = draft
        let createFolder = usesFolder && draft.folder == nil
        project.folder = usesFolder ? draft.folder ?? FritzProject.defaultFolder(name: draft.name) : nil
        project.configuration.orchestration = override
        saving = true
        Task {
            defer { saving = false }
            do {
                try await state.workspace.saveProject(project, creatingFolder: createFolder, initialModel: model)
                if let model { state.providers.record(model) }
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
