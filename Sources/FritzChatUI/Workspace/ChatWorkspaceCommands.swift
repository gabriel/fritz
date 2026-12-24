import SwiftUI

/// The common File, Chat and Models menus. Each application adds only the
/// operations its runtime supports.
public struct ChatWorkspaceCommands<Projects: View, Files: View, Chats: View, Models: View>: Commands {
    @Environment(\.openWindow) private var openWindow
    private let canStartChat: Bool
    private let canCreateProject: Bool
    private let canStop: Bool
    private let newChat: () -> Void
    private let newProject: () -> Void
    private let stop: () -> Void
    private let projectActions: () -> Projects
    private let fileActions: () -> Files
    private let chatActions: () -> Chats
    private let modelActions: () -> Models

    public init(canStartChat: Bool, canCreateProject: Bool, canStop: Bool,
                newChat: @escaping () -> Void, newProject: @escaping () -> Void, stop: @escaping () -> Void,
                @ViewBuilder projectActions: @escaping () -> Projects = { EmptyView() },
                @ViewBuilder fileActions: @escaping () -> Files = { EmptyView() },
                @ViewBuilder chatActions: @escaping () -> Chats = { EmptyView() },
                @ViewBuilder modelActions: @escaping () -> Models = { EmptyView() }) {
        self.canStartChat = canStartChat
        self.canCreateProject = canCreateProject
        self.canStop = canStop
        self.newChat = newChat
        self.newProject = newProject
        self.stop = stop
        self.projectActions = projectActions
        self.fileActions = fileActions
        self.chatActions = chatActions
        self.modelActions = modelActions
    }

    public var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Chat") {
                openWindow(id: "main")
                newChat()
            }
            .keyboardShortcut("n")
            .disabled(!canStartChat)
            Button("New Project…") {
                openWindow(id: "main")
                newProject()
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(!canCreateProject)
            projectActions()
            Divider()
            Button("New Local Model") { openWindow(id: "local-models") }
            fileActions()
        }
        CommandMenu("Chat") {
            Button("Show Chat") { openWindow(id: "main") }.keyboardShortcut("1")
            Button("Stop Response", action: stop).keyboardShortcut(".").disabled(!canStop)
            chatActions()
        }
        CommandMenu("Models") {
            Button("Local Models…") { openWindow(id: "local-models") }
            modelActions()
        }
    }
}
