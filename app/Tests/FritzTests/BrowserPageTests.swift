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

    func testMonitoredTabReturnsFromInspectorToBackgroundAndReleasesWindowWhenStopped() throws {
        let page = BrowserPage()
        defer { page.close() }
        let inspector = WebKitTabSurface(page: page)
        page.beginConditionMonitoring()
        let background = try XCTUnwrap(page.view.window)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = inspector
        XCTAssertTrue(page.view.window === window)
        window.contentView = nil
        XCTAssertTrue(page.view.window === background)
        page.endConditionMonitoring()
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

    func testInspectedControlsCanBeFilledAndClickedAcrossEvaluations() async throws {
        let page = BrowserPage()
        defer { page.close() }
        let webView = try XCTUnwrap(page.view as? WKWebView)
        webView.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        let url = try XCTUnwrap(URL(string: "https://browser-tools.example"))
        webView.loadHTMLString("""
            <title>Browser tools fixture</title>
            <input aria-label="Note" id="note">
            <button onclick="document.querySelector('output').textContent = document.querySelector('#note').value">
                Apply
            </button>
            <output></output>
            """, baseURL: url)
        let deadline = ContinuousClock.now + .seconds(5)
        while page.state.title != "Browser tools fixture" || page.state.isLoading {
            guard ContinuousClock.now < deadline else {
                return XCTFail("The browser fixture did not finish loading.")
            }
            try await Task.sleep(for: .milliseconds(25))
        }

        let session = UUID().uuidString
        func inspect() async -> [String: Any] {
            await page.runTool(.inspect, origin: url, session: session, element: "", value: "")
        }
        func element(_ label: String, in result: [String: Any]) throws -> String {
            let elements = try XCTUnwrap(result["elements"] as? [[String: Any]])
            return try XCTUnwrap(elements.first { $0["label"] as? String == label }?["id"] as? String)
        }

        let field = try await element("Note", in: inspect())
        let filled = await page.runTool(.fill, origin: url, session: session, element: field, value: "test receipt")
        XCTAssertEqual(filled["performed"] as? Bool, true, String(describing: filled["error"]))
        let button = try await element("Apply", in: inspect())
        let clicked = await page.runTool(.click, origin: url, session: session, element: button, value: "")
        XCTAssertEqual(clicked["performed"] as? Bool, true, String(describing: clicked["error"]))
        let receipt = await inspect()
        XCTAssertTrue((receipt["text"] as? String)?.contains("test receipt") == true)
    }
}
