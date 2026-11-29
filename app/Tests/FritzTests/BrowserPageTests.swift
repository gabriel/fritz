import WebKit
import XCTest
@testable import FritzApp

@MainActor
final class BrowserPageTests: XCTestCase {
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
