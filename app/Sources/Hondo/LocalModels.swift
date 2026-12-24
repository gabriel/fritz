import Foundation

/// Catalog IDs refer only to bundled, pinned chat models. Absolute paths are
/// local files chosen in the open panel. Neither form accepts an endpoint.
struct LocalModel: Identifiable, Decodable, Sendable {
    let id: String
    let name: String
    let file: String
    let size: Int64
    let memoryGB: Int
}

struct Message: Codable, Equatable, Sendable {
    enum Role: String, Codable { case user, assistant }
    let role: Role
    let content: String
}

struct ModelRequest: Encodable, Sendable {
    enum Operation: String, Encodable { case download, chat }
    let operation: Operation
    let directory: String
    let model: String
    var messages: [Message]?
}

struct ModelEvent: Decodable, Sendable {
    enum Kind: String, Decodable { case progress, loading, generating, delta, complete, error }
    let type: Kind
    var text: String?
    var message: String?
    var truncated: Bool?
    var fraction: Double?
    var downloaded: Int64?
    var status: String?
}

struct ChatFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
