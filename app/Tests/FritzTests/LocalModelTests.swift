import XCTest
import Fritz
import FritzUpdates
import FritzUI
@testable import FritzApp

final class LocalModelTests: XCTestCase {
    func testBundledCatalogAndFritzProvider() throws {
        let catalog = NativeModelDescriptor.catalog
        XCTAssertFalse(catalog.isEmpty)
        XCTAssertEqual(Set(catalog.map(\.id)).count, catalog.count)
        XCTAssertTrue(catalog.contains { $0.id == "qwen2.5-1.5b-instruct-q4_k_m" })
        XCTAssertTrue(catalog.allSatisfy { $0.size > 0 && $0.memoryGB > 0 && $0.licenseURL.scheme == "https" })
        XCTAssertTrue(AIProviderCategory.local.contains(.adapter(.fritz)))
        XCTAssertFalse(AIProviderCategory.remote.contains(.adapter(.fritz)))
        XCTAssertFalse(AIProviderKind.fritz.requiresAPIKey)
        let connection = ProviderConnection(name: "Fritz", provider: .fritz, modelID: catalog[0].id)
        XCTAssertEqual(try connection.jsonObject()["provider"] as? String, "fritz")
        XCTAssertEqual(connection.providerDisplayName, "Fritz")
    }

}
