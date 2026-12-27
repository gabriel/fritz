import SwiftUI

public enum ChatLayout {
    public static let minimumWindowWidth: CGFloat = 540
    public static let minimumWindowHeight: CGFloat = 440
    public static let minimumSidebarWidth: CGFloat = 180
    public static let idealSidebarWidth: CGFloat = 240
    public static let maximumSidebarWidth: CGFloat = 360
    public static let minimumDetailWidth: CGFloat = 320
    public static let contentMaxWidth: CGFloat = 720
    public static let horizontalPadding: CGFloat = 24
    public static let transcriptSpacing: CGFloat = 28
}

public struct ChatProjectItem<ID: Hashable>: Identifiable {
    public let id: ID
    let name: String
    let folder: URL?

    public init(id: ID, name: String, folder: URL? = nil) {
        self.id = id
        self.name = name
        self.folder = folder
    }
}

/// Hosts using SwiftUI navigation get the same project list as the AppKit workspace.
public struct ChatProjectsSplitView<ID: Hashable, Detail: View>: View {
    private let sidebar: ChatProjectsSidebar<ID>
    private let canCreate: Bool
    private let create: () -> Void
    private let detail: () -> Detail

    public init(projects: [ChatProjectItem<ID>], selection: Binding<ID?>,
                canSwitch: Bool = true, canCreate: Bool = true,
                create: @escaping () -> Void, edit: @escaping (ID) -> Void,
                @ViewBuilder detail: @escaping () -> Detail) {
        sidebar = ChatProjectsSidebar(projects: projects, selection: selection, canSwitch: canSwitch, edit: edit)
        self.canCreate = canCreate
        self.create = create
        self.detail = detail
    }

    public var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: ChatLayout.minimumSidebarWidth, ideal: ChatLayout.idealSidebarWidth,
                                                max: ChatLayout.maximumSidebarWidth)
                .toolbar {
                    Button("New Project", systemImage: "folder.badge.plus", action: create)
                        .help("New Project (⇧⌘N)")
                        .disabled(!canCreate)
                }
        } detail: {
            detail().navigationSplitViewColumnWidth(min: ChatLayout.minimumDetailWidth, ideal: ChatLayout.contentMaxWidth)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: ChatLayout.minimumWindowWidth, minHeight: ChatLayout.minimumWindowHeight)
    }
}

/// Shared SwiftUI list for a host-provided sidebar or a SwiftUI split view.
public struct ChatProjectsSidebar<ID: Hashable>: View {
    private let projects: [ChatProjectItem<ID>]
    @Binding private var selection: ID?
    private let canSwitch: Bool
    private let edit: (ID) -> Void

    public init(projects: [ChatProjectItem<ID>], selection: Binding<ID?>,
                canSwitch: Bool = true, edit: @escaping (ID) -> Void) {
        self.projects = projects
        self._selection = selection
        self.canSwitch = canSwitch
        self.edit = edit
    }

    public var body: some View {
        ScrollViewReader { proxy in
            List(selection: $selection) {
                if !projects.isEmpty {
                    Section("Projects") {
                        ForEach(projects) { project in
                            row(project).tag(project.id)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .disabled(!canSwitch)
            .onChange(of: selection, initial: true) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    private func row(_ project: ChatProjectItem<ID>) -> some View {
        HStack {
            Label(project.name, systemImage: "folder")
                .lineLimit(1)
                .help(project.folder?.path ?? project.name)
            Spacer(minLength: 2)
            Button("Project Settings", systemImage: "ellipsis.circle") { edit(project.id) }
                .buttonStyle(FritzButtonStyle(.inline))
                .labelStyle(.iconOnly)
                .help("Project Settings")
                .accessibilityLabel("Settings for \(project.name)")
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Project Settings…", systemImage: "gearshape") { edit(project.id) }
        }
    }
}

public extension View {
    func chatDetailSurface() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(.rect(cornerRadius: FritzWindowStyle.cornerRadius))
            .padding([.horizontal, .bottom], 8)
    }
}

public struct ChatWorkspaceToolbar<History: View, Navigation: View, Actions: View>: ToolbarContent {
    private let projectName: String?
    private let folder: URL?
    private let canStart: Bool
    private let canSwitch: Bool
    private let newChat: () -> Void
    @Binding private var showsHistory: Bool
    private let history: () -> History
    private let navigation: () -> Navigation
    private let actions: () -> Actions

    public init(projectName: String?, folder: URL? = nil, canStart: Bool, canSwitch: Bool,
                newChat: @escaping () -> Void, showsHistory: Binding<Bool>,
                @ViewBuilder history: @escaping () -> History,
                @ViewBuilder navigation: @escaping () -> Navigation = { EmptyView() },
                @ViewBuilder actions: @escaping () -> Actions) {
        self.projectName = projectName
        self.folder = folder
        self.canStart = canStart
        self.canSwitch = canSwitch
        self.newChat = newChat
        self._showsHistory = showsHistory
        self.history = history
        self.navigation = navigation
        self.actions = actions
    }

    public var body: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button("New Chat", systemImage: "square.and.pencil", action: newChat)
                .help("New Chat (⌘N)")
                .disabled(!canStart)
            Button("Previous Chats", systemImage: "clock.arrow.circlepath") { showsHistory.toggle() }
                .help("Previous Chats")
                .disabled(!canSwitch)
                .popover(isPresented: $showsHistory, content: history)
            navigation()
        }
        if let projectName {
            let title = ToolbarItem(placement: .principal) {
                HStack(spacing: 5) {
                    if let folder {
                        Image(systemName: "folder")
                            .accessibilityLabel("Folder: \(folder.path)")
                    }
                    Text(projectName)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityAddTraits(.isHeader)
                }
                .frame(maxWidth: 240)
                .help([projectName, folder?.path].compactMap { $0 }.joined(separator: "\n"))
            }
            if #available(macOS 26.0, *) {
                title.sharedBackgroundVisibility(.hidden)
            } else {
                title
            }
        }
        ToolbarItemGroup(placement: .primaryAction, content: actions)
    }
}
