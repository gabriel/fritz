import FritzUI
import SwiftUI

// REL's selectable code-block presentation, limited to Fritz's tool records.
struct ChatToolDetails: View {
    let activity: ChatToolActivity
    let isActive: Bool

    var body: some View {
        FritzUI.ChatToolDetails(title: activity.name, detail: activity.summary,
            status: activity.status(isActive: isActive).rawValue,
            arguments: activity.arguments, result: activity.result) { text in
            ChatToolCodeBlock(text: text)
        }
    }
}

private struct ChatToolCodeBlock: View {
    let text: String

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            Text(text.isEmpty ? "<empty>" : text)
                .font(.system(.body, design: .monospaced))
                .chatTextSelection()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
        .frame(minHeight: 80, maxHeight: 320)
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(.rect(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6).stroke(.separator)
        }
    }
}

enum ChatActivityStatus: String {
    case running = "In progress"
    case completed = "Completed"
    case failed = "Failed"
    case interrupted = "Interrupted"
}

extension ChatActivityStatus {
    var presentation: FritzUI.ChatActivityStatus {
        switch self {
        case .running: .running
        case .completed: .completed
        case .failed: .failed
        case .interrupted: .interrupted
        }
    }
}

extension ChatToolActivity {
    var progressTitle: String {
        let title = summary.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if !title.isEmpty, title != name { return title }
        return name.replacingOccurrences(of: "_", with: " ").capitalized
    }

    var systemImage: String {
        switch name {
        case "list_files": "folder"
        case "read_file": "doc.text"
        case "create_file": "doc.badge.plus"
        case "edit_file": "square.and.pencil"
        case "run_command": "terminal"
        case "read_page", "inspect_page", "search_web", "read_web_result": "globe"
        case "click_element": "cursorarrow"
        case "fill_field": "keyboard"
        case "route_workers": OrchestrationButton.systemImage
        case "run_workers": "person.2"
        case "worker_read": "doc.text.magnifyingglass"
        case "load_skill": "books.vertical"
        case "search_past_chats", "search_this_chat": "clock.arrow.circlepath"
        case "list_projects", "inspect_project": "folder"
        case "search_project_chats": "text.magnifyingglass"
        case "read_calendar_events": "calendar"
        case "cloudflare_deploy_site": "icloud.and.arrow.up"
        case "draft_message", "search_messages": "message"
        case "evaluate_decision": "checkmark.diamond"
        default: "wrench"
        }
    }

    func status(isActive: Bool) -> ChatActivityStatus {
        if let success { return success ? .completed : .failed }
        return isActive ? .running : .interrupted
    }
}

extension ChatMessage {
    var workSummary: String {
        guard let elapsedTime else { return "Work details" }
        // REL's compact elapsed-time format; old records have no invented duration.
        let totalSeconds = max(1, Int(elapsedTime.rounded()))
        let hours = totalSeconds / 3_600
        let minutes = totalSeconds % 3_600 / 60
        let seconds = totalSeconds % 60
        let duration: String
        if hours > 0 {
            duration = minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        } else if minutes > 0 {
            duration = "\(minutes)m \(seconds)s"
        } else {
            duration = "\(seconds)s"
        }
        return isComplete ? "Worked for \(duration)" : "Stopped after \(duration)"
    }
}
