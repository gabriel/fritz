import Foundation
import Fritz
import XCTest
@testable import FritzApp

@MainActor final class DesktopIntegrationsTests: XCTestCase {
    func testMessagesDraftRequiresCurrentAccessAndApprovalForOneRecipient() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let agent = AgentClient(executableURL: nil)
        let settings = DesktopIntegrations(database: AppDatabase(directory: root), agent: agent)
        let initial = await settings.scope()
        XCTAssertFalse(initial.tools.contains(.draftMessage))
        await settings.set(.messages, enabled: true)

        let restored = DesktopIntegrations(database: AppDatabase(directory: root), agent: agent)
        let scope = await restored.scope()
        let tool = try XCTUnwrap(DesktopIntegrations.Tool(rawValue: "draft_message"))
        let invalid = await restored.execute(tool, details: #"{"to":"a@example.com,b@example.com","text":"Hello"}"#,
                                             scope: scope) { _ in
            XCTFail("A recipient list must be rejected before review.")
            return false
        }
        XCTAssertNotNil(invalid["error"])

        var reviews: [IntegrationApproval] = []
        let declined = await restored.execute(tool, details: #"{"to":"+12025550123","text":"Pizza & tea?\n🍕"}"#,
                                              scope: scope) { approval in
            reviews.append(approval)
            return false
        }
        XCTAssertNotNil(declined["error"])
        XCTAssertEqual(reviews.first?.destination, "+12025550123")
        XCTAssertEqual(reviews.first?.content, "Pizza & tea?\n🍕")

        let stale = await restored.execute(tool, details: #"{"to":"a@example.com","text":"Hello"}"#,
                                           scope: scope) { approval in
            reviews.append(approval)
            await restored.set(.messages, enabled: false)
            await restored.set(.messages, enabled: true)
            return true
        }
        XCTAssertEqual(reviews.map(\.destination), ["+12025550123", "a@example.com"])
        XCTAssertEqual(stale["error"] as? String, "Integration access changed. Start a new turn.")
    }
}
