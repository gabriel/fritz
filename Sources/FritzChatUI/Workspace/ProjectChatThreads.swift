import FritzChatCore
import SwiftUI

public protocol ChatThreadItem: Identifiable {
    var title: String { get }
    var updated: Date { get }
    var archived: Bool { get }
}

extension ChatHistoryItem: ChatThreadItem {}

public protocol ChatThreadProject: Identifiable {
    associatedtype Thread: ChatThreadItem
    var name: String { get }
    var chats: [Thread] { get }
}

/// A searchable project sidebar for hosts that display inline chat history.
/// Thread IDs must be stable and unique across projects. The host owns selection,
/// persistence and confirmation of destructive actions.
public struct ProjectChatThreads<Project: ChatThreadProject>: View {
    public enum Action {
        case newProject
        case selectProject(Project.ID)
        case editProject(Project.ID)
        case newChat(Project.ID)
        case selectChat(Project.Thread.ID)
        case rename(Project.Thread)
        case archive(Project.Thread.ID)
        case restore(Project.Thread.ID)
        case delete(Project.Thread)
    }

    private let projects: [Project]
    private let selectedProject: Project.ID?
    private let selectedChat: Project.Thread.ID?
    private let respondingChat: Project.Thread.ID?
    private let action: (Action) -> Void

    public init(projects: [Project], selectedProject: Project.ID?, selectedChat: Project.Thread.ID?,
                respondingChat: Project.Thread.ID? = nil, action: @escaping (Action) -> Void) {
        self.projects = projects
        self.selectedProject = selectedProject
        self.selectedChat = selectedChat
        self.respondingChat = respondingChat
        self.action = action
    }

    @State private var expanded: Set<Row> = []
    @State private var query = ""

    private enum Row: Hashable {
        case project(Project.ID)
        case chat(Project.Thread.ID)
        case archive(Project.ID)
    }

    private var selectedRow: Row? {
        selectedChat.map(Row.chat) ?? selectedProject.map(Row.project)
    }

    private var selection: Binding<Row?> {
        Binding(get: { selectedRow }, set: { row in
            switch row {
            case .project(let id):
                expanded.insert(.project(id))
                action(.selectProject(id))
            case .chat(let id):
                action(.selectChat(id))
            case .archive, nil: break
            }
        })
    }

    // A nested DisclosureGroup can leave stale outline children on macOS when
    // inserting or removing a thread. Diff one list of visible, keyed rows.
    private enum Item: Identifiable {
        case project(Project)
        case chat(Project.Thread)
        case archive(Project.ID)

        var id: Row {
            switch self {
            case .project(let project): .project(project.id)
            case .chat(let chat): .chat(chat.id)
            case .archive(let id): .archive(id)
            }
        }
    }

    private var visibleItems: [Item] {
        var items: [Item] = []
        for project in projects {
            let chats = query.isEmpty ? project.chats : project.chats.filter {
                $0.title.localizedCaseInsensitiveContains(query)
            }
            if !query.isEmpty && chats.isEmpty { continue }
            items.append(.project(project))
            guard isExpanded(.project(project.id)) else { continue }
            for chat in chats where !chat.archived { items.append(.chat(chat)) }
            let archived = chats.filter(\.archived)
            if !archived.isEmpty {
                items.append(.archive(project.id))
                if isExpanded(.archive(project.id)) {
                    items.append(contentsOf: archived.map(Item.chat))
                }
            }
        }
        return items
    }

    public var body: some View {
        ScrollViewReader { proxy in
            List(selection: selection) {
                let items = visibleItems
                if !items.isEmpty {
                    Section("Projects") {
                        ForEach(items) { item in
                            row(item).tag(item.id)
                        }
                    }
                } else if !query.isEmpty {
                    Text("No matching chats").foregroundStyle(.secondary).selectionDisabled()
                }
            }
            .listStyle(.sidebar)
            .searchable(text: $query, placement: .sidebar, prompt: "Search chats")
            .task(id: selectedRow) {
                guard let selectedRow, let selectedProject else { return }
                query = ""
                expanded.insert(.project(selectedProject))
                // Let the list insert the child before scrolling to it.
                await Task.yield()
                if !Task.isCancelled { proxy.scrollTo(selectedRow) }
            }
        }
        .toolbar {
            Button("New Project", systemImage: "folder.badge.plus") { action(.newProject) }
                .help("New Project (⇧⌘N)")
        }
    }

    private func isExpanded(_ row: Row) -> Bool {
        !query.isEmpty || expanded.contains(row)
    }

    private func disclosure(_ row: Row, name: String) -> some View {
        let open = isExpanded(row)
        return Button {
            if open { expanded.remove(row) } else { expanded.insert(row) }
        } label: {
            Image(systemName: open ? "chevron.down" : "chevron.forward")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(open ? "Collapse \(name)" : "Expand \(name)")
        .disabled(!query.isEmpty)
    }

    @ViewBuilder
    private func row(_ item: Item) -> some View {
        switch item {
        case .chat(let chat):
            chatRow(chat).selectionDisabled(chat.archived)
        case .archive:
            HStack(spacing: 4) {
                disclosure(item.id, name: "Archived")
                Label("Archived", systemImage: "archivebox").foregroundStyle(.secondary)
            }
            .padding(.leading, 20)
            .selectionDisabled()
        case .project(let project):
            HStack(spacing: 4) {
                disclosure(item.id, name: project.name)
                Label(project.name, systemImage: "folder")
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .help(project.name)
                Spacer(minLength: 2)
                Button("New Chat", systemImage: "square.and.pencil") { action(.newChat(project.id)) }
                    .buttonStyle(FritzButtonStyle(.inline))
                    .labelStyle(.iconOnly)
                    .help("New Chat in \(project.name)")
                    .accessibilityLabel("New Chat in \(project.name)")
            }
            .contentShape(Rectangle())
            .contextMenu {
                Button("New Chat", systemImage: "square.and.pencil") { action(.newChat(project.id)) }
                Button("Project Settings…", systemImage: "gearshape") { action(.editProject(project.id)) }
            }
        }
    }

    private func chatRow(_ chat: Project.Thread) -> some View {
        HStack {
            Text(chat.title).lineLimit(1)
            if chat.archived {
                Spacer(minLength: 2)
                Button("Restore Chat", systemImage: "arrow.uturn.backward") {
                    action(.restore(chat.id))
                }
                .buttonStyle(FritzButtonStyle(.inline))
                .labelStyle(.iconOnly)
                .help("Restore Chat")
            }
        }
        .padding(.leading, chat.archived ? 64 : 44)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .help("\(chat.title)\n\(chat.updated.formatted())")
        .contextMenu {
            Button("Rename Chat…", systemImage: "pencil") { action(.rename(chat)) }
            if chat.archived {
                Button("Restore Chat", systemImage: "arrow.uturn.backward") {
                    action(.restore(chat.id))
                }
            } else {
                Button("Archive Chat", systemImage: "archivebox") { action(.archive(chat.id)) }
                    .disabled(respondingChat == chat.id)
            }
            Divider()
            Button("Delete Chat…", systemImage: "trash", role: .destructive) { action(.delete(chat)) }
                .disabled(respondingChat == chat.id)
        }
    }
}
