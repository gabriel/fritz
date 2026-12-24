import FritzUI
import SwiftUI

struct ProjectsSplitView<Detail: View>: View {
    let workspace: WorkspaceStore
    @Binding var editor: ProjectEditorRequest?
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        ChatProjectsSplitView(
            projects: workspace.projects.map { ChatProjectItem(id: $0.id, name: $0.name, folder: $0.folder) },
            selection: Binding(get: { workspace.selectedChat?.project?.id }, set: { id in
                guard let id, id != workspace.selectedChat?.project?.id else { return }
                Task { await workspace.switchProject(to: id) }
            }),
            canSwitch: workspace.canSwitchChat, canCreate: workspace.canEditProjects,
            create: { editor = ProjectEditorRequest(newProjectWith: workspace.appSettings) },
            edit: { id in
                if let project = workspace.projects.first(where: { $0.id == id }) {
                    editor = ProjectEditorRequest(project: project)
                }
            }, detail: detail
        )
    }
}
