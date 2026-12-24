import SwiftUI
import XCTest
@testable import FitzRoy

@MainActor final class ChatWindowTests: XCTestCase {
    func testProjectAndChatStayVisibleAtMinimumWidth() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "example.sqlite")
        let db = try ChatDatabase(url: url)
        let firstProject = try XCTUnwrap(db.history().project)
        try db.createProject("Weekend plans")
        let draft = try XCTUnwrap(db.history().chat)
        try db.saveDraft("Draft for Saturday", chat: draft.id)
        try db.newChat(in: try XCTUnwrap(db.history().project?.id))
        let chat = try XCTUnwrap(db.history().chat)
        try db.begin("What should I take on a short hike?", chat: chat.id)
        let turn = try XCTUnwrap(db.history().turns.first)
        try db.finish(turn.id, response: "Pack **water**, a snack, a map and an extra layer. Check the forecast before leaving.",
                      outcome: .complete, error: nil)
        try db.selectProject(firstProject.id)
        let workspace = try Workspace(database: url, modelsDirectory: root, runtime: NativeRuntime())
        let host = NSHostingView(rootView: ChatWindow(workspace: workspace, edit: .constant(nil),
                                                      modelsPresented: .constant(false)))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 940, height: 700),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderBack(nil)
        defer { window.close() }
        try await capture(host, name: "empty")
        let split = try XCTUnwrap(findSplit(in: host))
        let sidebar = try XCTUnwrap(split.arrangedSubviews.first)
        let detail = try XCTUnwrap(split.arrangedSubviews.last)
        workspace.selectProject(try XCTUnwrap(workspace.history.projects.last?.id))
        let model = try XCTUnwrap(workspace.models.max(by: { $0.name.count < $1.name.count }))
        try TinyModel.write(to: root.appending(path: model.file))
        workspace.refreshModels()
        workspace.selectModel(model.id)
        window.appearance = NSAppearance(named: .darkAqua)
        split.setPosition(316, ofDividerAt: 0)
        for width: CGFloat in [940, 560] {
            window.setContentSize(NSSize(width: width, height: width == 560 ? 440 : 700))
            try await capture(host, name: "chat-\(Int(width))")
            let left = sidebar.convert(sidebar.bounds, to: host)
            let right = detail.convert(detail.bounds, to: host)
            XCTAssertGreaterThan(left.width, 0)
            XCTAssertGreaterThanOrEqual(left.minX, 0)
            XCTAssertLessThanOrEqual(right.maxX, width)
            XCTAssertGreaterThanOrEqual(min(width, right.maxX) - max(left.maxX, right.minX), 320)
        }
        let picker = NSHostingView(rootView: ModelPicker(workspace: workspace))
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = picker
        window.setContentSize(NSSize(width: 490, height: 520))
        try await capture(picker, name: "models")
        XCTAssertLessThanOrEqual(picker.fittingSize.width, 490)
        await workspace.shutdown()
    }

    private func findSplit(in view: NSView) -> NSSplitView? {
        if let split = view as? NSSplitView { return split }
        for child in view.subviews {
            if let split = findSplit(in: child) { return split }
        }
        return nil
    }

    /// Render only this offscreen fixture, never the desktop or the host app's own window.
    private func capture(_ view: NSView, name: String) async throws {
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(160))
        view.layoutSubtreeIfNeeded()
        guard let path = ProcessInfo.processInfo.environment["FITZ_ROY_SNAPSHOTS"] else { return }
        let directory = URL(filePath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
        try png.write(to: directory.appending(path: "\(name).png"))
    }
}
