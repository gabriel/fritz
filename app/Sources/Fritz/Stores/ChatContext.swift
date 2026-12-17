import Foundation
import Fritz
import FritzUI

enum ChatToolGroup: String, Codable, CaseIterable {
    case questions, history, web, browser, calendar, integrations, decision

    var unavailableReason: String? {
        switch self {
        case .browser: "No live tab mentioned"
        case .calendar: "No calendars available"
        case .integrations: "No connected tools available"
        case .decision: "No decision model available"
        case .questions, .history, .web: nil
        }
    }

    var title: String {
        switch self {
        case .questions: "Ask Questions"
        case .history: "Search Previous Chats"
        case .web: "Web Search"
        case .browser: "Browser"
        case .calendar: "Calendar"
        case .integrations: "Connected Apps and Channels"
        case .decision: "Decision Model"
        }
    }
}

/// Capture preferences before suspending so an edit applies to the next turn.
struct ChatContextOptions: Equatable {
    let instructions: String?
    let compactionInstructions: String?
    let harness: HarnessSettings
    let includeMemories: Bool
    let openUI: String?
    let decisionModel: String
    let disabled: Set<ChatToolGroup>
    let folder: URL?

    @MainActor
    func parameters(model: ChatModelOption?, messages: [ContextMessage], browser: BrowserToolScope?,
                    calendar: CalendarAccess.Scope?, integrations: DesktopIntegrations.Scope?) throws -> [String: Any] {
        var params: [String: Any] = [
            "connectionId": model?.connectionID?.uuidString ?? "",
            "model": model?.modelID ?? "",
            "messages": try JSONSerialization.jsonObject(with: JSONEncoder().encode(messages)),
            "includePersonalMemory": includeMemories,
        ]
        if let instructions { params["instructions"] = instructions }
        if harness.automaticCompaction, let compactionInstructions {
            params["compactionInstructions"] = compactionInstructions
        }
        if let openUI, !openUI.isEmpty { params["openUIInstructions"] = openUI }
        if let folder {
            params["folderPath"] = folder.path
            params["folderAccess"] = "readOnly"
        }
        if !disabled.contains(.decision) { params["decisionToolModel"] = decisionModel }
        if !disabled.contains(.browser), let browser, !browser.tabs.isEmpty {
            params["browserTabs"] = browser.descriptors
        }
        if !disabled.contains(.calendar), calendar != nil { params["includeCalendar"] = true }
        var tools: [String] = []
        if !disabled.contains(.questions) { tools.append("ask_user") }
        if !disabled.contains(.history) { tools.append("search_past_chats") }
        if !disabled.contains(.web) { tools += WebResearch.Tool.allCases.map(\.rawValue) }
        if !disabled.contains(.integrations), let integrations {
            tools += integrations.tools.map(\.rawValue)
            params["desktopChannels"] = integrations.destinations.keys.map(\.rawValue).sorted()
        }
        if !tools.isEmpty { params["desktopTools"] = tools.sorted() }
        return params
    }
}

struct ChatContextPreview: Decodable {
    struct Tool: Decodable, Identifiable {
        let name: String
        let description: String
        let parameters: String
        var id: String { name }

        var group: ChatToolGroup? {
            switch name {
            case "ask_user": .questions
            case "search_past_chats": .history
            case "read_calendar_events": .calendar
            case "evaluate_decision": .decision
            case _ where WebResearch.Tool(rawValue: name) != nil: .web
            case _ where BrowserPageAction(rawValue: name) != nil: .browser
            case _ where DesktopIntegrations.Tool(rawValue: name) != nil: .integrations
            default: nil
            }
        }
    }

    let system: String
    let defaultCompactionInstructions: String
    let memories: [String]
    let tools: [Tool]
    let systemTokens: Int
    let toolTokens: Int
    let historyTokens: Int
    let estimatedTokens: Int
}

extension ChatStore {
    func previewContext(tabs: BrowserTabs, calendar: CalendarAccess, integrations: DesktopIntegrations)
        async throws -> (ChatContextPreview, [ContextMessage], String?) {
        let options = contextOptions
        let model = selectedModel
        let browser = tabs.chatScope(mentionDraft)
        let prompt = browser.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasDraft = !prompt.isEmpty || !attachments.isEmpty
        var history = try await previewContext(prompt: prompt)
        let draft: String?
        if hasDraft, model == nil {
            draft = try ContextMessage.user(prompt, attachments: attachments).content
        } else {
            draft = hasDraft ? history.popLast()?.content : nil
        }
        let scope = options.disabled.contains(.integrations) ? nil : await integrations.scope()
        try Task.checkCancellation()
        // Keep the draft local. The harness needs a current user slot for tab references.
        let params = try options.parameters(model: model, messages: history + [.init(role: "user", content: "")],
                                            browser: browser, calendar: calendar.scope(), integrations: scope)
        let preview: ChatContextPreview = try await agent.request("chat.preview", params: params)
        return (preview, history, draft)
    }
}
