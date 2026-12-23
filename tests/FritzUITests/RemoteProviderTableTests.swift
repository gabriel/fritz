import Fritz
import XCTest
@testable import FritzUI

final class RemoteProviderTableTests: XCTestCase {
    func testSpeechSearchRespectsCapabilitiesAndModelType() {
        let provider = RemoteToolProvider(id: "voice", name: "Narrator", models: "Story",
                                          capabilities: ["Audio", "Text to Speech"], status: "Paused") {}
        XCTAssertTrue(provider.matches(" TTS  story ", category: nil, requiredCapabilities: ["Audio"]))
        XCTAssertTrue(provider.matches("text-to-speech", category: nil, requiredCapabilities: []))
        XCTAssertFalse(provider.matches("Narrator", category: nil, requiredCapabilities: ["Translation"]))
        XCTAssertFalse(provider.matches("", category: .llm, requiredCapabilities: []))
        XCTAssertFalse(provider.matches("", category: .decision, requiredCapabilities: []))
    }

    func testLatestReleaseSortKeepsRecentModelOrderAndUndatedProvidersLast() {
        let dates = ["older": "2025-12-12", "newest": "2026-03-01", "middle": "2026-02"]
        func row(_ provider: AIProviderKind, _ ids: [String]) -> ModelsCatalogView.RemoteProviderRow {
            let models = ids.map { ChatModelOption(id: $0, displayName: $0, provider: provider, modelID: $0) }
            return .init(preset: .adapter(provider), connection: nil, models: models, discoveryErrors: [:]) { dates[$0] }
        }

        let rows = [row(.ollama, ["unknown"]), row(.anthropic, ["middle"]),
                    row(.openAI, ["older", "newest", "unknown"])]
        let newestFirst = rows.sorted(using: ModelsCatalogView.RemoteProviderSort(column: .released, order: .reverse))
        XCTAssertEqual(newestFirst.map(\.latestRelease), ["2026-03-01", "2026-02", nil])
        XCTAssertEqual(newestFirst.first?.modelNames, "older, newest, unknown")
        let oldestFirst = rows.sorted(using: ModelsCatalogView.RemoteProviderSort(column: .released))
        XCTAssertEqual(oldestFirst.map(\.preset), [.adapter(.anthropic), .adapter(.openAI), .adapter(.ollama)])
    }
}
