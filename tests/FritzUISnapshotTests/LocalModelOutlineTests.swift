import AppKit
@testable import FritzChatUI
import SwiftUI
import XCTest

@MainActor final class LocalModelOutlineTests: XCTestCase {
    @MainActor @Observable final class Catalog {
        var selection: String?
        var rows: [LocalModelRow]
        var detailHeight: CGFloat = 92
        var lastSetup: UUID?

        init(count: Int) {
            rows = (1...count).map { Self.row($0) }
        }

        static func row(_ number: Int, downloaded: UInt64? = nil) -> LocalModelRow {
            LocalModelRow(id: "\(number)", name: "Model \(number)", help: "", descriptor: nil,
                          status: nil, isRunning: false, installed: false,
                          download: downloaded.map { .downloading(downloaded: $0, total: 100) })
        }
    }

    private struct Setup: View {
        let id: String
        let height: CGFloat
        let catalog: Catalog
        @State private var session = UUID()

        var body: some View {
            Text("Setup for \(id)")
                .frame(height: height)
                .onChange(of: height, initial: true) { catalog.lastSetup = session }
        }
    }

    private struct Fixture: View {
        @Bindable var catalog: Catalog

        var body: some View {
            let height = catalog.detailHeight
            LocalModelsCatalog(rows: catalog.rows, selection: $catalog.selection, importModel: {}) { id in
                Setup(id: id, height: height, catalog: catalog)
            }
        }
    }

    private func withCatalog(count: Int, layout: LocalModelLayout = .list,
                             perform: @MainActor (Catalog, NSOutlineView, UserDefaults) async throws -> Void) async throws {
        _ = NSApplication.shared
        let suite = "LocalModelOutlineTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(layout.rawValue, forKey: "localModels.layout")
        defaults.set(try JSONEncoder().encode([LocalModelSort(column: .name)]), forKey: "localModels.sortOrder")
        let catalog = Catalog(count: count)
        let window = NSWindow(contentRect: .init(x: -10_000, y: -10_000, width: 860, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        let host = NSHostingView(rootView: Fixture(catalog: catalog).defaultAppStorage(defaults))
        window.contentView = host
        defer {
            window.contentView = nil
            window.close()
        }
        window.orderBack(nil)
        func findOutline(in view: NSView) -> NSOutlineView? {
            if let outline = view as? NSOutlineView { return outline }
            for child in view.subviews {
                if let outline = findOutline(in: child) { return outline }
            }
            return nil
        }
        let expected = count + (layout == .families ? 1 : 0)
        try await wait(in: host) { findOutline(in: host)?.numberOfRows == expected }
        try await perform(catalog, XCTUnwrap(findOutline(in: host)), defaults)
    }

    private func wait(in view: NSView, file: StaticString = #filePath, line: UInt = #line,
                      until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        repeat {
            view.window?.layoutIfNeeded()
            view.layoutSubtreeIfNeeded()
            if condition() { return }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        let outline = view as? NSOutlineView
        let state = outline.map { "Rows \($0.numberOfRows), selection \($0.selectedRow), bounds \($0.visibleRect)" }
        XCTAssertTrue(condition(), state ?? "Catalog did not finish loading", file: file, line: line)
    }

    func testDisclosureAndSelectionShareOneDetailAndSkipHeadings() async throws {
        try await withCatalog(count: 3, layout: .families) { catalog, outline, _ in
            let heading = try XCTUnwrap(outline.item(atRow: 0))
            let first = try XCTUnwrap(outline.item(atRow: 1))
            let second = try XCTUnwrap(outline.item(atRow: 2))
            XCTAssertEqual(outline.delegate?.outlineView?(outline, shouldSelectItem: heading), false)
            XCTAssertTrue(outline.frameOfOutlineCell(atRow: 0).isEmpty)
            XCTAssertFalse(outline.frameOfOutlineCell(atRow: 1).isEmpty)
            XCTAssertGreaterThan(outline.frameOfCell(atColumn: 0, row: 1).width, 700)

            outline.expandItem(first)
            try await self.wait(in: outline) { catalog.selection == "1" && outline.selectedRow == 1 }
            let detail = try XCTUnwrap(outline.item(atRow: 2))
            XCTAssertEqual(outline.delegate?.outlineView?(outline, shouldSelectItem: detail), false)
            XCTAssertEqual(outline.level(forItem: detail), outline.level(forItem: first) + 1)

            let down = String(try XCTUnwrap(UnicodeScalar(NSDownArrowFunctionKey)))
            let window = try XCTUnwrap(outline.window)
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: [.numericPad, .function], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: down, charactersIgnoringModifiers: down, isARepeat: false, keyCode: 125))
            outline.keyDown(with: event)
            try await self.wait(in: outline) { catalog.selection == "2" && outline.isItemExpanded(second) }
            XCTAssertFalse(outline.isItemExpanded(first))
            XCTAssertTrue(outline.isItemExpanded(heading))
            XCTAssertEqual(outline.selectedRow, 2)
            XCTAssertEqual(outline.numberOfRows, 5)

            outline.collapseItem(second)
            try await self.wait(in: outline) { catalog.selection == nil && outline.selectedRow == -1 }
            XCTAssertEqual(outline.numberOfRows, 4)
        }
    }

    func testSelectionRevealsOffscreenDetailsAndSurvivesRegrouping() async throws {
        try await withCatalog(count: 40) { catalog, outline, defaults in
            catalog.selection = "40"
            try await self.wait(in: outline) {
                guard outline.selectedRow == 39, outline.numberOfRows == 41 else { return false }
                let detail = outline.rect(ofRow: 40)
                return detail.height >= catalog.detailHeight && outline.visibleRect.maxY >= detail.maxY
            }
            defaults.set(LocalModelLayout.families.rawValue, forKey: "localModels.layout")
            try await self.wait(in: outline) { outline.numberOfRows == 42 && outline.selectedRow == 40 }
            XCTAssertEqual(catalog.selection, "40")
            XCTAssertTrue(outline.isItemExpanded(outline.item(atRow: 40)))
            outline.cancelOperation(nil)
            try await self.wait(in: outline) { catalog.selection == nil && outline.numberOfRows == 41 }
        }
    }

    func testLiveUpdatesResizeTheSameDetailAndRemovingTheModelClearsSelection() async throws {
        try await withCatalog(count: 3) { catalog, outline, _ in
            catalog.selection = "1"
            try await self.wait(in: outline) {
                catalog.lastSetup != nil && outline.numberOfRows == 4 && outline.rect(ofRow: 1).height >= catalog.detailHeight
            }
            let session = try XCTUnwrap(catalog.lastSetup)
            catalog.lastSetup = nil
            catalog.rows[0] = Catalog.row(1, downloaded: 42)
            catalog.detailHeight = 160
            try await self.wait(in: outline) { catalog.lastSetup != nil && outline.rect(ofRow: 1).height >= 160 }
            XCTAssertEqual(catalog.lastSetup, session)
            XCTAssertEqual(catalog.selection, "1")

            catalog.rows.removeFirst()
            try await self.wait(in: outline) { outline.numberOfRows == 2 && catalog.selection == nil }
            XCTAssertEqual(outline.selectedRow, -1)
            catalog.rows.removeAll()
            try await self.wait(in: outline) { outline.numberOfRows == 0 }
            XCTAssertFalse(outline.usesAlternatingRowBackgroundColors)
        }
    }
}
