import Foundation
import FritzChatCore
import Observation

/// The desktop app updates all catalog sections together. Standalone pricing
/// clients can still use the public, read-only prices without a native agent.
@MainActor @Observable
public final class RemoteModelCatalog {
    public private(set) var error: String?
    private var cache: Cache?
    public private(set) var index: RemoteModelIndex = .bundled
    public var catalogVersion: Int { index.version }
    private let cacheURL: URL?
    private let session: URLSession
    private var refreshTask: Task<Void, Never>?
    public var isRefreshing: Bool { refreshTask != nil }
    @ObservationIgnored private var desktop: (updater: NativeCatalogUpdates, agent: AgentClient)?
    @ObservationIgnored private var release: NativeCatalogRelease?

    public typealias Rates = RemoteModelIndex.Rates
    public typealias Cost = RemoteModelIndex.Cost

    private struct Cache: Codable { let catalog: Data; let etag: String?; let lastModified: String? }

    public init(cacheURL: URL? = nil, session: URLSession = .shared) {
        self.cacheURL = cacheURL
        self.session = session
        if let cacheURL, FileManager.default.fileExists(atPath: cacheURL.path) {
            do {
                let saved = try JSONDecoder().decode(Cache.self, from: Data(contentsOf: cacheURL))
                let catalog: RemoteModelIndex
                do {
                    catalog = try JSONDecoder().decode(RemoteModelIndex.self, from: saved.catalog)
                } catch DecodingError.typeMismatch(_, let context)
                    where context.codingPath.last?.stringValue == "catalog_version" {
                    return
                }
                if catalog.version >= catalogVersion {
                    index = catalog
                    cache = saved
                }
            }
            catch { self.error = "Could not read pricing catalog: \(error.localizedDescription)" }
        }
    }

    public convenience init(workspace: URL, agent: AgentClient) {
        self.init()
        let url = workspace.appendingPathComponent("model-catalog-v2.signed")
        let updater = NativeCatalogUpdates(app: .fritz, cacheURL: url)
        desktop = (updater, agent)
        do {
            if let cached = try updater.cached(after: catalogVersion) {
                let snapshot = try VerifiedModelCatalog(cached)
                adopt(snapshot, release: cached)
            }
        } catch { self.error = "Could not read saved model catalog: \(error.localizedDescription)" }
    }

    private func adopt(_ snapshot: VerifiedModelCatalog, release: NativeCatalogRelease) {
        self.release = release
        index = snapshot.install()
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
                    let snapshot = try await VerifiedModelCatalog.prepare(next)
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
            let catalog = try JSONDecoder().decode(RemoteModelIndex.self, from: data)
            guard catalog.version >= catalogVersion else { return }
            let next = Cache(catalog: data, etag: response.value(forHTTPHeaderField: "ETag"), lastModified: response.value(forHTTPHeaderField: "Last-Modified"))
            if let cacheURL {
                try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(next).write(to: cacheURL, options: .atomic)
            }
            cache = next
            index = catalog
            error = nil
        } catch { self.error = "Could not refresh pricing catalog: \(error.localizedDescription)" }
    }

    public func summary(usage: ChatUsage, provider: AIProviderKind, modelID: String, modelName: String, speed: ChatSpeed = .standard) -> ChatResponseUsageSummary {
        index.summary(usage: usage, provider: provider, modelID: modelID, modelName: modelName, speed: speed)
    }

    public func pricing(provider kind: AIProviderKind, modelID: String) -> Cost? {
        index.pricing(provider: kind, modelID: modelID)
    }

    public var chatModels: [ChatModelOption] { index.chatModels }

    public func huggingFaceWeightsURL(for model: ChatModelOption) -> URL? {
        index.huggingFaceWeightsURL(for: model)
    }

    public func releaseDate(provider: AIProviderPreset, modelID: String) -> String? {
        index.releaseDate(provider: provider, modelID: modelID)
    }

    public func metadata(provider: AIProviderKind, modelID: String) -> [String: ModelCatalogValue]? {
        index.metadata(provider: provider, modelID: modelID)
    }
}
