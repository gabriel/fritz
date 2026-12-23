import Foundation
import Fritz
import Security

struct ChannelDestination: Equatable {
    let id: String
    let name: String
    let revision: String
    let read: Bool
    let write: Bool
}

typealias ChannelReply = @MainActor (String) async throws -> String

/// Only channels with inbound support receive the app’s reply handler.
@MainActor protocol MessagingChannel {
    func destinations() async throws -> [ChannelDestination]
    func send(_ text: String, to destination: ChannelDestination) async throws
    func stop()
}

@MainActor final class WhatsAppChannel: MessagingChannel {
    private let client: IntegrationClient
    private let worker: WhatsAppRemoteWorker

    init(agent: AgentClient) {
        client = IntegrationClient(transport: agent)
        worker = WhatsAppRemoteWorker(client: client, invalidate: {}, formatReply: { $0 })
    }

    func destinations() async throws -> [ChannelDestination] {
        let status = try await client.whatsAppConnection()
        guard status.enabled, status.saved, let epoch = status.remoteEpoch else { return [] }
        return status.groupAccess.map { group in
            ChannelDestination(id: group.id, name: group.name, revision: epoch,
                               read: group.read, write: group.write)
        }
    }

    func messages(in group: ChannelDestination) async throws -> [WhatsAppMessage] {
        try await client.whatsAppMessages(group.id, expectedEpoch: group.revision)
    }

    func send(_ text: String, to destination: ChannelDestination) async throws {
        try await client.sendWhatsApp(text: text, expectedDestinationID: destination.id, expectedEpoch: destination.revision)
    }

    func start(reply: @escaping ChannelReply) { worker.start(execute: reply) }
    func stop() { worker.stop() }
}

struct ConnectionKeychain<Connection: Codable> {
    let service: String
    let title: String

    init(service: String, channel: DesktopIntegrations.Channel) {
        self.init(service: service + "." + channel.rawValue, title: channel.title)
    }

    init(service: String, title: String) {
        self.service = service
        self.title = title
    }

    func remove() throws {
        let result = SecItemDelete(keychainQuery as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else {
            throw AgentFailure(message: "Could not remove \(title) from Fritz’s Keychain.")
        }
    }

    private var keychainQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: "connection-v1"]
    }

    func load() throws -> Connection? {
        var query = keychainQuery
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let connection = try? JSONDecoder().decode(Connection.self, from: data) else {
            throw AgentFailure(message: "Could not read \(title) from Fritz’s Keychain.")
        }
        return connection
    }

    func save(_ connection: Connection) throws {
        let values = [kSecValueData as String: try JSONEncoder().encode(connection)]
        let updated = SecItemUpdate(keychainQuery as CFDictionary, values as CFDictionary)
        let status = updated == errSecItemNotFound
            ? SecItemAdd(keychainQuery.merging(values) { _, value in value } as CFDictionary, nil) : updated
        guard status == errSecSuccess else {
            throw AgentFailure(message: "Could not save \(title) in Fritz’s Keychain.")
        }
    }
}
