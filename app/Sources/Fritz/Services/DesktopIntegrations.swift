import Foundation
import Fritz
import Observation

struct IntegrationApproval: Identifiable, Codable {
    var id = UUID()
    let title: String
    let destination: String
    let content: String
    let action: String
    var linearTarget: LinearRecord?
    var linearIdentity: LinearIdentity?

    var isQuestion: Bool { action == "Answer" }

    var reviewLabel: String {
        switch action {
        case "Answer": "Answer question"
        case "Create Reminder": "Review reminder"
        case "Open Draft": "Review mail draft"
        case "Create Issue", "Update Issue", "Post Comment": "Review Linear change"
        default: "Review message"
        }
    }
}

@MainActor @Observable final class DesktopIntegrations {
    enum Access: String, Codable, CaseIterable, Identifiable {
        case contacts = "Contacts"
        case reminders = "Reminders"
        case mail = "Mail"

        var id: String { rawValue }
    }

    enum Tool: String, CaseIterable {
        case sendMessage = "channel_send"
        case contacts = "find_contacts"
        case reminders = "list_reminders"
        case createReminder = "create_reminder"
        case searchMail = "search_mail"
        case draftMail = "draft_mail"
        case createLinearIssue = "linear_create_issue"
        case updateLinearIssue = "linear_update_issue"
        case postLinearComment = "linear_post_comment"
    }

    enum Channel: String, CaseIterable {
        case whatsapp
        case telegram

        var title: String { self == .whatsapp ? "WhatsApp" : "Telegram" }
    }

    struct Scope {
        let tools: Set<Tool>
        let destinations: [Channel: ChannelDestination]
        let revisions: [Access: UUID]
        let linear: LinearStore.WriteScope?
    }

    let telegram = TelegramChannel()
    private let whatsapp: WhatsAppChannel
    private let personalData = MacPersonalData()
    private let database: AppDatabase
    private let linear: LinearStore
    private var access: Set<Access> = []
    private var revisions: [Access: UUID] = [:]
    private(set) var error: String?

    init(database: AppDatabase, agent: AgentClient, linear: LinearStore) {
        self.linear = linear
        self.database = database
        whatsapp = WhatsAppChannel(agent: agent)
        do {
            access = try database.setting("desktopIntegrationAccess") ?? []
            revisions = Dictionary(uniqueKeysWithValues: Access.allCases.map { ($0, UUID()) })
        } catch { self.error = "Could not load integration settings." }
    }

    func start(agent: AgentClient) {
        let reply: ChannelReply = { text in
            struct Reply: Decodable { let text: String }
            switch text {
            case "", "help": return "Send /fritz followed by a message. Send /fritz cancel to cancel pending work."
            case "cancel": return "Cancelled pending requests."
            default:
                let reply = try await agent.request("channel.chat", params: ["text": text], as: Reply.self)
                return reply.text
            }
        }
        whatsapp.start(reply: reply)
        telegram.start(reply: reply)
    }

    func stop() {
        telegram.stop()
        whatsapp.stop()
    }

    func isEnabled(_ permission: Access) -> Bool { access.contains(permission) }

    func set(_ permission: Access, enabled: Bool) async {
        do {
            if enabled {
                switch permission {
                case .contacts:
                    guard try await personalData.requestContacts() else {
                        throw AgentFailure(message: "Allow Fritz in System Settings → Privacy & Security → Contacts.")
                    }
                case .reminders:
                    guard try await personalData.requestReminders() else {
                        throw AgentFailure(message: "Allow Fritz in System Settings → Privacy & Security → Reminders.")
                    }
                case .mail: break
                }
            }
            try Task.checkCancellation()
            var updated = access
            if enabled { updated.insert(permission) } else { updated.remove(permission) }
            try database.set(updated, for: "desktopIntegrationAccess")
            access = updated
            revisions[permission] = UUID()
            error = nil
        } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }

    func scope() async -> Scope {
        var tools: Set<Tool> = []
        var destinations: [Channel: ChannelDestination] = [:]
        for channel in Channel.allCases {
            if let destination = try? await service(for: channel).destination() {
                destinations[channel] = destination
            }
        }
        if !destinations.isEmpty { tools.insert(.sendMessage) }
        if access.contains(.contacts), MacPersonalData.contactsAllowed { tools.insert(.contacts) }
        if access.contains(.reminders), MacPersonalData.remindersAllowed { tools.formUnion([.reminders, .createReminder]) }
        if access.contains(.mail) { tools.formUnion([.searchMail, .draftMail]) }
        let linearScope = linear.writeScope
        if linearScope != nil { tools.formUnion([.createLinearIssue, .updateLinearIssue, .postLinearComment]) }
        return Scope(tools: tools, destinations: destinations, revisions: revisions, linear: linearScope)
    }

    func execute(_ tool: Tool, details: String?, scope: Scope,
                 approve: @MainActor (IntegrationApproval) async -> Bool) async -> [String: Any] {
        guard scope.tools.contains(tool), let details, details.utf8.count <= 30_000,
              let args = try? JSONDecoder().decode([String: String].self, from: Data(details.utf8)) else {
            return ["error": "This integration or its arguments are unavailable for this turn."]
        }
        do {
            switch tool {
            case .sendMessage:
                let text = try required(args, "text", limit: 4096)
                guard let name = args["channel"], let channel = Channel(rawValue: name),
                      let destination = scope.destinations[channel] else {
                    throw AgentFailure(message: "Choose a connected messaging channel.")
                }
                let service = service(for: channel)
                guard try await service.destination() == destination else {
                    throw AgentFailure(message: "The messaging destination changed. Try again in a new turn.")
                }
                guard await approve(.init(title: "Send Message?", destination: "\(channel.title) · \(destination.name)", content: text, action: "Send")) else {
                    return ["error": "The message was not approved. Do not retry."]
                }
                try Task.checkCancellation()
                try await service.send(text, to: destination)
                return ["sent": true]
            case .contacts:
                try require(.contacts, scope: scope)
                let contacts = try await personalData.findContacts(required(args, "name", limit: 120))
                try require(.contacts, scope: scope)
                return ["contacts": contacts.map { ["name": $0.name, "emails": $0.emails] }]
            case .reminders:
                try require(.reminders, scope: scope)
                let date = try optional(args, "dueBy", limit: 10).map(MacPersonalData.localDate)
                let end = date.flatMap { Calendar.current.date(byAdding: .day, value: 1, to: $0) }
                let items = try await personalData.listReminders(list: optional(args, "list", limit: 120), dueBy: end)
                try require(.reminders, scope: scope)
                return ["reminders": items.map { item in
                    var fields = ["title": item.title, "list": item.list]
                    fields["dueDate"] = item.dueDate
                    return fields
                }]
            case .createReminder:
                try require(.reminders, scope: scope)
                let title = try required(args, "title", limit: 240)
                let dateText = try optional(args, "dueDate", limit: 10)
                let date = try dateText.map(MacPersonalData.localDate)
                let list = try await personalData.reminderList(optional(args, "list", limit: 120))
                let preview = [title, dateText.map { "Due \($0)" }].compactMap { $0 }.joined(separator: "\n")
                guard await approve(.init(title: "Create Reminder?", destination: list.title, content: preview, action: "Create Reminder")) else {
                    return ["error": "The reminder was not approved. Do not retry."]
                }
                try require(.reminders, scope: scope)
                try await personalData.createReminder(title: title, list: list, dueDate: date)
                return ["created": true]
            case .searchMail:
                try require(.mail, scope: scope)
                let messages = try await AppleMail.search(required(args, "query", limit: 120))
                try require(.mail, scope: scope)
                return ["messages": messages.map { ["from": $0.sender, "subject": $0.subject, "date": $0.date, "excerpt": $0.excerpt] }]
            case .draftMail:
                try require(.mail, scope: scope)
                let to = try required(args, "to", limit: 254)
                guard to.wholeMatch(of: /[A-Za-z0-9.!#$%&'*+=?^_`{|}~-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/) != nil else {
                    throw AgentFailure(message: "Supply one email address.")
                }
                let subject = try required(args, "subject", limit: 200)
                let body = try required(args, "body", limit: 4000)
                guard await approve(.init(title: "Open Mail Draft?", destination: to,
                                          content: "\(subject)\n\n\(body)", action: "Open Draft")) else {
                    return ["error": "The draft was not approved. Do not retry."]
                }
                try require(.mail, scope: scope)
                try await AppleMail.openDraft(to: to, subject: subject, body: body)
                return ["opened": true]
            case .createLinearIssue, .updateLinearIssue, .postLinearComment:
                return try await executeLinear(tool, args: args, scope: scope.linear, approve: approve)
            }
        } catch is CancellationError {
            return ["error": "The action was cancelled."]
        } catch {
            return ["error": error.localizedDescription]
        }
    }

    private func executeLinear(
        _ tool: Tool, args: [String: String], scope: LinearStore.WriteScope?,
        approve: @MainActor (IntegrationApproval) async -> Bool
    ) async throws -> [String: Any] {
        guard let scope, linear.writeScope == scope else {
            throw AgentFailure(message: "Linear write access changed. Start a new turn.")
        }
        let method: String
        let target: LinearRecord
        let action: String
        let preview: String
        var fields: [String: String] = [:]
        switch tool {
        case .createLinearIssue:
            let teamKey = try required(args, "teamKey", limit: 64).trimmingCharacters(in: .whitespacesAndNewlines)
            let title = try required(args, "title", limit: 255)
            let description = try linearDescription(args)
            let teams: LinearPageResponse<LinearRecord> = try await linear.read(
                "teams", variables: ["filter": ["key": ["eqIgnoreCase": teamKey]]], allowCached: false)
            guard teams.page.nodes.count == 1, let team = teams.page.nodes.first else {
                throw AgentFailure(message: "Supply an accessible Linear team key.")
            }
            method = "createIssue"
            target = team
            action = "Create Issue"
            fields = ["teamID": team.id, "draftID": UUID().uuidString.lowercased(), "title": title]
            fields["description"] = description
            preview = [title, description].compactMap { $0 }.joined(separator: "\n\n")
        case .updateLinearIssue, .postLinearComment:
            let issueID = try required(args, "issue", limit: 64).trimmingCharacters(in: .whitespacesAndNewlines)
            let issue: LinearItemResponse<LinearRecord> = try await linear.read(
                "issue", variables: ["id": issueID], allowCached: false)
            target = issue.item
            fields["id"] = target.id
            if tool == .updateLinearIssue {
                method = "updateIssue"
                action = "Update Issue"
                let title = try optional(args, "title", limit: 255)
                let description = try linearDescription(args)
                fields["title"] = title
                fields["description"] = description
                let changes = [
                    title.map { "Title → \($0)" },
                    description.map { $0.isEmpty ? "Clear description" : "Replace description with:\n\($0)" },
                ].compactMap { $0 }
                guard !changes.isEmpty else { throw AgentFailure(message: "Supply a title or description to update.") }
                preview = changes.joined(separator: "\n\n")
            } else {
                method = "createComment"
                action = "Post Comment"
                preview = try required(args, "body", limit: 6000)
                fields["body"] = preview
                fields["draftID"] = UUID().uuidString.lowercased()
            }
        default:
            throw AgentFailure(message: "Unknown Linear action.")
        }

        guard linear.writeScope == scope else {
            throw AgentFailure(message: "Linear write access changed. Start a new turn.")
        }
        let destination = [scope.identity.name, target.key, target.title].compactMap { $0 }.joined(separator: " · ")
        guard await approve(.init(title: "\(action) in Linear?", destination: destination, content: preview, action: action,
                                  linearTarget: target, linearIdentity: scope.identity)) else {
            return ["error": "The Linear change was not approved. Do not retry."]
        }
        try Task.checkCancellation()
        guard linear.writeScope == scope else {
            throw AgentFailure(message: "Linear write access changed. Start a new turn.")
        }
        let receipt = try await linear.write(method, fields: fields, as: scope.identity)
        var result: [String: Any] = ["success": true, "id": receipt.id]
        result["identifier"] = receipt.identifier ?? target.identifier
        if let url = receipt.url, url.scheme == "https", url.host == "linear.app" {
            result["url"] = url.absoluteString
        }
        return result
    }

    private func linearDescription(_ args: [String: String]) throws -> String? {
        guard let text = args["description"] else { return nil }
        guard text.unicodeScalars.count <= 6000 else {
            throw AgentFailure(message: "Supply a description of at most 6000 characters.")
        }
        return text
    }

    private func service(for channel: Channel) -> any MessagingChannel {
        switch channel {
        case .whatsapp: whatsapp
        case .telegram: telegram
        }
    }

    private func require(_ permission: Access, scope: Scope) throws {
        try Task.checkCancellation()
        guard access.contains(permission), revisions[permission] == scope.revisions[permission] else {
            throw AgentFailure(message: "Integration access changed. Start a new turn.")
        }
    }

    private func required(_ args: [String: String], _ key: String, limit: Int) throws -> String {
        guard let value = args[key], !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.unicodeScalars.count <= limit else {
            throw AgentFailure(message: "Supply a valid \(key) of at most \(limit) characters.")
        }
        return value
    }

    private func optional(_ args: [String: String], _ key: String, limit: Int) throws -> String? {
        guard args[key] != nil else { return nil }
        return try required(args, key, limit: limit)
    }
}
