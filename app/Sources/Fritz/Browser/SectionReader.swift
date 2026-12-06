import Foundation
import Fritz
import WebKit

struct SectionReading: Decodable {
    let text: String
    let markdown: String
}

/// Each check owns a fresh, cookie-isolated main-frame navigation.
@MainActor final class SectionReader: NSObject, WKNavigationDelegate {
    private let origin: URL
    private let view: WKWebView
    private var loaded = false
    private var failure: Error?

    init(url: URL) {
        origin = url
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: configuration)
        super.init()
        view.navigationDelegate = self
    }

    static func address(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              isBrowserURL(url), url.user == nil, url.password == nil else { return nil }
        return url
    }

    private func permits(_ url: URL?) -> Bool {
        guard let url, url.user == nil, url.password == nil else { return false }
        func port(_ url: URL) -> Int { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        return url.scheme?.lowercased() == origin.scheme?.lowercased() &&
            url.host?.lowercased() == origin.host?.lowercased() && port(url) == port(origin)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame == true else { return .cancel }
        guard permits(action.request.url) else {
            failure = AgentFailure(message: "The page redirected to another website.")
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard permits(response.response.url), response.canShowMIMEType,
              let http = response.response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            failure = AgentFailure(message: "The website did not return a readable page.")
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { loaded = false }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded = true }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failure = failure ?? error }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failure = failure ?? error }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failure = AgentFailure(message: "The web page stopped responding.") }

    func read(heading: String, agent: AgentClient) async throws -> SectionReading {
        view.load(URLRequest(url: origin))
        defer { view.stopLoading(); view.navigationDelegate = nil }
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if let failure { throw failure }
            if loaded, permits(view.url) {
                let result = try await view.callAsyncJavaScript(Self.capture, arguments: ["label": heading],
                                                               in: nil, contentWorld: .defaultClient)
                if let capture = result as? [String: Any] {
                    if let error = capture["error"] as? String { throw AgentFailure(message: error) }
                    if let text = capture["text"] as? String, let finalURL = view.url, permits(finalURL) {
                        return try await agent.request("page.readSection", params: [
                            "version": "1", "url": finalURL.absoluteString, "title": heading, "truncated": false,
                            "controls": [], "content": [["kind": "paragraph", "text": text]]
                        ])
                    }
                }
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw AgentFailure(message: "Could not find readable content under that heading within 15 seconds.")
    }

    // Restrict the range to the matched heading's region and its following subsections.
    private static let capture = #"""
    const clean = s => s.replace(/\s+/g, ' ').trim();
    const heading = 'h1,h2,h3,h4,h5,h6,[role="heading"]';
    const visible = e => !e.closest('[hidden],[inert],[aria-hidden="true"]') &&
        e.checkVisibility({checkOpacity:true,checkVisibilityCSS:true});
    const level = e => Number(e.getAttribute('aria-level') || e.tagName.substring(1)) || 2;
    const matches = [...document.querySelectorAll(heading)].filter(e =>
        visible(e) && clean(e.innerText).toLowerCase() === clean(label).toLowerCase());
    if (matches.length > 1) return {error:'More than one section has this heading. Choose a unique heading.'};
    if (!matches.length) return {};
    const start = matches[0];
    const region = start.closest('section,article,main,aside,nav,[role="region"]') || document.body;
    const walker = document.createTreeWalker(region, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT);
    walker.currentNode = start;
    let node, output = '', visited = 0;
    while ((node = walker.nextNode())) {
        if (++visited > 50000) return {error:'This section is too large to check.'};
        if (start.contains(node)) continue;
        if (node.nodeType === Node.ELEMENT_NODE) {
            if (node.matches(heading) && level(node) <= level(start) && visible(node)) break;
            continue;
        }
        const parent = node.parentElement;
        if (!parent || parent.closest('script,style,noscript,template,textarea,input,select,[contenteditable]') ||
            !visible(parent)) continue;
        const text = clean(node.textContent);
        if (text) output += (output ? ' ' : '') + text;
        if (output.length > 32768) return {error:'This section is too large to check.'};
    }
    return output ? {text:output} : {};
    """#
}
