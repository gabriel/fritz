import Foundation
import Fritz
import FritzUI

enum ProjectTool: String, CaseIterable, Sendable {
    case list = "list_projects"
    case inspect = "inspect_project"
    case chats = "search_project_chats"
}

enum ChatToolGroup: String, Codable, CaseIterable {
    case skills, questions, history, web, browser, computer, calendar, integrations, decision

    var unavailableReason: String? {
        switch self {
        case .skills: "No skills enabled"
        case .browser: "No live tab mentioned"
        case .computer: "No Mac window shared"
        case .decision: "No decision model available"
        case .questions, .history, .web, .calendar, .integrations: nil
        }
    }

    var title: String {
        switch self {
        case .skills: "Skills"
        case .questions: "Ask Questions"
        case .history: "Search Chat History"
        case .web: "Web Search"
        case .browser: "Browser"
        case .computer: "Computer Use"
        case .calendar: "Calendar"
        case .integrations: "Connected Apps and Channels"
        case .decision: "Decision Model"
        }
    }
}

/// Match the original text as well as its identity. A new summary or a different
/// provider's rendering of a tool exchange must never inherit an older edit.
struct ContextHistoryEdits: Equatable, Sendable {
    enum Field: Hashable, Sendable {
        case message(Int64?, String)
        case arguments(String, String)
        case result(String, String)

        var original: String {
            switch self {
            case .message(_, let text), .arguments(_, let text), .result(_, let text): text
            }
        }
    }

    private var changes: [Field: String] = [:]
    var isEmpty: Bool { changes.isEmpty }

    subscript(field: Field) -> String { changes[field] ?? field.original }

    mutating func set(_ text: String, for field: Field) throws {
        if text == field.original {
            changes[field] = nil
            return
        }
        guard text.utf8.count <= ChatRepository.contextByteLimit else {
            throw AgentFailure(message: "Shorten this entry to fit the conversation size limit.")
        }
        switch field {
        case .message(nil, _) where text.utf8.count > 17_000:
            throw AgentFailure(message: "Shorten the summary to 17,000 bytes or less.")
        case .arguments:
            guard (try? JSONSerialization.jsonObject(with: Data(text.utf8))) is [String: Any] else {
                throw AgentFailure(message: "Enter a JSON object for the tool arguments.")
            }
        case .result:
            _ = try JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)
        default: break
        }
        changes[field] = text
    }

    func applying(to history: [ContextMessage]) -> [ContextMessage] {
        guard !isEmpty else { return history }
        return history.map { original in
            var message = original
            message.content = self[.message(original.sequence, original.content)]
            for (index, tool) in original.tools.enumerated() {
                message.tools[index].arguments = self[.arguments(tool.id, tool.arguments)]
                message.tools[index].result = self[.result(tool.id, tool.result)]
            }
            return message
        }
    }
}

/// Capture preferences before suspending so an edit applies to the next turn.
struct ChatContextOptions: Equatable {
    let globalChat: Bool
    var canInspectProjects: Bool { globalChat && !disabled.contains(.history) }
    let instructions: String?
    let compactionInstructions: String?
    let harness: HarnessSettings
    let includeMemories: Bool
    let openUI: String?
    let decisionModel: String
    let disabled: Set<ChatToolGroup>
    let computerWindowID: UUID?
    let workerAgentsEnabled: Bool
    let workerRouting: WorkerRouting
    let skills: [ChatSkill]
    let folder: URL?
    let isProjectFolder: Bool
    let folderInstructions: String?
    let promptSections: [String: String]
    let toolDescriptions: [String: String]
    let historyEdits: ContextHistoryEdits

    func canSearchThisChat(_ messages: [ContextMessage]) -> Bool {
        !disabled.contains(.history) && historyEdits.isEmpty && messages.count > 1
    }

    func loadSkill(_ details: String?) -> [String: Any] {
        guard let details,
              let arguments = try? JSONDecoder().decode([String: String].self, from: Data(details.utf8)),
              arguments.count == 1, let name = arguments["name"],
              let skill = skills.first(where: { $0.name == name }) else {
            return ["error": "Choose an enabled skill by its exact name."]
        }
        return ["name": name, "instructions": skill.instructions]
    }

    @MainActor
    func parameters(model: ChatModelOption?, messages: [ContextMessage], browser: BrowserToolScope?,
                    calendar: CalendarAccess.Scope?, integrations: DesktopIntegrations.Scope?) throws -> [String: Any] {
        var params: [String: Any] = [
            "connectionId": model?.connectionID?.uuidString ?? "",
            "model": model?.modelID ?? "",
            "messages": try JSONSerialization.jsonObject(with: JSONEncoder().encode(messages)),
            "includePersonalMemory": includeMemories,
        ]
        if workerAgentsEnabled, let policy = workerRouting.parameters(for: model) {
            params["workerAgents"] = true
            params["workerRouting"] = policy
        }
        if let instructions { params["instructions"] = instructions }
        if harness.automaticCompaction, let compactionInstructions {
            params["compactionInstructions"] = compactionInstructions
        }
        if let openUI, !openUI.isEmpty { params["openUIInstructions"] = openUI }
        if !promptSections.isEmpty { params["promptSections"] = promptSections }
        if !toolDescriptions.isEmpty { params["toolDescriptions"] = toolDescriptions }
        if let folder {
            if let folderInstructions { params["folderInstructions"] = folderInstructions }
            params["folderPath"] = folder.path
            params["folderAccess"] = isProjectFolder ? "readWrite" : "readOnly"
        }
        if !globalChat, !disabled.contains(.decision) { params["decisionToolModel"] = decisionModel }
        if !disabled.contains(.browser), let browser, !browser.tabs.isEmpty {
            params["browserTabs"] = browser.descriptors
        }
        if !disabled.contains(.calendar), calendar != nil { params["includeCalendar"] = true }
        var tools: [String] = []
        if !skills.isEmpty {
            params["skills"] = Dictionary(skills.map { ($0.name, $0.description) }, uniquingKeysWith: { first, _ in first })
            tools.append("load_skill")
        }
        if !disabled.contains(.questions) { tools.append("ask_user") }
        if !disabled.contains(.history) { tools.append("search_past_chats") }
        if canSearchThisChat(messages) { tools.append("search_this_chat") }
        if canInspectProjects { tools += ProjectTool.allCases.map(\.rawValue) }
        if !disabled.contains(.web) { tools += WebResearch.Tool.allCases.map(\.rawValue) }
        if !disabled.contains(.computer), computerWindowID != nil {
            tools += ComputerTool.allCases.map(\.rawValue)
        }
        if !disabled.contains(.integrations), let integrations {
            tools += integrations.tools.map(\.rawValue)
            if !integrations.apiGrants.isEmpty {
                params["desktopAPIs"] = Dictionary(grouping: integrations.apiGrants, by: { $0.value.tool.rawValue })
                    .mapValues { $0.map(\.key).sorted() }
            }
            params["desktopChannels"] = integrations.writableChannels
        }
        if !tools.isEmpty { params["desktopTools"] = tools.sorted() }
        return params
    }
}

/// Keep only a reference to the latest read. The transcript owns the bounded result.
struct NestedInstructionRead: Identifiable, Equatable {
    let path: String
    let turn: UUID
    let callID: String
    let worker: Bool
    var id: String { path }

    init?(event: AgentEvent, turn: UUID) {
        guard event.type == "tool_end", event.success == true,
              event.name == "read_file" || event.name == "worker_read",
              let path = event.folderInstructionPath, let callID = event.toolCallId else { return nil }
        self.path = path
        self.turn = turn
        self.callID = callID
        worker = event.name == "worker_read"
    }

    func excerpt(in repository: ChatRepository) async throws -> String {
        struct ReadResult: Decodable { let text: String }
        guard let result = try await repository.tool(turn, callID: callID)?.result,
              let read = try? JSONDecoder().decode(ReadResult.self, from: Data(result.utf8)) else {
            throw AgentFailure(message: "The saved file excerpt is unavailable.")
        }
        return read.text
    }
}

/// A file may have been replaced since the harness read it. Recheck the
/// destination before passing it to the user's Markdown application.
enum FolderInstructionFile {
    static func url(_ path: String, in folder: URL) throws -> URL {
        let invalid = AgentFailure(message: "Choose a regular AGENTS.md file inside the attached folder.")
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard folder.isFileURL, parts.last == "AGENTS.md",
              !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0.lowercased() == ".git" })
        else { throw invalid }
        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        let file = root.appending(path: path, directoryHint: .notDirectory).resolvingSymlinksInPath()
        let relative = file.pathComponents.dropFirst(root.pathComponents.count)
        guard file.pathComponents.starts(with: root.pathComponents), relative.last == "AGENTS.md",
              !relative.contains(where: { $0.lowercased() == ".git" }) else { throw invalid }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isAliasFileKey])
        guard values.isRegularFile == true, values.isAliasFile != true else { throw invalid }
        return file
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
            case "load_skill": .skills
            case "ask_user": .questions
            case "search_past_chats", "search_this_chat": .history
            case _ where ProjectTool(rawValue: name) != nil: .history
            case "read_calendar_events": .calendar
            case "evaluate_decision": .decision
            case _ where WebResearch.Tool(rawValue: name) != nil: .web
            case _ where BrowserPageAction(rawValue: name) != nil: .browser
            case _ where ComputerTool(rawValue: name) != nil: .computer
            case _ where DesktopIntegrations.Tool(rawValue: name) != nil: .integrations
            default: nil
            }
        }
    }

    let system: String
    let defaultCompactionInstructions: String
    let defaultPromptSections: [String: String]
    let defaultToolDescriptions: [String: String]
    let defaultFolderInstructions: String?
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
        try Task.checkCancellation()
        let draft: String?
        if hasDraft, model == nil {
            draft = try ContextMessage.user(prompt, attachments: attachments).content
        } else {
            draft = hasDraft ? history.popLast()?.content : nil
        }
        let scope = options.disabled.contains(.integrations) ? nil : await integrations.scope(folder: options.folder)
        try Task.checkCancellation()
        // Keep the draft local. The harness needs a current user slot for tab references.
        let messages = options.historyEdits.applying(to: history) + [ContextMessage(role: "user", content: "")]
        let params = try options.parameters(model: model, messages: messages,
                                            browser: browser, calendar: calendar.scope(), integrations: scope)
        let preview: ChatContextPreview = try await agent.request("chat.preview", params: params)
        return (preview, history, draft)
    }
}
