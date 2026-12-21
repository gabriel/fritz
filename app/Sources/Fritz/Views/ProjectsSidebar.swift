import FritzUI
import SwiftUI

struct ProjectsSplitView<Detail: View>: View {
    let workspace: WorkspaceStore
    @Binding var editor: ProjectEditorRequest?
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 180, ideal: 240, max: 360)
        } detail: {
            // Leave room for the sidebar when the whole window is at its minimum.
            detail().navigationSplitViewColumnWidth(min: 320, ideal: ChatVisualStyle.contentMaxWidth)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: ChatVisualStyle.minimumWindowWidth, minHeight: 440)
    }

    private var selection: Binding<UUID?> {
        Binding(get: { workspace.selectedChat?.projectID }, set: { id in
            guard let id, id != workspace.selectedChat?.projectID else { return }
            Task { await workspace.switchProject(to: id) }
        })
    }

    private var sidebar: some View {
        ScrollViewReader { proxy in
            List(selection: selection) {
                Label("Global Chat", systemImage: "globe")
                    .help("Ask about projects and their chats")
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
}
