import XCTest
import Fritz
@testable import FritzUI

final class NativeModelFiltersTests: XCTestCase {
    func testRunnableFilterIncludesModelsAtTheRecommendedRAM() throws {
        let catalog = NativeModelDescriptor.catalog
        let model = try XCTUnwrap(catalog.first { $0.memoryGB > 0 })
        let filter = NativeModelFilters(runnableOnly: true)

        let matchingHardware = LocalModelHardware(memoryGB: model.memoryGB, appleSilicon: true)
        let belowRecommendedRAM = LocalModelHardware(memoryGB: model.memoryGB - 1, appleSilicon: true)
        XCTAssertTrue(filter.models(in: catalog, hardware: matchingHardware).contains(model))
        XCTAssertFalse(filter.models(in: catalog, hardware: belowRecommendedRAM).contains(model))
    }

    func testRunnableFilterKeepsCPUDecisionModelsOnMacsWithoutMetal() {
        let catalog = NativeModelDescriptor.catalog + NativeModelDescriptor.decisionCatalog
        let hardware = LocalModelHardware(memoryGB: 64, appleSilicon: false, metalAvailable: false)
        let models = NativeModelFilters(runnableOnly: true).models(in: catalog, hardware: hardware)

        XCTAssertTrue(models.contains { $0.id == "laya-en" })
        XCTAssertFalse(models.contains { $0.id == "bosun-v3.1-0.6b-f16" })
        XCTAssertFalse(models.contains { $0.category == .llm })
    }
}
