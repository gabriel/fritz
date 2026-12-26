import Foundation
import FritzChatCore
import Observation

/// The desktop app updates all catalog sections together. Standalone pricing
/// clients can still use the public, read-only prices without a native agent.
@MainActor @Observable
public final class RemoteModelCatalog {
    public private(set) var error: String?
    private var cache: Cache?
    public private(set) var catalogVersion = 0
    private var providers: [String: Provider] = [:]
    private var decisionModels: [String: Model] = [:]
    private let cacheURL: URL?
    private let session: URLSession
    private var refreshTask: Task<Void, Never>?
    public var isRefreshing: Bool { refreshTask != nil }
    @ObservationIgnored private var desktop: (updater: NativeCatalogUpdates, agent: AgentClient)?
    @ObservationIgnored private var release: NativeCatalogRelease?

    public struct Rates: Codable, Equatable, Sendable {
        public let input: Double
        public let output: Double
        public let cache_read: Double?
        public let cache_write: Double?

        public func breakdown(_ usage: ChatUsageCall) -> ChatUsageCostBreakdown? {
            let read = min(usage.inputTokens, usage.cachedInputTokens)
            let write = min(usage.inputTokens - read, usage.cacheCreationInputTokens)
            guard read == 0 || cache_read != nil, write == 0 || cache_write != nil else { return nil }
            let rates = [input, output, cache_read ?? 0, cache_write ?? 0]
            guard rates.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
            return ChatUsageCostBreakdown(
                uncachedInputUSD: (Double(usage.inputTokens - read - write) * input + Double(write) * (cache_write ?? 0)) / 1_000_000,
                cachedInputUSD: Double(read) * (cache_read ?? 0) / 1_000_000,
                outputUSD: Double(usage.outputTokens) * output / 1_000_000)
        }
    }
    public struct Cost: Codable, Sendable {
        public let input: Double
        public let output: Double
        public let cache_read: Double?
        public let cache_write: Double?
        public let tiers: [Tier]?
        public let context_over_200k: Rates?
        public struct Tier: Codable, Sendable {
            public let input: Double
            public let output: Double
            public let cache_read: Double?
            public let cache_write: Double?
            public let tier: Threshold
            public struct Threshold: Codable, Sendable { public let type: String; public let size: UInt64? }
        }
        public func breakdown(_ usage: ChatUsageCall) -> ChatUsageCostBreakdown? {
            var rates = Rates(input: input, output: output, cache_read: cache_read, cache_write: cache_write)
            if let tiers, !tiers.isEmpty {
                guard tiers.allSatisfy({ $0.tier.type == "context" && $0.tier.size != nil }) else { return nil }
                for tier in tiers.sorted(by: { $0.tier.size! < $1.tier.size! }) where usage.inputTokens > tier.tier.size! {
                    rates = Rates(input: tier.input, output: tier.output, cache_read: tier.cache_read, cache_write: tier.cache_write)
                }
            } else if let context_over_200k, usage.inputTokens > 200_000 {
                rates = context_over_200k
            }
            return rates.breakdown(usage)
        }
    }
    struct Model: Decodable, Sendable {
        let cost: Cost?
        let information: [String: ModelCatalogValue]
        init(from decoder: any Decoder) throws {
            information = try decoder.singleValueContainer().decode([String: ModelCatalogValue].self)
            if let value = information["cost"], value != .null {
                cost = try JSONDecoder().decode(Cost.self, from: JSONEncoder().encode(value))
            } else { cost = nil }
        }
    }
    struct Provider: Decodable, Sendable { let models: [String: Model] }
    struct Catalog: Decodable, Sendable {
        let schema_version: Int
        let catalog_version: Int
        let model_info: ModelInfo
        let remote_decision: [String: Model]?
        struct ModelInfo: Decodable, Sendable { let currency: String; let unit: String; let providers: [String: Provider] }
    }
    private struct Cache: Codable { let catalog: Data; let etag: String?; let lastModified: String? }

    public init(cacheURL: URL? = nil, session: URLSession = .shared) {
        self.cacheURL = cacheURL
        self.session = session
        use(ModelCatalogSnapshot.bundled.pricing)
        if let cacheURL, FileManager.default.fileExists(atPath: cacheURL.path) {
            do {
                let saved = try JSONDecoder().decode(Cache.self, from: Data(contentsOf: cacheURL))
                let catalog: Catalog
                do {
                    catalog = try Self.decode(saved.catalog)
                } catch DecodingError.typeMismatch(_, let context)
                    where context.codingPath.last?.stringValue == "catalog_version" {
                    return
                }
                if catalog.catalog_version >= catalogVersion {
                    use(catalog)
                    cache = saved
                }
            }
            catch { self.error = "Could not read pricing catalog: \(error.localizedDescription)" }
        }
    }

    public convenience init(workspace: URL, agent: AgentClient) {
        self.init()
        let url = workspace.appendingPathComponent("model-catalog-v1.signed")
        let updater = NativeCatalogUpdates(app: .fritz, cacheURL: url)
        desktop = (updater, agent)
        do {
            if let cached = try updater.cached(after: catalogVersion) {
                let snapshot = try JSONDecoder().decode(ModelCatalogSnapshot.self, from: cached.data)
                adopt(snapshot, release: cached)
            }
        } catch { self.error = "Could not read saved model catalog: \(error.localizedDescription)" }
    }

    private func adopt(_ snapshot: ModelCatalogSnapshot, release: NativeCatalogRelease) {
        self.release = release
        ModelCatalogSnapshot.active.install(snapshot)
        use(snapshot.pricing)
    }

    /// Revalidate on every Models load; concurrent consumers share the same request.
    public func refresh(manual: Bool = false) async {
        if let refreshTask { await refreshTask.value; return }
        let task = Task { await revalidate(manual: manual) }
        refreshTask = task
        await task.value
        refreshTask = nil
    }

    private func revalidate(manual: Bool) async {
        if let desktop {
            do {
                if let next = try await desktop.updater.check(after: catalogVersion, current: release, manual: manual) {
                    let snapshot = try await ModelCatalogSnapshot.prepare(next.data)
                    try await desktop.updater.save(next, staging: true)
                    struct Activation: Decodable { let version: Int }
                    let accepted: Activation = try await desktop.agent.request("catalog.activate", params: ["version": next.version])
                    guard accepted.version == next.version else { throw URLError(.badServerResponse) }
                    adopt(snapshot, release: next)
                }
                error = nil
            } catch { self.error = "Could not refresh model catalog: \(error.localizedDescription)" }
            return
        }
        do {
            var request = URLRequest(url: URL(string: "https://getfritz.app/supported-models.json")!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            if let etag = cache?.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
            else if let modified = cache?.lastModified { request.setValue(modified, forHTTPHeaderField: "If-Modified-Since") }
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if response.statusCode == 304, cache != nil { error = nil; return }
            guard response.statusCode == 200 else { throw URLError(.badServerResponse) }
            let catalog = try Self.decode(data)
            guard catalog.catalog_version >= catalogVersion else { return }
            let next = Cache(catalog: data, etag: response.value(forHTTPHeaderField: "ETag"), lastModified: response.value(forHTTPHeaderField: "Last-Modified"))
            if let cacheURL {
                try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(next).write(to: cacheURL, options: .atomic)
            }
            cache = next
            use(catalog)
            error = nil
        } catch { self.error = "Could not refresh pricing catalog: \(error.localizedDescription)" }
    }

    public func summary(usage: ChatUsage, provider: AIProviderKind, modelID: String, modelName: String, speed: ChatSpeed = .standard) -> ChatResponseUsageSummary {
        let calls = usage.calls.filter { !$0.localDecision }
        var cost: Double?
        var source: String?
        if !calls.isEmpty, calls.allSatisfy({ $0.providerCostUSD.map { $0.isFinite && $0 >= 0 } == true }) {
            cost = calls.reduce(0) { $0 + $1.providerCostUSD! }; source = "provider"
        } else if calls.contains(where: { $0.routedModel != nil }) {
            let costs = calls.compactMap { call -> Double? in
                if let cost = call.providerCostUSD, cost.isFinite, cost >= 0 { return cost }
                let kind = call.routedModel?.provider ?? provider
                let id = call.routedModel?.modelID ?? modelID
                if kind == .fritz || kind == .ollama { return 0 }
                guard call.hasPricingTokens, call.routedModel != nil || speed == .standard else { return nil }
                if let decision = decisionModels[kind.id], decision.information["id"] == .string(id) {
                    return decision.cost?.breakdown(call)?.totalUSD
                }
                return pricing(provider: kind, modelID: id)?.breakdown(call)?.totalUSD
            }
            if costs.count == calls.count { cost = costs.reduce(0, +); source = "mixed" }
        } else if provider == .fritz || provider == .ollama {
            cost = 0; source = "local"
        } else if speed == .standard, !calls.isEmpty, calls.allSatisfy(\.hasPricingTokens),
                  let pricing = pricing(provider: provider, modelID: modelID) {
            let costs = calls.compactMap { pricing.breakdown($0)?.totalUSD }
            if costs.count == calls.count { cost = costs.reduce(0, +); source = "rel.me" }
        }
        return ChatResponseUsageSummary(usage: usage, modelName: modelName, costUSD: cost, costSource: source)
    }

    private func use(_ catalog: Catalog) {
        catalogVersion = catalog.catalog_version
        providers = catalog.model_info.providers
        decisionModels = catalog.remote_decision ?? [:]
    }

    private static func decode(_ data: Data) throws -> Catalog {
        try validate(JSONDecoder().decode(Catalog.self, from: data))
    }

    nonisolated static func validate(_ catalog: Catalog) throws -> Catalog {
        guard catalog.schema_version == 1, catalog.catalog_version > 0,
              catalog.model_info.currency == "USD", catalog.model_info.unit == "per_million_tokens",
              !catalog.model_info.providers.isEmpty,
              catalog.model_info.providers.values.contains(where: { !$0.models.isEmpty }) else { throw URLError(.cannotParseResponse) }
        return catalog
    }

    public func pricing(provider kind: AIProviderKind, modelID: String) -> Cost? {
        model(provider: kind, modelID: modelID)?.cost
    }

    private static let hiddenStatuses: Set<String> = ["deprecated", "discontinued", "retired", "unavailable"]

    /// Browsable choices, not proof that a connection can serve a model.
    public var chatModels: [ChatModelOption] {
        let presets = Dictionary(uniqueKeysWithValues: AIProviderPreset.allCases.map { ($0.id, $0) })
        return providers.keys.sorted().flatMap { providerID -> [ChatModelOption] in
            guard let preset = presets[providerID], preset.category == .llm,
                  let models = providers[providerID]?.models else { return [] }
            return models.keys.sorted().compactMap { id in
                guard let info = models[id]?.information, info["catalog_only"] != .bool(true),
                      info["unlisted"] != .bool(true), info["available"] != .bool(false),
                      info["access"] != .string("restricted"),
                      case let .object(modalities) = info["modalities"],
                      case let .array(input) = modalities["input"], input.contains(.string("text")),
                      case let .array(output) = modalities["output"], output.contains(.string("text")),
                      case let .object(limit) = info["limit"],
                      let window = Self.tokens(limit["context"]) else { return nil }
                if case let .string(status) = info["status"], Self.hiddenStatuses.contains(status) { return nil }
                let name: String
                if case let .string(value) = info["name"] { name = value } else { name = id }
                let context = ModelContext(windowTokens: window, inputTokens: Self.tokens(limit["input"]),
                                           outputTokens: Self.tokens(limit["output"]), source: .catalog)
                let option = ChatModelOption(id: "catalog:\(providerID):\(id)", displayName: name,
                                             provider: preset.provider, modelID: id, baseURL: preset.baseURL, context: context)
                return option.status == .retired || option.status == .deprecated ? nil : option
            }
        }
    }

    private static func tokens(_ value: ModelCatalogValue?) -> UInt32? {
        guard case let .number(value) = value, value > 0 else { return nil }
        return UInt32(exactly: value)
    }

    public func huggingFaceWeightsURL(for model: ChatModelOption) -> URL? {
        guard case let .string(raw) = providers[model.displayProvider.id]?.models[model.modelID]?.information["weights_url"],
              let url = URL(string: raw), url.scheme == "https", url.host == "huggingface.co" else { return nil }
        return url
    }

    /// ISO calendar date at the precision supplied by the catalog.
    public func releaseDate(provider: AIProviderPreset, modelID: String) -> String? {
        let decision = decisionModels[provider.id]
        let model = providers[provider.id]?.models[modelID]
            ?? (decision?.information["id"] == .string(modelID) ? decision : nil)
        guard case let .string(date) = model?.information["release_date"],
              date.wholeMatch(of: /[0-9]{4}(?:-(?:0[1-9]|1[0-2])(?:-(?:0[1-9]|[12][0-9]|3[01]))?)?/) != nil
        else { return nil }
        return date
    }

    /// Information enriches discovered models; its presence never establishes API availability.
    public func metadata(provider: AIProviderKind, modelID: String) -> [String: ModelCatalogValue]? {
        model(provider: provider, modelID: modelID)?.information
    }

    private func model(provider kind: AIProviderKind, modelID: String) -> Model? {
        let provider: String
        switch kind {
        case .openAI: provider = "openai"
        case .anthropic: provider = "anthropic"
        case .gemini: provider = "gemini"
        case .openRouter: provider = "openrouter"
        default: return nil // Custom endpoints must not inherit another provider's prices.
        }
        return providers[provider]?.models[modelID]
    }
}
