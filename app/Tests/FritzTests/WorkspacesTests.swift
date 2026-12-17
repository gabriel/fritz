import Foundation
import XCTest
import Fritz
@testable import FritzApp

@MainActor final class WorkspacesTests: XCTestCase {
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func testOptInAndSwitchingPreserveDefaultAndIndependentProfiles() async throws {
        let root = try directory()
        let original = try Workspaces(root: root)
        XCTAssertFalse(original.enabled)
        XCTAssertEqual(original.all, [.primary])
        XCTAssertThrowsError(try original.create("Work"))
        XCTAssertEqual(original.current.directory(in: root), root)
        let first = WorkspaceStore(agent: AgentClient(), dataDirectory: root)
        XCTAssertTrue(first.database.isNew)
        await first.restoreConversation()
        first.selectedChat?.draft = "Private draft"
        try first.appSettings.setDefaultInstructions("Personal instructions")
        try first.database.set(["Contacts"], for: "desktopIntegrationAccess")
        await first.shutdown()

        try original.setEnabled(true)
        XCTAssertThrowsError(try original.create(" default "))
        XCTAssertThrowsError(try original.create("  "))
        XCTAssertThrowsError(try original.select(UUID()))
        try original.create(" Work ")
        XCTAssertEqual(original.current, .primary)
        XCTAssertTrue(original.switching)
        let second = try Workspaces(root: root)
        let profile = second.current
        XCTAssertEqual(profile.name, "Work")
        XCTAssertNotEqual(profile.keychainService, original.current.keychainService)
        XCTAssertTrue(profile.keychainService.hasPrefix("dev.fritz.provider-credentials."))
        XCTAssertLessThanOrEqual(profile.keychainService.count, 100)
        XCTAssertNotEqual(profile.preferencesSuite, original.current.preferencesSuite)
        XCTAssertNotEqual(profile.scopedService("browser"), original.current.scopedService("browser"))
        let environment = profile.environment(in: root)
        let directory = profile.directory(in: root)
        XCTAssertEqual(environment["FRITZ_DATA_DIR"], directory.path)
        XCTAssertEqual(environment["FRITZ_MODELS_DIR"], directory.appending(path: "Models").path)
        XCTAssertEqual(environment["FRITZ_KEYCHAIN_SERVICE"], profile.keychainService)
        let work = WorkspaceStore(agent: AgentClient(), dataDirectory: directory)
        await work.restoreConversation()
        XCTAssertNil(work.error)
        XCTAssertEqual(work.selectedChat?.draft, "")
        XCTAssertEqual(work.appSettings.defaultInstructions, AppSettings.builtInInstructions)
        XCTAssertNil(try work.database.setting("desktopIntegrationAccess", as: [String].self))
        work.selectedChat?.draft = "Work draft"
        await work.shutdown()
        try second.setEnabled(false)
        let disabled = try Workspaces(root: root)
        XCTAssertFalse(disabled.enabled)
        XCTAssertEqual(disabled.current, .primary)
        let personal = WorkspaceStore(agent: AgentClient(), dataDirectory: disabled.current.directory(in: root))
        XCTAssertFalse(personal.database.isNew)
        await personal.restoreConversation()
        XCTAssertEqual(personal.selectedChat?.draft, "Private draft")
        XCTAssertEqual(personal.appSettings.defaultInstructions, "Personal instructions")
        XCTAssertThrowsError(try disabled.select(profile.id))
        try disabled.setEnabled(true)
        XCTAssertThrowsError(try disabled.create("work"))
        try disabled.select(profile.id)
        let restored = try Workspaces(root: root)
        let reopened = WorkspaceStore(agent: AgentClient(), dataDirectory: restored.current.directory(in: root))
        await reopened.restoreConversation()
        XCTAssertEqual(reopened.selectedChat?.draft, "Work draft")
    }

    func testUnreadableIndexCannotOpenAnotherWorkspace() throws {
        let root = try directory()
        let manager = try Workspaces(root: root)
        try manager.setEnabled(true)
        let index = root.appending(path: "Workspaces/index.json")
        let bad = Data("broken".utf8)
        try bad.write(to: index)
        XCTAssertThrowsError(try Workspaces(root: root))
        XCTAssertEqual(try Data(contentsOf: index), bad)
    }
}
