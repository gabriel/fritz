import Foundation
import Fritz

extension ProviderConnection {
    public static let hanchoDefaultPort: UInt16 = 11437

    static func hanchoURL(port: UInt16) -> String { "http://127.0.0.1:\(port)/v1" }

    // A name alone must never cause a saved key to be sent to another host.
    public var hanchoPort: UInt16? {
        guard provider == .openAICompatible, name.caseInsensitiveCompare("Hancho") == .orderedSame,
              let baseURL, let number = URLComponents(string: baseURL)?.port,
              let port = UInt16(exactly: number), port >= 1024,
              baseURL == Self.hanchoURL(port: port) || baseURL == Self.hanchoURL(port: port) + "/"
        else { return nil }
        return port
    }
}

extension ModelsStore {
    public var hanchoConnection: ProviderConnection? { connections.first { $0.hanchoPort != nil } }

    struct HanchoListing: Decodable {
        struct Model: Decodable {
            let id: String
            let context: ModelContext
            let supportsTools: Bool
        }
        let models: [Model]
    }

    func discoverHancho(_ connection: ProviderConnection, key: String = "") async throws -> HanchoListing.Model? {
        var params: [String: Any] = ["connection": try connection.jsonObject(), "hancho": true]
        if !key.isEmpty { params["apiKey"] = key }
        let listing: HanchoListing = try await agent.request("models.list", params: params)
        return listing.models.first
    }

    public func connectHancho(port: UInt16, key: String) async throws -> ChatModelOption {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard port >= 1024, key.hasPrefix("hch_") else {
            throw AgentFailure(message: "Use a Local API key created in Hancho and a port from 1024 to 65535.")
        }
        let existing = hanchoConnection
        var connection = existing ?? ProviderConnection(name: "Hancho", provider: .openAICompatible)
        connection.baseURL = ProviderConnection.hanchoURL(port: port)
        guard let running = try await discoverHancho(connection, key: key) else {
            throw AgentFailure(message: "Load a model in Hancho, then try again.")
        }
        try Task.checkCancellation()
        guard existing == hanchoConnection else {
            throw AgentFailure(message: "The Hancho connection changed. Reopen the model picker.")
        }
        connection.modelID = running.id
        try await save(connection, key: key)
        try Task.checkCancellation()
        guard let model = hanchoModel, model.connectionID == connection.id, model.modelID == running.id else {
            throw AgentFailure(message: "Hancho’s running model changed. Reopen the model picker.")
        }
        return model
    }
}
