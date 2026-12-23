import Foundation

/// A page of the chat's work, built from saved previews and activity summaries only.
struct ChatWork: Sendable {
    struct Source: Equatable, Sendable {
        let id: UUID
        let sequence: Int64

        init(_ message: ChatMessage) {
            id = message.id
            sequence = message.sequence
        }
    }

    struct Item: Identifiable, Sendable {
        let source: Source
        let title: String
        let detail: String
        let symbol: String
        let key: String
        var id: String { "\(source.id)/\(key)" }
    }

    var tasks: [Item] = []
    var artifacts: [Item] = []
    var before: Int64?

    mutating func append(request: ChatMessage, reply: ChatMessage, active: Bool, tools: [ChatToolActivity]) {
        let prompt = request.content.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let title = prompt.isEmpty ? request.attachmentNames.first ?? "Request" : prompt
        let status: ChatOrchestration.Status
        if active { status = .running }
        else if reply.wasStoppedByUser { status = .stopped }
        else if reply.failureMessage != nil { status = .failed }
        else if reply.isComplete { status = .completed }
        else { status = .interrupted }

        tasks.append(Item(source: Source(request), title: title,
                          detail: status == .completed ? "Answered" : status.rawValue,
                          symbol: status.symbol, key: "request"))
        let work = ChatOrchestration(activities: tools, isActive: active, wasStopped: reply.wasStoppedByUser)
        for worker in work.workers {
            let source = worker.task.source == "none" ? "Analysis" : worker.task.source.capitalized
            tasks.append(Item(source: Source(reply), title: "\(worker.id) · \(source)",
                              detail: worker.status.rawValue, symbol: worker.status.symbol, key: "worker/\(worker.id)"))
        }

        if reply.isComplete {
            appendMarkdown(from: reply, prompt: title)
        }
        for tool in tools.reversed() where tool.success == true {
            let output: String
            switch tool.name {
            case "create_file", "edit_file": output = tool.progressTitle
            case "cloudflare_deploy_site": output = "Published site"
            case "api_speech", "elevenlabs_speech": output = "Speech recording"
            case "elevenlabs_sound_effect": output = "Sound effect"
            case "draft_mail": output = "Mail draft"
            case "draft_message": output = "Messages draft"
            case "create_reminder": output = "Reminder"
            default: continue
            }
            artifacts.append(Item(source: Source(reply), title: output, detail: title,
                                  symbol: tool.systemImage, key: "tool/\(tool.id)"))
        }
        for (index, name) in request.attachmentNames.enumerated() {
            artifacts.append(Item(source: Source(request), title: name, detail: "Attachment",
                                  symbol: "paperclip", key: "attachment/\(index)"))
        }
    }

    private mutating func appendMarkdown(from reply: ChatMessage, prompt: String) {
        var fence: (marker: String, language: String)?
        for (index, line) in reply.content.split(whereSeparator: \.isNewline).enumerated() {
            let text = line.trimmingCharacters(in: .whitespaces)
            if let block = fence {
                guard text.hasPrefix(block.marker), text.allSatisfy({ $0 == block.marker.first }) else { continue }
                let interactive = block.language == "openui-lang"
                let code = block.language.isEmpty ? "Code block" : "\(block.language) code"
                artifacts.append(Item(source: Source(reply), title: interactive ? "OpenUI" : code,
                                      detail: prompt, symbol: interactive ? "rectangle.3.group" : "chevron.left.forwardslash.chevron.right",
                                      key: "block/\(index)"))
                fence = nil
            } else if let match = text.wholeMatch(of: /(`{3,}|~{3,})\s*(\S*).*/) {
                fence = (String(match.1), String(match.2))
            } else if let match = text.wholeMatch(of: /[-*+]\s+\[([ xX])\]\s+(.+)/) {
                let checked = match.1 != " "
                tasks.append(Item(source: Source(reply), title: String(match.2),
                                  detail: checked ? "Checked" : "Unchecked", symbol: checked ? "checkmark.square" : "square",
                                  key: "check/\(index)"))
            }
        }
    }
}

extension ChatRepository {
    func work(_ thread: UUID, before: Int64? = nil, active: UUID? = nil) throws -> ChatWork {
        // beginTurn inserts both rows atomically. Start at the newest reply and
        // always advance by whole turns, independently of the transcript viewport.
        let messages = try transcript(thread, before: before)
        let count = min(messages.count, Self.transcriptPageSize)
        var page = ChatWork()
        for index in stride(from: 0, to: count - 1, by: 2) {
            try Task.checkCancellation()
            let reply = messages[index]
            let request = messages[index + 1]
            let activities = reply.toolCount > 0 ? try tools(reply.id) : []
            page.append(request: request, reply: reply, active: reply.id == active, tools: activities)
        }
        if messages.count > count { page.before = messages[count - 1].sequence }
        return page
    }
}
