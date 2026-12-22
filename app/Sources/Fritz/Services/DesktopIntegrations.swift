import AppKit
import Foundation
import Fritz
import Observation

struct IntegrationApproval: Identifiable, Codable {
    var id = UUID()
    let title: String
    let destination: String
    let content: String
    let action: String

    var isQuestion: Bool { action == "Answer" }

    var reviewLabel: String {
        switch action {
        case "Answer": "Answer question"
        case "Create Reminder": "Review reminder"
        case "Generate MP3": "Review audio"
        case "Translate": "Review translation"
        case "Search": "Review search"
        case "Open Draft": "Review mail draft"
        case "Open in Messages": "Review message draft"
        default: "Review message"
        }
    }
}

enum ConnectedAppIssue: Equatable {
    case denied(String)
    case failure(String)
}

@MainActor @Observable final class DesktopIntegrations {
    enum Access: String, Codable, CaseIterable, Identifiable {
        case contacts = "Contacts"
        case reminders = "Reminders"
        case mail = "Mail"
        case messages = "Messages"
        case messagesHistory = "Messages History"

        var title: String { self == .messages ? "Messages Drafts" : rawValue }

        var id: String { rawValue }
    }

    enum Tool: String, CaseIterable {
        case apiSpeech = "api_speech"
        case apiTranslate = "api_translate"
        case apiLookup = "api_lookup"
        case speech = "elevenlabs_speech"
        case soundEffect = "elevenlabs_sound_effect"
        case wikipedia = "search_wikipedia"
        case wikidata = "search_wikidata"
        case openLibrary = "search_open_library"
        case libraryOfCongress = "search_library_of_congress"
        case crossref = "search_crossref"
        case europePMC = "search_europe_pmc"
        case gbif = "search_gbif"
        case openMeteo = "search_open_meteo"
        case artInstitute = "search_art_institute"
        case itunes = "search_itunes"
        case tvmaze = "search_tvmaze"
        case musicBrainz = "search_music_brainz"
        case github = "search_github"
        case npm = "search_npm"
        case stackOverflow = "search_stack_overflow"
        case hackerNews = "search_hacker_news"
        case listWhatsAppGroups = "list_whatsapp_groups"
        case readWhatsAppMessages = "read_whatsapp_messages"
        case sendMessage = "channel_send"
        case contacts = "find_contacts"
        case reminders = "list_reminders"
        case createReminder = "create_reminder"
        case searchMail = "search_mail"
        case draftMail = "draft_mail"
        case draftMessage = "draft_message"
        case searchMessages = "search_messages"
        case searchGmail = "search_gmail"
        case readGmail = "read_gmail"
        case searchDrive = "search_google_drive"
        case readDocument = "read_google_document"
        case readSheet = "read_google_sheet"
    }

    enum Channel: String, CaseIterable {
        case whatsapp
        case telegram

        var title: String { self == .whatsapp ? "WhatsApp" : "Telegram" }
    }

    struct Scope {
        let tools: Set<Tool>
        let destinations: [Channel: [ChannelDestination]]
        let revisions: [Access: UUID]
        let googleRevision: UUID
        let apiGrants: [String: APIConnections.Grant]
        let audioRevision: UUID
        let searchRevision: UUID

        var writableChannels: [String] {
            destinations.compactMap { channel, groups in
                groups.contains(where: \.write) ? channel.rawValue : nil
            }.sorted()
        }
    }

    let apiConnections = APIConnections(keychainService: LegacyProfiles.shared.current.keychainService, configuration: .ephemeral)
    let elevenLabs = ElevenLabs(keychainService: LegacyProfiles.shared.current.keychainService, configuration: .ephemeral)
    private(set) var searches: Set<String> = []
    private var searchRevision = UUID()
    private var searchTransport = APITransport(configuration: .ephemeral)
    let google = GoogleWorkspace(keychainService: LegacyProfiles.shared.current.keychainService, configuration: .ephemeral)
    let telegram = TelegramChannel()
    private let whatsapp: WhatsAppChannel
    private let messagesHistory: AppleMessagesHistory
    private let personalData = MacPersonalData()
    private let database: AppDatabase
    private var access: Set<Access> = []
    private var revisions: [Access: UUID] = [:]
    private(set) var loadError: String?
    private(set) var issues: [Access: ConnectedAppIssue] = [:]

    init(database: AppDatabase, agent: AgentClient, messagesHistory: AppleMessagesHistory = AppleMessagesHistory()) {
        self.messagesHistory = messagesHistory
        self.database = database
        whatsapp = WhatsAppChannel(agent: agent)
        do {
            access = try database.setting("desktopIntegrationAccess") ?? []
            searches = try database.setting("enabledAPISearches") ?? []
            revisions = Dictionary(uniqueKeysWithValues: Access.allCases.map { ($0, UUID()) })
        } catch { loadError = "Could not load integration settings. Reopen Fritz and try again." }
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
        google.start()
        elevenLabs.start()
        apiConnections.start()
    }

    func stop() {
        google.stop()
        elevenLabs.stop()
        apiConnections.stop()
        searchRevision = UUID()
        searchTransport.session.invalidateAndCancel()
        telegram.stop()
        whatsapp.stop()
    }

    func isEnabled(_ permission: Access) -> Bool { access.contains(permission) }

    func refreshPermissions() {
        for (permission, allowed) in [
            (Access.contacts, MacPersonalData.contactsAllowed),
            (.reminders, MacPersonalData.remindersAllowed),
        ] {
            if allowed {
                if case .denied = issues[permission] { issues[permission] = nil }
            } else if isEnabled(permission), issues[permission] == nil {
                issues[permission] = .denied(permission.title)
            }
        }
    }

    func set(_ permission: Access, enabled: Bool) async {
        do {
            if enabled {
                switch permission {
                case .contacts:
                    guard try await personalData.requestContacts() else {
                        issues[permission] = .denied(permission.title)
                        return
                    }
                case .reminders:
                    guard try await personalData.requestReminders() else {
                        issues[permission] = .denied(permission.title)
                        return
                    }
                case .messagesHistory:
                    try await messagesHistory.checkAccess()
                case .mail, .messages: break
                }
            }
            try Task.checkCancellation()
            var updated = access
            if enabled { updated.insert(permission) } else { updated.remove(permission) }
            try database.set(updated, for: "desktopIntegrationAccess")
            access = updated
            revisions[permission] = UUID()
            issues[permission] = nil
        } catch is CancellationError {} catch { issues[permission] = .failure(error.localizedDescription) }
    }

    func set(_ api: PublicSearch, enabled: Bool) throws {
        var next = searches
        if enabled { next.insert(api.id.rawValue) } else { next.remove(api.id.rawValue) }
        try database.set(next, for: "enabledAPISearches")
        searches = next
        searchRevision = UUID()
        searchTransport.session.invalidateAndCancel()
        searchTransport = APITransport(configuration: .ephemeral)
    }

    func scope() async -> Scope {
        var tools: Set<Tool> = []
        var destinations: [Channel: [ChannelDestination]] = [:]
        for channel in Channel.allCases {
            guard let groups = try? await service(for: channel).destinations(), !groups.isEmpty else { continue }
            destinations[channel] = groups
            if groups.contains(where: \.write) { tools.insert(.sendMessage) }
            if channel == .whatsapp {
                tools.insert(.listWhatsAppGroups)
                if groups.contains(where: \.read) { tools.insert(.readWhatsAppMessages) }
            }
        }
        if access.contains(.contacts), MacPersonalData.contactsAllowed { tools.insert(.contacts) }
        if access.contains(.reminders), MacPersonalData.remindersAllowed { tools.formUnion([.reminders, .createReminder]) }
        if access.contains(.mail) { tools.formUnion([.searchMail, .draftMail]) }
        if access.contains(.messages) { tools.insert(.draftMessage) }
        if access.contains(.messagesHistory) { tools.insert(.searchMessages) }
        tools.formUnion(google.tools)
        tools.formUnion(apiConnections.grants.values.map(\.tool))
        if elevenLabs.enabled { tools.formUnion([.speech, .soundEffect]) }
        for api in PublicSearch.all where searches.contains(api.id.rawValue) { tools.insert(api.id) }
        return Scope(tools: tools, destinations: destinations, revisions: revisions, googleRevision: google.revision,
                     apiGrants: apiConnections.grants, audioRevision: elevenLabs.revision, searchRevision: searchRevision)
    }

    func execute(_ tool: Tool, details: String?, scope: Scope,
                 approve: @MainActor (IntegrationApproval) async -> Bool) async -> [String: Any] {
        guard scope.tools.contains(tool), let details, details.utf8.count <= 30_000,
              let args = try? JSONDecoder().decode([String: String].self, from: Data(details.utf8)) else {
            return ["error": "This integration or its arguments are unavailable for this turn."]
        }
        do {
            switch tool {
            case .apiLookup, .apiTranslate, .apiSpeech:
                return try await apiConnections.execute(tool, args: args, scope: scope.apiGrants,
                                                        directory: .downloadsDirectory, approve: approve)
            case .speech, .soundEffect:
                let effect = tool == .soundEffect
                let text = try required(args, "text", limit: effect ? 450 : 2500)
                let file = try await elevenLabs.generate(text: text, effect: effect, revision: scope.audioRevision,
                                                        directory: .downloadsDirectory, approve: approve)
                return ["saved": true, "folder": "Downloads", "filename": file.lastPathComponent]
            case .listWhatsAppGroups:
                let groups = try await whatsapp.destinations()
                guard groups == scope.destinations[.whatsapp] else {
                    throw AgentFailure(message: "WhatsApp access changed. Start a new turn.")
                }
                return ["groups": groups.map { group -> [String: Any] in
                    ["groupId": group.id, "name": group.name, "read": group.read, "write": group.write]
                }]
            case .readWhatsAppMessages:
                let id = try required(args, "groupId", limit: 128)
                guard let group = scope.destinations[.whatsapp]?.first(where: { $0.id == id && $0.read }) else {
                    throw AgentFailure(message: "Choose a WhatsApp group with read access.")
                }
                let messages = try await whatsapp.messages(in: group)
                return ["groupId": id, "messages": messages.map { message -> [String: Any] in
                    ["timestamp": Date(timeIntervalSince1970: message.timestamp).ISO8601Format(),
                     "fromMe": message.fromMe, "text": message.text]
                }]
            case .sendMessage:
                let text = try required(args, "text", limit: 4096)
                guard let name = args["channel"], let channel = Channel(rawValue: name),
                      let groups = scope.destinations[channel] else {
                    throw AgentFailure(message: "Choose a connected messaging channel.")
                }
                let groupID = try optional(args, "groupId", limit: 128)
                let writable = groups.filter { $0.write && (groupID == nil || (channel == .whatsapp && $0.id == groupID)) }
                guard writable.count == 1, let destination = writable.first else {
                    throw AgentFailure(message: "Choose one writable destination. For WhatsApp use groupId from list_whatsapp_groups.")
                }
                let service = service(for: channel)
                guard try await service.destinations().contains(destination) else {
                    throw AgentFailure(message: "The messaging destination changed. Try again in a new turn.")
                }
                let label = channel == .whatsapp ? "\(destination.name) (\(destination.id))" : destination.name
                guard await approve(.init(title: "Send Message?", destination: "\(channel.title) · \(label)", content: text, action: "Send")) else {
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
            case .searchGmail:
                return try await google.read(.gmail(required(args, "query", limit: 400)), revision: scope.googleRevision)
            case .readGmail:
                return try await google.read(.message(required(args, "id", limit: 256)), revision: scope.googleRevision)
            case .searchDrive:
                return try await google.read(.drive(required(args, "query", limit: 400)), revision: scope.googleRevision)
            case .readDocument:
                return try await google.read(.document(required(args, "id", limit: 256)), revision: scope.googleRevision)
            case .readSheet:
                let id = try required(args, "id", limit: 256)
                let range = try optional(args, "range", limit: 200)
                return try await google.read(.spreadsheet(id, range: range), revision: scope.googleRevision)
            case .searchMail:
                try require(.mail, scope: scope)
                let messages = try await AppleMail.search(required(args, "query", limit: 120))
                try require(.mail, scope: scope)
                return ["messages": messages.map { ["from": $0.sender, "subject": $0.subject, "date": $0.date, "excerpt": $0.excerpt] }]
            case .draftMail:
                try require(.mail, scope: scope)
                let to = try required(args, "to", limit: 254)
                guard isEmailAddress(to) else {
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
            case .searchMessages:
                try require(.messagesHistory, scope: scope)
                let page = try await messagesHistory.search(
                    query: optional(args, "query", limit: 120),
                    chatID: optional(args, "chatId", limit: 19),
                    cursor: optional(args, "cursor", limit: 64)
                )
                try require(.messagesHistory, scope: scope)
                var result: [String: Any] = ["messages": page.messages]
                result["nextCursor"] = page.nextCursor
                if page.skippedBodies > 0 { result["skippedBodies"] = page.skippedBodies }
                return result
            case .draftMessage:
                try require(.messages, scope: scope)
                let to = try required(args, "to", limit: 254)
                guard isEmailAddress(to) || to.wholeMatch(of: /[+]?[0-9]{7,15}/) != nil else {
                    throw AgentFailure(message: "Supply one email address or phone number with 7–15 digits and an optional leading +.")
                }
                let text = try required(args, "text", limit: 4096)
                guard await approve(.init(title: "Open Draft in Messages?", destination: to,
                                          content: text, action: "Open in Messages")) else {
                    return ["error": "The draft was not approved. Do not retry."]
                }
                try require(.messages, scope: scope)
                guard let service = NSSharingService(named: .composeMessage), service.canPerform(withItems: [text]) else {
                    throw AgentFailure(message: "The Messages composer is unavailable. Check your Messages setup on this Mac.")
                }
                service.recipients = [to]
                service.perform(withItems: [text])
                return ["composerRequested": true]
            default:
                guard let api = PublicSearch.all.first(where: { $0.id == tool }) else {
                    throw AgentFailure(message: "Unknown search service.")
                }
                let query = try required(args, "query", limit: 200)
                try requireSearch(tool, scope)
                guard await approve(.init(title: "Share Search Query?", destination: api.name,
                                          content: query, action: "Search")) else {
                    return ["error": "Search declined. Do not retry."]
                }
                try requireSearch(tool, scope)
                let results = try await api.search(query, using: searchTransport)
                try requireSearch(tool, scope)
                return ["source": api.name, "results": results]
            }
        } catch is CancellationError {
            return ["error": "The action was cancelled."]
        } catch {
            return ["error": error.localizedDescription]
        }
    }

    private func requireSearch(_ tool: Tool, _ scope: Scope) throws {
        try Task.checkCancellation()
        guard searchRevision == scope.searchRevision, searches.contains(tool.rawValue) else {
            throw AgentFailure(message: "API access changed. Start a new turn.")
        }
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

    private func isEmailAddress(_ value: String) -> Bool {
        value.wholeMatch(of: /[A-Za-z0-9.!#$%&'*+=?^_`{|}~-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/) != nil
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
