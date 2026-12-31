import AppKit
import FritzUI
import SwiftUI

/// The list and the chat have independent SwiftUI roots. AppKit owns their
/// relative widths, divider, native sidebar material and collapse behavior.
struct ProjectsSplitView<Sidebar: View, Detail: View>: NSViewControllerRepresentable {
    let state: FritzState
    let actions: WorkspaceWindowActions
    let width: CGFloat
    @ViewBuilder var sidebar: Sidebar
    @ViewBuilder var detail: Detail

    // A hosted split can grow past its proposed size to keep the saved divider
    // position. Limit the sidebar to the space left after reserving chat.
    private var sidebarLimit: CGFloat {
        min(ChatLayout.maximumSidebarWidth, width - ChatLayout.minimumDetailWidth)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(sidebar: sidebar, detail: detail)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsViewController: NSSplitViewController,
                      context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite,
              let height = proposal.height, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    @MainActor final class Coordinator {
        let sidebar: NSHostingController<Sidebar>
        let detail: NSHostingController<Detail>

        init(sidebar: Sidebar, detail: Detail) {
            self.sidebar = NSHostingController(rootView: sidebar)
            self.detail = NSHostingController(rootView: detail)
            // The split items set the actual limits, independent of long titles and messages.
            self.sidebar.sizingOptions = []
            self.detail.sizingOptions = []
            self.sidebar.sceneBridgingOptions = []
            self.detail.sceneBridgingOptions = []
            self.sidebar.view.setFrameSize(NSSize(width: ChatLayout.idealSidebarWidth,
                                                  height: WorkspaceWindowController.initialSize.height))
        }
    }

    func makeNSViewController(context: Context) -> NSSplitViewController {
        let controller = NSSplitViewController()
        controller.splitView.isVertical = true
        let sidebar = NSSplitViewItem(sidebarWithViewController: context.coordinator.sidebar)
        sidebar.minimumThickness = ChatLayout.minimumSidebarWidth
        sidebar.maximumThickness = sidebarLimit
        sidebar.preferredThicknessFraction = ChatLayout.idealSidebarWidth / WorkspaceWindowController.initialSize.width
        sidebar.holdingPriority = .defaultLow + 1
        sidebar.canCollapseFromWindowResize = false
        sidebar.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        let detail = NSSplitViewItem(viewController: context.coordinator.detail)
        detail.minimumThickness = ChatLayout.minimumDetailWidth
        detail.holdingPriority = .defaultLow
        controller.splitViewItems = [sidebar, detail]
        controller.splitView.autosaveName = state.sidebarAutosaveName
        actions.split = controller
        return controller
    }

    func updateNSViewController(_ controller: NSSplitViewController, context: Context) {
        if let item = controller.splitViewItems.first, item.maximumThickness != sidebarLimit {
            item.maximumThickness = sidebarLimit
        }
        context.coordinator.sidebar.rootView = sidebar
        context.coordinator.detail.rootView = detail
    }
}

struct ProjectsSidebar: View {
    let workspace: WorkspaceStore
    @Binding var editor: ProjectEditorRequest?

    var body: some View {
        ChatProjectsSidebar(
            projects: workspace.projects.map { ChatProjectItem(id: $0.id, name: $0.name, folder: $0.folder) },
            selection: Binding(get: { workspace.selectedChat?.project?.id }, set: { id in
                guard let id, id != workspace.selectedChat?.project?.id else { return }
                Task { await workspace.switchProject(to: id) }
            }),
            canSwitch: workspace.canSwitchChat,
            edit: { id in
                if let project = workspace.projects.first(where: { $0.id == id }) {
                    editor = ProjectEditorRequest(project: project)
                }
            }
        )
    }
}
