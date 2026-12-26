import Foundation
import FritzChatCore

public typealias ModelGuidance = FritzChatCore.ModelGuidance

// Request options come from the same release as the agent and its harnesses.
extension ModelGuidance {
    public static func lookup(_ provider: AIProviderPreset, modelID: String) -> Self {
        let ollama = provider == .adapter(.ollama)
        let key = provider == .adapter(.openAI) || ollama ? modelID.lowercased() : modelID
        let parts = ollama ? key.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false) : []
        let snapshot = ModelCatalogSnapshot.current
        let entry = snapshot.guidance[provider.id]?[parts.first.map(String.init) ?? key]
        let tag = parts.count == 2 ? String(parts[1]) : "latest"
        let reviewed = provider == .adapter(.openAI) ? snapshot.openAI[modelID.lowercased()] : nil
        let option = entry?.reasoning_options?.first { option in
            option.default != nil && (!ollama || option.tags?.contains { $0.lowercased() == tag } == true)
        }
        return Self(description: entry?.description, efforts: reviewed?.reasoningEfforts ?? option?.choices ?? [],
                    defaultEffort: reviewed?.defaultReasoning ?? option?.default,
                    reasons: entry?.reasoning == true || entry?.capabilities?.contains("Reasoning") == true
                        || entry?.capabilities?.contains("thinking") == true)
    }

    struct Entry: Decodable, Sendable {
        let id: String
        var description: String?
        let reasoning: Bool?
        let capabilities: [String]?
        let reasoning_options: [Option]?
        let ollama_tag: String?
        let repository: String?
    }

    private struct Catalog: Decodable {
        struct Inventory: Decodable { let models: [Entry] }
        struct Provider: Decodable { let models: [String: Entry] }
        struct Info: Decodable { let providers: [String: Provider] }
        let model_info: Info
        let local_chat, local_decision, ollama_local: Inventory
        let remote_decision: [String: Entry]
    }

    static func entries(from decoder: any Decoder) throws -> [String: [String: Entry]] {
        let catalog = try Catalog(from: decoder)
        var result = catalog.model_info.providers.mapValues(\.models)
        for entry in catalog.ollama_local.models {
            result["ollama", default: [:]][entry.id] = entry
        }
        for var entry in catalog.local_chat.models {
            if entry.description == nil, entry.ollama_tag != nil, let name = entry.repository?.split(separator: "/").last {
                entry.description = result["ollama"]?[String(name)]?.description
            }
            result["fritz", default: [:]][entry.id] = entry
        }
        for entry in catalog.local_decision.models { result["ollaya", default: [:]][entry.id] = entry }
        for (provider, entry) in catalog.remote_decision { result[provider] = [entry.id: entry] }
        return result
    }
}
