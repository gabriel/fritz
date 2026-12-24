import XCTest
@testable import FitzRoy

@MainActor final class WorkspaceTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    private func open(_ directory: URL) throws -> Workspace {
        try Workspace(database: directory.appending(path: "chat.sqlite"), modelsDirectory: directory,
                      runtime: NativeRuntime())
    }

    private func waitForReply(_ workspace: Workspace) async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while workspace.reply != nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(workspace.reply)
        XCTAssertNil(workspace.storageError)
    }

    func testNativeTurnStaysWithItsChatAcrossProjectSwitchAndRelaunch() async throws {
        let root = try directory()
        let model = root.appending(path: "tiny chat.gguf")
        try TinyModel.write(to: model)
        let workspace = try open(root)
        let firstProject = try XCTUnwrap(workspace.history.project)
        let original = try XCTUnwrap(workspace.history.chat)
        workspace.editDraft("Hello", chat: original.id)
        XCTAssertFalse(workspace.canSend)
        workspace.selectModel(model.path)
        workspace.send()
        XCTAssertNotNil(workspace.reply)
        workspace.newChat()
        let next = try XCTUnwrap(workspace.history.chat)
        XCTAssertEqual(next.model, model.path)
        workspace.editDraft("Independent draft", chat: next.id)
        workspace.createProject("Notes")
        let notes = try XCTUnwrap(workspace.history.chat)
        XCTAssertNil(notes.model)
        workspace.editDraft("Notes draft", chat: notes.id)
        try await waitForReply(workspace)
        XCTAssertTrue(workspace.history.turns.isEmpty)
        XCTAssertEqual(workspace.history.draft, "Notes draft")
        await workspace.shutdown()

        let reopened = try open(root)
        XCTAssertEqual(reopened.history.chat?.id, notes.id)
        XCTAssertEqual(reopened.history.draft, "Notes draft")
        reopened.selectProject(firstProject.id)
        XCTAssertEqual(reopened.history.chat?.id, next.id)
        XCTAssertEqual(reopened.history.chat?.title, "Independent draft")
        XCTAssertEqual(reopened.history.chat?.model, model.path)
        XCTAssertEqual(reopened.history.draft, "Independent draft")
        reopened.selectChat(original.id)
        XCTAssertEqual(reopened.history.turns.map(\.response), ["OK"], reopened.currentError ?? "")
        reopened.editDraft("What else?", chat: original.id)
        reopened.send()
        try await waitForReply(reopened)
        XCTAssertEqual(reopened.history.turns.map(\.response), ["OK", "Again"], reopened.currentError ?? "")
        reopened.selectChat(next.id)
        reopened.send()
        try await waitForReply(reopened)
        XCTAssertEqual(reopened.history.turns.map(\.response), ["OK"], "The resident model must not carry history between chats.")
        reopened.deleteChat(next.id)
        XCTAssertEqual(reopened.history.chat?.id, original.id)
        XCTAssertEqual(reopened.history.turns.count, 2)
        reopened.deleteProject(firstProject.id)
        XCTAssertEqual(reopened.history.chat?.id, notes.id)
        XCTAssertEqual(reopened.history.draft, "Notes draft")
        await reopened.shutdown()
    }

    func testFailedLoadsAndCancellationPreserveTheRightDraft() async throws {
        let root = try directory()
        let workspace = try open(root)
        let chat = try XCTUnwrap(workspace.history.chat)
        let model = root.appending(path: "absent.gguf")
        workspace.selectModel(model.path)
        workspace.editDraft("  Try this\n", chat: chat.id)
        workspace.send()
        try await waitForReply(workspace)
        XCTAssertNotNil(workspace.currentError)
        XCTAssertEqual(workspace.history.draft, "  Try this\n")
        XCTAssertTrue(workspace.history.turns.isEmpty)

        workspace.send()
        workspace.editDraft("New question", chat: chat.id)
        workspace.stop()
        try await waitForReply(workspace)
        XCTAssertEqual(workspace.history.turns.last?.outcome, .stopped)
        XCTAssertEqual(workspace.history.draft, "New question")
        workspace.send()
        await workspace.shutdown()
        let reopened = try open(root)
        XCTAssertEqual(reopened.history.draft, "New question")
        XCTAssertEqual(reopened.history.turns.map(\.prompt), ["Try this"])
    }

    func testOnlyLocalWeightsCanBeSelectedAndStreamed() async throws {
        let root = try directory()
        let runtime = try NativeRuntime()
        let workspace = try Workspace(database: root.appending(path: "state.sqlite"), modelsDirectory: root, runtime: runtime)
        let model = try XCTUnwrap(workspace.models.first)
        let path = root.appending(path: model.file)
        try TinyModel.write(to: path)
        workspace.refreshModels()
        workspace.selectModel(model.id)
        for invalid in ["http://127.0.0.1:11434", "ollama", "openai", "bosun", "/tmp/model.bin"] {
            workspace.selectModel(invalid)
            XCTAssertEqual(workspace.history.chat?.model, model.id)
        }

        let request = ModelRequest(operation: .chat, directory: root.path, model: path.path,
                                   messages: [Message(role: .user, content: "Hi")])
        var streamed = ""
        var complete: String?
        try await runtime.run(request) { event in
            if event.type == .delta { streamed += try XCTUnwrap(event.text) }
            if event.type == .complete { complete = event.text }
        }
        XCTAssertEqual(streamed, "OK")
        XCTAssertEqual(complete, streamed)
        await workspace.shutdown()
    }
}
