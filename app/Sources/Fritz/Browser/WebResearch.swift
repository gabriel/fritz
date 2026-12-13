import WebKit

enum WebSearchEngine: String, CaseIterable {
    case duckDuckGo = "DuckDuckGo"
    case google = "Google"

    fileprivate var host: String {
        switch self {
        case .duckDuckGo: "duckduckgo.com"
        case .google: "www.google.com"
        }
    }

    fileprivate var resultsScript: String {
        switch self {
        case .duckDuckGo:
            """
            Array.from(document.querySelectorAll('article[data-testid="result"] a[data-testid="result-title-a"]')).slice(0, 8).map(link => ({
                title: link.innerText.slice(0, 200),
                snippet: (link.closest("article")?.querySelector('[data-result="snippet"]')?.innerText || "").slice(0, 500),
                url: link.href
            }))
            """
        case .google:
            """
            Array.from(document.querySelectorAll("a:has(h3)")).slice(0, 8).map(link => ({
                title: link.querySelector("h3").innerText.slice(0, 200),
                snippet: (link.parentElement?.nextElementSibling?.innerText || "").slice(0, 500),
                url: link.href
            }))
            """
        }
    }
}

/// A desktop chat turn owns its search results and its temporary browser session.
@MainActor
final class WebResearch: NSObject, WKNavigationDelegate {
    enum Tool: String, CaseIterable {
        case search = "search_web"
        case read = "read_web_result"
    }

    private let engine: WebSearchEngine

    init(engine: WebSearchEngine) {
        self.engine = engine
    }

    private(set) lazy var browser: WKWebView = {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1000, height: 800), configuration: config)
        view.navigationDelegate = self
        return view
    }()
    private struct Result {
        let url: URL
        let snippet: String
    }

    private var results: [String: Result] = [:]
    private var navigation: WKNavigation?
    private var loaded = false
    private var failure: String?

    func execute(_ tool: Tool, details: String?) async -> [String: Any] {
        guard let details, let args = (try? JSONSerialization.jsonObject(with: Data(details.utf8))) as? [String: String]
        else { return ["error": "Invalid web tool arguments."] }
        let url: URL
        let snippet: String
        switch tool {
        case .search:
            guard let query = args["query"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !query.isEmpty, query.utf16.count <= 400 else { return ["error": "Enter a search of up to 400 characters."] }
            var parts = URLComponents()
            parts.scheme = "https"
            parts.host = engine.host
            parts.path = engine == .google ? "/search" : "/"
            parts.queryItems = [URLQueryItem(name: "q", value: query)]
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            guard let address = parts.url else { return ["error": "Invalid search query."] }
            url = address
            snippet = ""
        case .read:
            guard let id = args["id"], let result = results[id] else { return ["error": "Choose a result ID from this turn."] }
            url = result.url
            snippet = result.snippet
        }
        do {
            try Task.checkCancellation()
            loaded = false
            failure = nil
            navigation = browser.load(URLRequest(url: url, timeoutInterval: 18))
            defer { browser.stopLoading() }
            let deadline = ContinuousClock.now + .seconds(20)
            while !loaded {
                if let failure { return ["error": failure] }
                guard ContinuousClock.now < deadline else { return ["error": "The website took too long to load."] }
                try await Task.sleep(for: .milliseconds(100))
            }
            try Task.checkCancellation()
            switch tool {
            case .search: return try await searchResults(deadline: deadline)
            case .read:
                var page = try await readPage(deadline: deadline)
                if !snippet.isEmpty { page["searchSnippet"] = snippet }
                return page
            }
        } catch {
            return ["error": error.localizedDescription]
        }
    }

    private func searchResults(deadline: ContinuousClock.Instant) async throws -> [String: Any] {
        guard browser.url?.host == engine.host else { return ["error": "The search service redirected away."] }
        // The results document can render after didFinish, including a second navigation.
        var rows = [[String: String]]()
        let renderDeadline = min(deadline, ContinuousClock.now + .seconds(6))
        repeat {
            try Task.checkCancellation()
            guard browser.url?.host == engine.host else { break }
            rows = (try? await browser.evaluateJavaScript(engine.resultsScript, in: nil, contentWorld: .defaultClient)) as? [[String: String]] ?? []
            if !rows.isEmpty { break }
            try await Task.sleep(for: .milliseconds(200))
        } while ContinuousClock.now < renderDeadline
        var matches = [[String: String]]()
        for row in rows {
            guard let title = row["title"], !title.isEmpty, let link = row["url"],
                  link.utf8.count <= 8192, let address = URL(string: link), Self.allows(address) else { continue }
            let id = "r\(results.count + 1)"
            results[id] = Result(url: address, snippet: row["snippet"] ?? "")
            matches.append(["id": id, "title": title])
        }
        return matches.isEmpty ? ["error": "\(engine.rawValue) returned no readable results. Try more specific terms or report that search is unavailable."] : ["results": matches]
    }

    private func readPage(deadline: ContinuousClock.Instant) async throws -> [String: Any] {
        // Search links may first load an intermediate document which forwards to the publisher.
        while browser.isLoading || (engine == .google && browser.url?.host == engine.host && browser.url?.path == "/url") {
            if let failure { return ["error": failure] }
            guard ContinuousClock.now < deadline else { return ["error": "The search result did not open a source page."] }
            try await Task.sleep(for: .milliseconds(100))
        }
        let script = """
        (() => {
            const text = (document.querySelector('article, main, [role=main]') || document.body)?.innerText?.trim() || '';
            return {title: document.title.slice(0, 200), url: location.href, text: text.slice(0, 10000), truncated: text.length > 10000};
        })()
        """
        guard let page = try await browser.evaluateJavaScript(script, in: nil, contentWorld: .defaultClient) as? [String: Any],
              let text = page["text"] as? String, !text.isEmpty else { return ["error": "The result has no readable text."] }
        return page
    }

    private static func allows(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased(), host.contains("."),
              !host.hasSuffix("."), !host.hasSuffix(".local"), !host.hasSuffix(".localhost"),
              host.last?.isLetter == true, url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return false }
        return true
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        guard let url = action.request.url, Self.allows(url), action.targetFrame?.isMainFrame == true,
              !action.shouldPerformDownload else { return (.cancel, preferences) }
        preferences.allowsContentJavaScript = url.host == engine.host
        return (.allow, preferences)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame else { return .cancel }
        guard let url = response.response.url, Self.allows(url), response.canShowMIMEType,
              let http = response.response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              ["text/html", "application/xhtml+xml", "text/plain"].contains(http.mimeType ?? "") else {
            failure = "The website returned an unavailable or unsupported page."
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
            ? (.performDefaultHandling, nil) : (.cancelAuthenticationChallenge, nil)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        self.navigation = navigation
        loaded = false
        failure = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if navigation === self.navigation { loaded = true }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        recordFailure(error, navigation: navigation)
    }

    private func recordFailure(_ error: Error, navigation: WKNavigation?) {
        let failure = error as NSError
        guard navigation === self.navigation, self.failure == nil,
              !(failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled) else { return }
        self.failure = error.localizedDescription
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        recordFailure(error, navigation: navigation)
    }
}
