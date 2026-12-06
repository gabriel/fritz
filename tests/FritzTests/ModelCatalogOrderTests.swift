import Fritz
import XCTest

final class ModelCatalogOrderTests: XCTestCase {
    func testCatalogDisplayPrioritizesCurrentChatModelsAndKeepsEveryEntry() {
        let ids = ["babbage-002", "gpt-4.1", "gpt-5", "gpt-5.6-sol", "chatgpt-image-latest",
                   "gpt-6-sol", "gpt-6.1-sol", "text-embedding-3-large"]
        let models = ids.map { DiscoveredAIModel(id: $0, displayName: $0) }
        let ordered = DiscoveredAIModel.preferredOrder(models, provider: .openAI).map(\.id)
        XCTAssertEqual(Array(ordered.prefix(3)), ["gpt-6.1-sol", "gpt-6-sol", "gpt-5.6-sol"])
        XCTAssertEqual(ordered.count, ids.count)
        XCTAssertEqual(Set(ordered), Set(ids))
    }
}
