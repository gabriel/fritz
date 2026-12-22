import Foundation
import Fritz

struct ChannelDestination: Equatable {
    let id: String
    let name: String
    let revision: String
    let read: Bool
    let write: Bool
}

typealias ChannelReply = @MainActor (String) async throws -> String

/// A channel owns delivery and inbound authorization. The app supplies turn policy.
@MainActor protocol MessagingChannel {
    func destinations() async throws -> [ChannelDestination]
    func send(_ text: String, to destination: ChannelDestination) async throws
    func start(reply: @escaping ChannelReply)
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
