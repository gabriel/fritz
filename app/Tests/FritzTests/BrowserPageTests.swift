import ApplicationServices
import Fritz
import WebKit
import XCTest
@testable import FritzApp

@MainActor
final class BrowserPageTests: XCTestCase {
    private func waitForPages(_ pages: [BrowserPage], title: String) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while pages.contains(where: { $0.state.title != title || $0.state.isLoading }) {
            guard ContinuousClock.now < deadline else { return XCTFail("WebKit fixtures did not load") }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    func testTabDetachesAndReopensInTheSameWindow() {
        let page = BrowserPage()
        defer { page.close() }
        let inspector = WebKitTabSurface(page: page)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = inspector
        XCTAssertTrue(page.view.window === window)
        window.contentView = nil
        XCTAssertNil(page.view.window)
        window.contentView = inspector
        XCTAssertTrue(page.view.window === window)
    }

    func testNativeReadExplainsMissingAccessibilityPermission() async throws {
        try XCTSkipIf(AXIsProcessTrusted(), "This case exercises an untrusted macOS process.")
        let page = BrowserPage()
        defer { page.close() }
        let url = try XCTUnwrap(URL(string: "https://reader.example/"))
        let view = try XCTUnwrap(page.view as? WKWebView)
        view.loadHTMLString("<title>Permission fixture</title><p>Private tab text</p>", baseURL: url)
        try await waitForPages([page], title: "Permission fixture")
        let result = await page.runTool(.read, origin: url, session: "", element: "", value: "")
        let error = try XCTUnwrap(result["error"] as? String)
        XCTAssertTrue(error.contains("Privacy & Security → Accessibility"), error)
        XCTAssertNil(result["nodes"])
    }

    func testNativeReadUsesReferencedTabWithScriptsDisabled() async throws {
        try XCTSkipUnless(AXIsProcessTrusted(), "Reading WebKit’s remote AX tree requires a trusted macOS process.")
        NSApplication.shared.finishLaunching()
        let first = BrowserPage()
        let second = BrowserPage()
        defer { first.close(); second.close() }
        let url = try XCTUnwrap(URL(string: "https://reader.example/product"))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = second.view
        for (page, marker, checked) in [(first, "Apricots", true), (second, "Peaches", false)] {
            let view = try XCTUnwrap(page.view as? WKWebView)
            view.loadHTMLString("""
                <meta http-equiv="Content-Security-Policy" content="script-src 'none'">
                <title>Produce</title><p>\(marker) available</p>
                <script>document.querySelector("p").textContent = "Fixture script executed";</script>
                <button disabled>Order</button><input type="checkbox" aria-label="Reserve" \(checked ? "checked" : "")>
                <input type="password" aria-label="PIN" value="private-fixture-value">
                <div contenteditable>private-editable-text</div>
                <iframe srcdoc="<p>private-frame-text</p>"></iframe>
                """, baseURL: url)
        }
        try await waitForPages([first, second], title: "Produce")
        let pages = ["first": first, "second": second]
        let scope = BrowserToolScope(prompt: "", tabs: pages.keys.map { .init(id: $0, title: "Produce", url: url) }) { pages[$0] }
        var captureIDs = Set<String>()
        for (tab, marker, other, checked) in [("first", "Apricots", "Peaches", true), ("second", "Peaches", "Apricots", false)] {
            let event = try JSONDecoder().decode(AgentEvent.self, from: JSONSerialization.data(withJSONObject: [
                "type": "host_tool_call", "id": "request", "name": "read_page", "details": "{\"tab\":\"\(tab)\"}"
            ]))
            let snapshot = await scope.execute(event)
            let id = try XCTUnwrap(snapshot["snapshot_id"] as? String)
            XCTAssertFalse(id.isEmpty)
            XCTAssertTrue(captureIDs.insert(id).inserted)
            func flatten(_ nodes: [[String: Any]]) -> [[String: Any]] {
                nodes.flatMap { [$0] + flatten($0["children"] as? [[String: Any]] ?? []) }
            }
            let nodes = flatten(try XCTUnwrap(snapshot["nodes"] as? [[String: Any]], String(describing: snapshot["error"])))
            XCTAssertTrue(nodes.contains { $0["text"] as? String == marker + " available" })
            func state(_ role: String, _ label: String, _ key: String) throws -> Bool {
                let control = try XCTUnwrap(nodes.first {
                    ($0["role"] as? [String: String])?["value"] == role && ($0["name"] as? [String: String])?["value"] == label
                })
                let fact = try XCTUnwrap((control["states"] as? [String: [String: Any]])?[key])
                XCTAssertEqual(fact["source"] as? String, "accessibility")
                return try XCTUnwrap(fact["value"] as? Bool)
            }
            XCTAssertEqual(try state("checkbox", "Reserve", "checked"), checked)
            XCTAssertTrue(try state("button", "Order", "disabled"))
            let json = String(decoding: try JSONSerialization.data(withJSONObject: snapshot), as: UTF8.self)
            for excluded in [other, "private-fixture-value", "private-frame-text", "private-editable-text"] { XCTAssertFalse(json.contains(excluded)) }
        }
        let denied = await first.runTool(.read, origin: URL(string: "https://elsewhere.example")!,
                                         session: "", element: "", value: "")
        XCTAssertNotNil(denied["error"])
    }

    func testInteractiveInspectionsInWebKit() async throws {
        let page = BrowserPage()
        defer { page.close() }
        let view = try XCTUnwrap(page.view as? WKWebView)
        view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        let url = try XCTUnwrap(URL(string: "https://browser-tools.example/"))
        view.loadHTMLString("<title>Browser tools</title><body></body>", baseURL: url)
        try await waitForPages([page], title: "Browser tools")
        let session = UUID().uuidString
        let suite = BrowserToolScenarios { action, element, value, cursor, reveal in
            await page.runTool(action, origin: url, session: session, element: element, value: value,
                               cursor: cursor, reveal: reveal)
        } evaluate: { script in
            let result = try await view.evaluateJavaScript(script)
            return try XCTUnwrap(result as? String)
        }
        try await suite.run()
    }

    func testActionRequiresTheOriginalDocumentAndTurnAndALiveGrant() async throws {
        let page = BrowserPage()
        defer { page.close() }
        let view = try XCTUnwrap(page.view as? WKWebView)
        view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        let url = try XCTUnwrap(URL(string: "https://browser-tools.example/"))
        let html = "<button onclick=\"document.body.dataset.hit = 'yes'\">Update</button>"
        view.loadHTMLString("<title>First</title>" + html, baseURL: url)
        try await waitForPages([page], title: "First")
        var open = true
        func makeScope() -> BrowserToolScope {
            BrowserToolScope(prompt: "", tabs: [.init(id: "tab", title: "First", url: url)]) { _ in open ? page : nil }
        }
        let scope = makeScope()
        func event(_ name: String, _ extra: [String: String] = [:]) throws -> AgentEvent {
            let details = try JSONEncoder().encode(extra.merging(["tab": "tab"]) { _, tab in tab })
            return try JSONDecoder().decode(AgentEvent.self, from: JSONSerialization.data(withJSONObject: [
                "type": "host_tool_call", "id": "request", "name": name, "details": String(decoding: details, as: UTF8.self)
            ]))
        }
        let inspect = try event("inspect_page")
        var readOnly = scope
        readOnly.observationOnly = true
        let denied = await readOnly.execute(inspect)
        XCTAssertNotNil(denied["error"])
        let wrongOrigin = await page.runTool(.inspect, origin: URL(string: "https://other.example/")!,
                                             session: "other", element: "", value: "")
        XCTAssertNotNil(wrongOrigin["error"])
        let tree = await scope.execute(inspect)
        let id = try XCTUnwrap((tree["nodes"] as? [[String: Any]])?.first?["ref"] as? String)
        let click = try event("click_element", ["element": id])
        let other = await makeScope().execute(click)
        XCTAssertNotNil(other["error"])
        let conflicting = try await scope.execute(event("inspect_page", ["reveal": id, "cursor": "other"]))
        XCTAssertNotNil(conflicting["error"])
        let revoked = Task { @MainActor in
            let reply = await scope.execute(click)
            return reply["performed"] as? Bool
        }
        await Task.yield()
        open = false
        let performed = await revoked.value
        XCTAssertNotEqual(performed, true)
        open = true
        let cancelled = Task { @MainActor in
            let reply = await scope.execute(click)
            return reply["performed"] as? Bool
        }
        await Task.yield()
        cancelled.cancel()
        let performedAfterCancel = await cancelled.value
        XCTAssertNotEqual(performedAfterCancel, true)
        let hit = try await view.evaluateJavaScript("document.body.dataset.hit || 'none'")
        XCTAssertEqual(hit as? String, "none")
        view.loadHTMLString("<title>Second</title>" + html, baseURL: url)
        try await waitForPages([page], title: "Second")
        let stale = await scope.execute(click)
        XCTAssertNotNil(stale["error"])
        let after = try await view.evaluateJavaScript("document.body.dataset.hit || 'none'")
        XCTAssertEqual(after as? String, "none")
    }
}
