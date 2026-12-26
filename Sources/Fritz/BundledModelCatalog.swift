import ModelCatalog

enum BundledModelCatalog {
    static func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try PinnedCatalog.decode(type)
    }

    private struct Decision: Decodable { let id: String; let name: String }
    private struct Decisions: Decodable { let remote_decision: [String: Decision] }

    private static let decisions: [String: Decision] = {
        guard let catalog = try? decode(Decisions.self) else {
            preconditionFailure("Missing or invalid bundled remote decision catalog")
        }
        return catalog.remote_decision
    }()

    static func decisionModel(for provider: AIProviderKind) -> DiscoveredAIModel {
        guard let decision = decisions[provider.rawValue], !decision.id.isEmpty else {
            preconditionFailure("Missing bundled decision model for \(provider.rawValue)")
        }
        return DiscoveredAIModel(id: decision.id, displayName: decision.name)
    }
}
