import FritzUI
import SwiftUI

struct ChatHistory: View {
    let workspace: WorkspaceStore

    var body: some View {
        ChatHistoryPopover(
            canSwitch: workspace.canSwitchChat,
            load: { try await workspace.repository.previousSessions() },
            select: { await workspace.switchChat(to: $0) },
            update: { try await workspace.repository.updateSession($0, action: $1) }
        )
    }
}
