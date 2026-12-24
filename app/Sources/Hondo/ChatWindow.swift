import FritzChatUI
import SwiftUI

struct ChatWindow: View {
    @Bindable var workspace: Workspace
    @Binding var edit: NameEdit?
    @Binding var modelsPresented: Bool
    @State private var deleting: Deletion?

    var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 180, ideal: 218, max: 320)
        } detail: {
            detail.navigationSplitViewColumnWidth(min: 340, ideal: 720)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 560, minHeight: 440)
        .fritzWindowBackground()
        .sheet(isPresented: $modelsPresented) { ModelPicker(workspace: workspace) }
        .sheet(item: $edit) { NameEditor(edit: $0, workspace: workspace) }
        .alert(deleting?.title ?? "Delete?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { item in
            Button("Delete", role: .destructive) {
                switch item {
                case .project(let project): workspace.deleteProject(project.id)
                case .chat(let chat): workspace.deleteChat(chat.id)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            switch item {
            case .project(let project): Text("All chats and drafts in “\(project.name)” will be permanently deleted.")
            case .chat(let chat): Text("“\(chat.title)” and its draft will be permanently deleted.")
            }
        }
        .alert("Couldn’t Save Changes", isPresented: Binding(
            get: { workspace.storageError != nil }, set: { if !$0 { workspace.storageError = nil } }
        )) {
            Button("OK") { workspace.storageError = nil }
        } message: {
            Text(workspace.storageError ?? "")
        }
    }

    private var sidebar: some View {
        ScrollViewReader { proxy in
            List(selection: Binding(
                get: { workspace.history.project?.id },
                set: { if let id = $0 { workspace.selectProject(id) } }
            )) {
                if !workspace.history.projects.isEmpty {
                    Section("Projects") {
                        ForEach(workspace.history.projects) { project in
                            Label(project.name, systemImage: "folder")
                                .lineLimit(1)
                                .help(project.name)
                                .tag(project.id)
                                .contextMenu {
                                    Button("Rename Project…", systemImage: "pencil") { edit = .project(project) }
                                    Button("Delete Project…", systemImage: "trash", role: .destructive) {
                                        deleting = .project(project)
                                    }
                                    .disabled(workspace.reply?.project == project.id)
                                }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .onChange(of: workspace.history.project?.id, initial: true) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
        .toolbar {
            Button("New Project", systemImage: "folder.badge.plus") { edit = .newProject }
                .help("New Project (⇧⌘N)")
        }
    }

    private var detail: some View {
        Group {
            if let chat = workspace.history.chat {
                ConversationView(workspace: workspace, chat: chat) { modelsPresented = true }
                    .id(chat.id)
            } else {
                FritzButton { edit = .newProject } label: {
                    Label("New Project", systemImage: "folder.badge.plus")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(FritzWindowStyle.contentBackground, in: .rect(cornerRadius: FritzWindowStyle.cornerRadius))
        .clipShape(.rect(cornerRadius: FritzWindowStyle.cornerRadius))
        .padding([.horizontal, .bottom], 8)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button("New Chat", systemImage: "square.and.pencil", action: workspace.newChat)
                    .help("New Chat (⌘N)")
                    .disabled(workspace.history.project == nil)
                Menu("Previous Chats", systemImage: "clock.arrow.circlepath") {
                    if let current = workspace.history.chat {
                        Picker("Chats", selection: Binding(get: { current.id }, set: workspace.selectChat)) {
                            ForEach(workspace.history.chats) { chat in
                                Text(verbatim: chat.title).tag(chat.id)
                            }
                        }
                        .pickerStyle(.inline)
                        Divider()
                        Button("Rename Chat…", systemImage: "pencil") { edit = .chat(current) }
                        Button("Delete Chat…", systemImage: "trash", role: .destructive) { deleting = .chat(current) }
                            .disabled(workspace.reply?.chat == current.id)
                    }
                }
                .help("Previous Chats")
                .disabled(workspace.history.chat == nil)
            }
            if let chat = workspace.history.chat {
                let title = ToolbarItem(placement: .principal) {
                    Text(verbatim: chat.title).font(.headline).lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 300)
                        .help(chat.title)
                        .accessibilityAddTraits(.isHeader)
                }
                if #available(macOS 26.0, *) {
                    title.sharedBackgroundVisibility(.hidden)
                } else {
                    title
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Models", systemImage: "cpu") { modelsPresented = true }
                    .help("Models")
                    .disabled(workspace.history.chat == nil || workspace.reply?.chat == workspace.history.chat?.id)
            }
        }
    }
}

private enum Deletion {
    case project(Project), chat(Chat)

    var title: String {
        switch self {
        case .project: "Delete Project?"
        case .chat: "Delete Chat?"
        }
    }
}

enum NameEdit: Identifiable {
    case newProject, project(Project), chat(Chat)

    var id: String {
        switch self {
        case .newProject: "new"
        case .project(let project): "project-\(project.id)"
        case .chat(let chat): "chat-\(chat.id)"
        }
    }

    var title: String {
        switch self {
        case .newProject: "New Project"
        case .project: "Rename Project"
        case .chat: "Rename Chat"
        }
    }
}

private struct NameEditor: View {
    let edit: NameEdit
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var name = ""

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var duplicate: Bool {
        if case .chat = edit { return false }
        return workspace.history.projects.contains { project in
            if case .project(let original) = edit, project.id == original.id { return false }
            return project.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    var body: some View {
        FritzDialog(edit.title) {
            TextField("Name", text: $name)
                .focused($focused)
                .padding(.horizontal, 24)
            if duplicate {
                Text("A project with this name already exists.")
                    .foregroundStyle(.secondary).padding(.horizontal, 24)
            }
        } actions: {
            FritzButton("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            FritzButton("Save", isPrimary: true) {
                switch edit {
                case .newProject: workspace.createProject(trimmed)
                case .project(let project): workspace.renameProject(project.id, name: trimmed)
                case .chat(let chat): workspace.renameChat(chat.id, title: trimmed)
                }
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(trimmed.isEmpty || duplicate)
        }
        .padding(.vertical, 16)
        .frame(width: 380)
        .fritzFittedSheet()
        .onAppear {
            switch edit {
            case .newProject: break
            case .project(let project): name = project.name
            case .chat(let chat): name = chat.title
            }
            focused = true
        }
    }
}
