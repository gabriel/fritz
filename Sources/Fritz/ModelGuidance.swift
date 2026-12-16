import Foundation

/// Request options stay pinned to the same catalog as the bundled harness.
/// A reasoning capability alone does not establish that effort can be set.
public struct ModelGuidance: Sendable {
    public let description: String?
    public let efforts: [ChatReasoningEffort]
    public let defaultEffort: ChatReasoningEffort?
    private let reasons: Bool

    public var reasoningSummary: String? {
        guard let defaultEffort else { return reasons ? "Reasoning managed by the model" : nil }
        if efforts.count == 1 { return "Reasoning effort · \(defaultEffort.displayName) only" }
        let labels = efforts.map { $0.displayName + ($0 == defaultEffort ? " (default)" : "") }
        return "Reasoning effort · " + labels.joined(separator: ", ")
    }

    public var details: String {
        [description, reasoningSummary].compactMap { $0 }.joined(separator: "\n")
    }

    public static func lookup(_ provider: AIProviderPreset, modelID: String) -> Self {
        let ollama = provider == .adapter(.ollama)
        let key = provider == .adapter(.openAI) || ollama ? modelID.lowercased() : modelID
        let parts = ollama ? key.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false) : []
        let entry = entries[provider.id]?[parts.first.map(String.init) ?? key]
        let tag = parts.count == 2 ? String(parts[1]) : "latest"
        let reviewed = provider == .adapter(.openAI) ? OpenAIModelCatalog.entry(for: modelID) : nil
        let option = entry?.reasoning_options?.first { option in
            option.default != nil && (!ollama || option.tags?.contains { $0.lowercased() == tag } == true)
        }
        let choices: [ChatReasoningEffort] = option?.type == "toggle" ? [.none, .on] : option?.values ?? []
        return Self(description: entry?.description, efforts: reviewed?.reasoningEfforts ?? choices,
                    defaultEffort: reviewed?.defaultReasoning ?? option?.default,
                    reasons: entry?.reasoning == true || entry?.capabilities?.contains("Reasoning") == true
                        || entry?.capabilities?.contains("thinking") == true)
    }

    private struct Option: Decodable, Sendable {
        let type: String
        let tags: [String]?
        let values: [ChatReasoningEffort]?
        let `default`: ChatReasoningEffort?
    }

    private struct Entry: Decodable, Sendable {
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

    private static let entries: [String: [String: Entry]] = {
        guard let catalog = try? BundledModelCatalog.decode(Catalog.self) else {
            preconditionFailure("Missing or invalid bundled model guidance")
        }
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
    }()
}
