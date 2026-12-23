import Foundation
import Fritz
import Observation

/// One explicitly configured destination. No history access or inbound listener.
@MainActor @Observable final class SlackChannel: MessagingChannel {
    private struct Connection: Codable {
        let token: String
        let workspace: String
        let channelID: String
        let name: String
        let externallyShared: Bool
        let revision: String

        var destination: ChannelDestination {
            let label = "\(workspace) · #\(name) (\(channelID))" + (externallyShared ? " · Slack Connect" : "")
            return ChannelDestination(id: channelID, name: label, revision: revision, read: false, write: true)
        }
    }

    private struct Identity: Decodable { let team: String; let bot_id: String }
    private struct Conversation: Decodable {
        let id: String
        let name: String
        let is_channel: Bool
        let is_group: Bool
        let is_mpim: Bool
        let is_archived: Bool
        let is_member: Bool
        let is_ext_shared: Bool
    }
    private struct Info: Decodable { let channel: Conversation }
    private struct Receipt: Decodable { let channel: String; let ts: String }
    private struct Status: Decodable { let ok: Bool; let error: String? }

    private let store: ConnectionKeychain<Connection>
    private let transport: APITransport
    private var connection: Connection?
    private(set) var loadError: String?
    var destination: ChannelDestination? { connection?.destination }

    init(keychainService: String = LegacyProfiles.shared.current.keychainService,
         configuration: URLSessionConfiguration = .ephemeral) {
        store = ConnectionKeychain(service: keychainService, channel: .slack)
        transport = APITransport(configuration: configuration)
    }

    func start() {
        do {
            connection = try store.load()
            loadError = nil
        } catch {
            connection = nil
            loadError = error.localizedDescription
        }
    }

    func stop() {
        connection = nil
        transport.session.invalidateAndCancel()
    }

    func connect(token: String, channelID: String) async throws {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = channelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.hasPrefix("xoxb-"), (6...4096).contains(token.utf8.count),
              token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw AgentFailure(message: "Enter a Slack bot token starting with xoxb-.")
        }
        guard id.first == "C" || id.first == "G", (2...64).contains(id.utf8.count),
              id.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }) else {
            throw AgentFailure(message: "Copy the channel ID from Slack’s channel details.")
        }
        let identity: Identity = try await request("auth.test", token: token)
        let channel = try await conversation(id, token: token)
        try Task.checkCancellation()
        let next = Connection(token: token, workspace: identity.team, channelID: id, name: channel.name,
                              externallyShared: channel.is_ext_shared, revision: UUID().uuidString)
        try store.save(next)
        connection = next
        loadError = nil
    }

    func disconnect() throws {
        try store.remove()
        connection = nil
        loadError = nil
    }

    func destinations() async throws -> [ChannelDestination] {
        destination.map { [$0] } ?? []
    }

    func send(_ text: String, to destination: ChannelDestination) async throws {
        guard let connection, connection.destination == destination else {
            throw AgentFailure(message: "The Slack destination changed. Review the message again.")
        }
        let channel = try await conversation(destination.id, token: connection.token)
        guard self.destination == destination, channel.name == connection.name,
              channel.is_ext_shared == connection.externallyShared else {
            throw AgentFailure(message: "The Slack channel changed. Reconnect Slack and review the message again.")
        }
        // Prevent Slack markup in proposed text from turning into active mentions.
        let plain = text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        let receipt: Receipt = try await request("chat.postMessage", token: connection.token, payload: [
            "channel": destination.id, "text": plain, "mrkdwn": false, "parse": "none",
            "unfurl_links": false, "unfurl_media": false,
        ])
        guard receipt.channel == destination.id, !receipt.ts.isEmpty else { throw Self.uncertainDelivery }
    }

    private func conversation(_ id: String, token: String) async throws -> Conversation {
        let info: Info = try await request("conversations.info", token: token, channelID: id)
        let channel = info.channel
        guard channel.id == id, channel.is_channel || channel.is_group, !channel.is_mpim,
              !channel.is_archived, channel.is_member, !channel.name.isEmpty else {
            throw AgentFailure(message: "Invite the bot to an active Slack channel and check its ID.")
        }
        return channel
    }

    private static let uncertainDelivery = AgentFailure(message: "Slack delivery is uncertain. Check the channel before retrying.")

    private func request<T: Decodable>(_ method: String, token: String, channelID: String? = nil,
                                       payload: [String: Any]? = nil) async throws -> T {
        var url = URL(string: "https://slack.com/api/")!.appendingPathComponent(method)
        if let channelID { url.append(queryItems: [URLQueryItem(name: "channel", value: channelID)]) }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpMethod = channelID == nil ? "POST" : "GET"
        if let payload {
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        }
        let data: Data
        do { data = try await transport.fetch(request, service: "Slack") }
        catch {
            try Task.checkCancellation()
            if payload != nil { throw Self.uncertainDelivery }
            throw error
        }
        try Task.checkCancellation()
        let decoder = JSONDecoder()
        let status = try? decoder.decode(Status.self, from: data)
        guard status?.ok == true,
              let result = try? decoder.decode(T.self, from: data) else {
            switch status?.error {
            case "invalid_auth", "token_revoked", "token_expired", "account_inactive":
                throw AgentFailure(message: "Reconnect Slack with a valid bot token.")
            case "missing_scope":
                throw AgentFailure(message: "Check the bot permissions in the setup guide and reinstall the Slack app.")
            case "not_in_channel", "channel_not_found", "is_archived":
                throw AgentFailure(message: "Check the channel ID and invite the bot to an active channel.")
            default:
                if payload != nil { throw Self.uncertainDelivery }
                throw AgentFailure(message: "Check the Slack bot token, permissions and channel ID.")
            }
        }
        return result
    }
}
