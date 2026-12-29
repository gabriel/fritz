import Foundation
import ModelCatalog
import Observation
import SQLite3
import Synchronization
import XCTest
import Fritz
@testable import FritzModelCore

@MainActor
final class RemoteModelCatalogTests: XCTestCase {
    func testOfflineInventoryMatchesSQLiteDownloads() throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let path = try PinnedCatalog.databaseURL().path
        XCTAssertEqual(sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        func ids(_ sql: String) throws -> [String] {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &statement, nil), SQLITE_OK)
            var result: [String] = []
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                result.append(String(cString: try XCTUnwrap(sqlite3_column_text(statement, 0))))
                status = sqlite3_step(statement)
            }
            XCTAssertEqual(status, SQLITE_DONE)
            return result.sorted()
        }
        let snapshot = ModelCatalogSnapshot.bundled.native
        let chat = try ids("SELECT id FROM local_models WHERE task='chat' AND status IS NOT 'unavailable'")
        let decisions = try ids("SELECT id FROM local_models WHERE task='decision'")
        XCTAssertEqual(snapshot.chat.map(\.id).sorted(), chat)
        XCTAssertEqual(snapshot.decisions.map(\.id).sorted(), decisions)
    }

    func testDesktopRejectsUnsignedCacheWithoutLosingOfflineModels() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(contentsOf: PinnedCatalog.databaseURL()).write(to: directory.appendingPathComponent("model-catalog-v2.signed"))
        let desktop = RemoteModelCatalog(workspace: directory, agent: AgentClient(executableURL: nil))
        XCTAssertNotNil(desktop.error)
        XCTAssertEqual(desktop.catalogVersion, ModelCatalogSnapshot.bundled.pricing.version)
        XCTAssertFalse(desktop.chatModels.isEmpty)
        XCTAssertFalse(NativeModelDescriptor.catalog.isEmpty)
    }

    func testCatalogChangeIsObservedOnlyAfterCompleteTypedValidation() async throws {
        let initial = ModelCatalogSnapshot.bundled
        let active = ActiveModelCatalog(initial)
        let changed = Mutex(false)
        withObservationTracking {
            _ = active.snapshot.native.chat
        } onChange: {
            changed.withLock { $0 = true }
        }
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: PinnedCatalog.data()) as? [String: Any])
        root["catalog_version"] = initial.pricing.version + 1
        var inventory = try XCTUnwrap(root["local_chat"] as? [String: Any])
        var models = try XCTUnwrap(inventory["models"] as? [[String: Any]])
        var added = try XCTUnwrap(models.first { $0["status"] as? String != "unavailable" })
        added["id"] = "new-gguf"
        added["file"] = "new-gguf.gguf"
        added["description"] = "A new local model"
        models.append(added)
        // A score-only update must replace the comparison on an existing pin.
        let scored = try XCTUnwrap(initial.native.chat.first { $0.comparison.score != nil })
        let index = try XCTUnwrap(models.firstIndex { $0["id"] as? String == scored.id })
        var specs = try XCTUnwrap(models[index]["model_specs"] as? [String: Any])
        var score = try XCTUnwrap(specs["catalog_score"] as? [String: Any])
        score["points"] = 12.5
        specs["catalog_score"] = score
        models[index]["model_specs"] = specs
        inventory["models"] = models
        root["local_chat"] = inventory
        let data = try JSONSerialization.data(withJSONObject: root)
        let candidate = try JSONDecoder().decode(ModelCatalogSnapshot.self, from: data)
        XCTAssertFalse(changed.withLock { $0 })
        XCTAssertNil(active.snapshot.guidance["fritz"]?["new-gguf"])
        func currentScore() -> Double? {
            active.snapshot.native.chat.first { $0.id == scored.id }?.comparison.score?.points
        }
        XCTAssertEqual(currentScore(), scored.comparison.score?.points)
        active.install(candidate)
        XCTAssertEqual(currentScore(), 12.5)
        XCTAssertTrue(changed.withLock { $0 })
        XCTAssertEqual(active.snapshot.native.chat.last?.id, "new-gguf")
        XCTAssertEqual(active.snapshot.guidance["fritz"]?["new-gguf"]?.description, "A new local model")
        active.install(initial)
        XCTAssertEqual(currentScore(), 12.5)
        XCTAssertEqual(active.snapshot.pricing.version, initial.pricing.version + 1)

        for key in ["remote_decision", "reviewed_openai", "model_info", "local_chat"] {
            var invalid = root
            invalid[key] = NSNull()
            let broken = try JSONSerialization.data(withJSONObject: invalid)
            XCTAssertThrowsError(try JSONDecoder().decode(ModelCatalogSnapshot.self, from: broken))
        }
        inventory["models"] = models + [added]
        root["local_chat"] = inventory
        let duplicate = try JSONSerialization.data(withJSONObject: root)
        XCTAssertThrowsError(try JSONDecoder().decode(ModelCatalogSnapshot.self, from: duplicate))
    }

    func testBrowsableModelsProvideGuidanceAndOnlySelectableDefaults() {
        let choices = RemoteModelCatalog().chatModels
        XCTAssertFalse(choices.isEmpty)
        for model in choices {
            let guidance = model.guidance
            XCTAssertFalse(guidance.description?.isEmpty ?? true, model.id)
            let efforts = model.capabilities.reasoningEfforts
            XCTAssertEqual(model.defaultReasoning.map(efforts.contains) ?? false, !efforts.isEmpty, model.id)
        }
        XCTAssertEqual(ModelGuidance.lookup(.adapter(.gemini), modelID: "gemini-3.5-flash-lite").defaultEffort, .minimal)
        XCTAssertEqual(ModelGuidance.lookup(.adapter(.anthropic), modelID: "claude-sonnet-5-5").defaultEffort, .high)
        XCTAssertEqual(ModelGuidance.lookup(.adapter(.openRouter), modelID: "z-ai/glm-5.3:free").defaultEffort, .max)
        XCTAssertEqual(ModelGuidance.lookup(.adapter(.ollama), modelID: "bonsai-2:9b").efforts, [.none, .on])
        XCTAssertEqual(ModelGuidance.lookup(.adapter(.ollama), modelID: "bonsai-2:27b").defaultEffort, .xhigh)
        XCTAssertTrue(ModelGuidance.lookup(.adapter(.ollama), modelID: "bonsai-2:custom").efforts.isEmpty)
        XCTAssertTrue(ModelGuidance.lookup(.adapter(.openAICompatible), modelID: "claude-sonnet-5-5").efforts.isEmpty)
    }

    func testBedrockProfilesBrowseWithPublicWeights() throws {
        let catalog = RemoteModelCatalog()
        let profiles = catalog.chatModels.filter { $0.modelID.hasSuffix(".amazon.ergo-1.0") }
        XCTAssertEqual(profiles.map(\.modelID), ["global.amazon.ergo-1.0", "us.amazon.ergo-1.0"])
        for profile in profiles {
            XCTAssertEqual(profile.displayProvider, .amazonBedrockRuntime)
            XCTAssertEqual(profile.displayProvider.name, "Amazon Bedrock")
            XCTAssertNil(profile.connectionID)
            XCTAssertEqual(catalog.huggingFaceWeightsURL(for: profile)?.absoluteString, "https://huggingface.co/Amazon-FMR/Ergo")
        }
    }

    func testHiddenModelsKeepMetadataForExistingSessions() {
        let catalog = RemoteModelCatalog()
        let choices = catalog.chatModels
        for id in ["gpt-4o", "gpt-5-chat-latest", "gpt-5.3-codex-spark"] {
            XCTAssertNotNil(catalog.metadata(provider: .openAI, modelID: id))
            XCTAssertFalse(choices.contains { $0.provider == .openAI && $0.modelID == id }, id)
        }
        XCTAssertTrue(choices.contains { $0.provider == .openAI && $0.modelID == "gpt-6.3-astra" })
    }

    func testBrowsableCatalogIncludesTextChatWithoutClaimingAConfiguredConnection() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel(); PricingURLProtocol.handler = nil }
        let payload = Data(#"{"schema_version":1,"catalog_version":1000000,"model_info":{"currency":"USD","unit":"per_million_tokens","providers":{"anthropic":{"models":{"chat-fixture":{"name":"Catalog Chat","modalities":{"input":["text"],"output":["text"]},"limit":{"context":64}},"embedding-fixture":{"modalities":{"input":["text"],"output":["embedding"]},"limit":{"context":64}},"live-fixture":{"catalog_only":true,"modalities":{"input":["text","audio"],"output":["text","audio"]},"limit":{"context":128}},"image-fixture":{"modalities":{"input":["text"],"output":["text","image"]},"limit":{"context":0}}}}}}}"#.utf8)
        PricingURLProtocol.handler = { _ in (200, [:], payload) }
        let catalog = RemoteModelCatalog(session: session)
        await catalog.refresh()
        XCTAssertNil(catalog.error)
        XCTAssertEqual(catalog.chatModels.map(\.modelID), ["chat-fixture"])
        let model = try XCTUnwrap(catalog.chatModels.first)
        XCTAssertEqual(model.displayName, "Catalog Chat")
        XCTAssertNil(model.connectionID)
        XCTAssertEqual(model.source, .builtIn)
    }

    func testProviderCountersNormalizeCacheAndReasoningWithoutInventingPricingTokens() {
        let anthropic = ChatUsageCall(provider: .anthropic, rawUsage: ["input_tokens": 10, "output_tokens": 3, "cache_read_input_tokens": 4, "cache_creation_input_tokens": 2])
        XCTAssertEqual(anthropic.inputTokens, 16)
        XCTAssertEqual(anthropic.totalTokens, 19)
        XCTAssertEqual(anthropic.cachedInputTokens, 4)
        let gemini = ChatUsageCall(provider: .gemini, rawUsage: ["promptTokenCount": 10, "candidatesTokenCount": 3, "thoughtsTokenCount": 2, "totalTokenCount": 15])
        XCTAssertEqual(gemini.outputTokens, 5)
        XCTAssertEqual(gemini.totalTokens, 15)
        let openAI = ChatUsageCall(provider: .openAI, rawUsage: ["input_tokens": 10, "output_tokens": 3, "total_tokens": 13, "input_tokens_details": ["cached_tokens": 4]])
        XCTAssertEqual(openAI.inputTokens, 10)
        XCTAssertEqual(openAI.cachedInputTokens, 4)
        let totalOnly = ChatUsageCall(provider: .openAI, rawUsage: ["total_tokens": 42])
        XCTAssertTrue(totalOnly.reported)
        XCTAssertFalse(totalOnly.hasPricingTokens)
        let catalog = RemoteModelCatalog()
        XCTAssertNil(catalog.summary(usage: ChatUsage(calls: [totalOnly]), provider: .openAI, modelID: "gpt-6-luna", modelName: "Luna").costUSD)
        XCTAssertEqual(catalog.metadata(provider: .openAI, modelID: "gpt-6-luna")?["reasoning"], .bool(true))
    }

    private let payload = Data(#"{"schema_version":1,"catalog_version":1000000,"model_info":{"currency":"USD","unit":"per_million_tokens","providers":{"openai":{"models":{"fixture":{"cost":{"input":2,"output":10,"cache_read":0.2,"cache_write":2.5,"tiers":[{"input":4,"output":15,"cache_read":0.4,"cache_write":5,"tier":{"type":"context","size":272000}}]}}}}}}}"#.utf8)

    func testRevalidationPersistsPricesAndRetainsThemOnErrors() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory); PricingURLProtocol.handler = nil }
        let cacheURL = directory.appendingPathComponent("catalog.json")
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let body = payload
        PricingURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://getfritz.app/supported-models.json")
            XCTAssertNil(request.value(forHTTPHeaderField: "If-None-Match"))
            return (200, ["ETag": "\"one\""], body)
        }
        let catalog = RemoteModelCatalog(cacheURL: cacheURL, session: session)
        await catalog.refresh()
        XCTAssertNil(catalog.error)
        let routed = ChatUsageCall(provider: .openAI, rawUsage: ["input_tokens": 100_000, "output_tokens": 10_000],
                                   routedModelID: "fixture")
        let local = usage(input: 20, output: 10)
        let mixed = catalog.summary(usage: ChatUsage(calls: [local, routed]), provider: .fritz,
                                    modelID: "local", modelName: "Local")
        XCTAssertEqual(try XCTUnwrap(mixed.costUSD), 0.3, accuracy: 0.000001)
        let unknown = ChatUsageCall(provider: .openAICompatible, rawUsage: ["input_tokens": 1, "output_tokens": 2],
                                    routedModelID: "fixture")
        XCTAssertNil(summary(catalog, calls: [routed, unknown]).costUSD)
        let short = usage(input: 100_000, output: 10_000, cached: 25_000, writes: 5_000)
        XCTAssertEqual(try XCTUnwrap(summary(catalog, calls: [short]).costUSD), 0.2575, accuracy: 0.000001)

        let restored = RemoteModelCatalog(cacheURL: cacheURL, session: session)
        PricingURLProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), "\"one\"")
            return (304, [:], Data())
        }
        await restored.refresh()
        XCTAssertNil(restored.error)
        XCTAssertEqual(summary(restored, calls: [short]).costUSD, summary(catalog, calls: [short]).costUSD)
        let older = Data(String(decoding: body, as: UTF8.self)
            .replacingOccurrences(of: "1000000", with: "999999")
            .replacingOccurrences(of: "\"input\":2", with: "\"input\":1").utf8)
        PricingURLProtocol.handler = { _ in (200, ["ETag": "\"older\""], older) }
        await restored.refresh()
        XCTAssertEqual(summary(restored, calls: [short]).costUSD, summary(catalog, calls: [short]).costUSD)
        PricingURLProtocol.handler = { _ in (200, ["ETag": "\"bad\""], Data("{}".utf8)) }
        await restored.refresh()
        XCTAssertNotNil(restored.error)
        XCTAssertEqual(summary(restored, calls: [short]).costUSD, summary(catalog, calls: [short]).costUSD)
        PricingURLProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), "\"one\"")
            return (500, [:], Data())
        }
        await restored.refresh()
        XCTAssertNotNil(restored.error)

        let partial = usage(input: 10, output: 2, reported: false)
        XCTAssertNil(summary(restored, calls: [short, partial]).costUSD)
        XCTAssertNil(summary(restored, calls: [short], speed: .priority).costUSD)
        let long = usage(input: 300_000, output: 2_000)
        XCTAssertEqual(try XCTUnwrap(summary(restored, calls: [long]).costUSD), 1.23, accuracy: 0.000001)
        let boundary = usage(input: 272_000, output: 0)
        XCTAssertEqual(try XCTUnwrap(summary(restored, calls: [boundary]).costUSD), 0.544, accuracy: 0.000001)
        let shortCalls = [usage(input: 150_000, output: 1_000), usage(input: 150_000, output: 1_000)]
        XCTAssertEqual(try XCTUnwrap(summary(restored, calls: shortCalls).costUSD), 0.62, accuracy: 0.000001)
    }

    func testConcurrentLoadsShareOneRequestAndPublishedCatalogDecodes() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory); PricingURLProtocol.handler = nil }
        let body = try PinnedCatalog.data()
        let count = Mutex(0)
        PricingURLProtocol.handler = { _ in
            count.withLock { $0 += 1 }
            return (200, ["ETag": "\"published\""], body)
        }
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let catalog = RemoteModelCatalog(cacheURL: directory.appendingPathComponent("catalog.json"), session: session)
        async let first: Void = catalog.refresh()
        async let second: Void = catalog.refresh(manual: true)
        _ = await (first, second)
        XCTAssertFalse(catalog.isRefreshing)
        XCTAssertNil(catalog.error)
        XCTAssertEqual(count.withLock { $0 }, 1)
        XCTAssertEqual(catalog.releaseDate(provider: .adapter(.jev), modelID: "jev-latest"), "2026-09-15")
        XCTAssertNil(catalog.releaseDate(provider: .adapter(.jev), modelID: "unlisted"))
        let call = usage(input: 100, output: 20)
        let result = catalog.summary(usage: ChatUsage(calls: [call]), provider: .openAI, modelID: "gpt-6-luna", modelName: "Luna")
        XCTAssertEqual(try XCTUnwrap(result.costUSD), 0.00002, accuracy: 0.00000001)
        XCTAssertEqual(result.costSource, "rel.me")
    }

    func testOnlyCompleteProviderCostsOverridePricingAndSummaryRestores() throws {
        let catalog = RemoteModelCatalog(cacheURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let reported = usage(input: 100, output: 20, cost: 0.0123)
        let result = summary(catalog, calls: [reported])
        XCTAssertEqual(result.costSource, "provider")
        XCTAssertEqual(result.costUSD, 0.0123)
        XCTAssertNil(summary(catalog, calls: [reported, usage(input: 100, output: 20)]).costUSD)
        XCTAssertEqual(try JSONDecoder().decode(ChatResponseUsageSummary.self, from: JSONEncoder().encode(result)), result)

    }

    private func summary(_ catalog: RemoteModelCatalog, calls: [ChatUsageCall], speed: ChatSpeed = .standard) -> ChatResponseUsageSummary {
        catalog.summary(usage: ChatUsage(calls: calls), provider: .openAI, modelID: "fixture", modelName: "Fixture", speed: speed)
    }
    private func usage(input: UInt64, output: UInt64, cached: UInt64 = 0, writes: UInt64 = 0, reported: Bool = true, cost: Double? = nil) -> ChatUsageCall {
        ChatUsageCall(reported: reported, inputTokens: input, outputTokens: output, totalTokens: input + output, cachedInputTokens: cached, cacheCreationInputTokens: writes, providerCostUSD: cost)
    }
    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PricingURLProtocol.self]
        return URLSession(configuration: configuration)
    }
}

private final class PricingURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> (Int, [String: String], Data)
    private static let state = Mutex<Handler?>(nil)
    static var handler: Handler? {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw URLError(.unknown) }
            let (status, headers, body) = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
