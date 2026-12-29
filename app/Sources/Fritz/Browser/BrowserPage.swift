import AppKit
import Bonsplit
import Observation

#if !FRITZ_CHROMIUM
import WebKit
#endif

struct BrowserPageState: Equatable {
    var url: URL?
    var title = ""
    var isLoading = false
    var canGoBack = false
    var canGoForward = false
    var error: String?
}

struct BrowserSession: Codable, Equatable {
    struct Tab: Codable, Equatable {
        var url: URL?
        var title = ""
        var referenceID: UUID?
    }

    var tabs: [Tab]
    var selectedIndex: Int?
}

@MainActor @Observable
final class BrowserTab: Identifiable {
    let id: TabID
    let referenceID: UUID
    private let restored: BrowserSession.Tab
    private(set) var page: BrowserPage?
    var address: String

    init(id: TabID, restoring entry: BrowserSession.Tab) {
        self.id = id
        referenceID = entry.referenceID ?? UUID()
        if let url = entry.url, isBrowserURL(url), url.user == nil, url.password == nil {
            restored = entry
        } else {
            restored = .init()
        }
        address = restored.url?.absoluteString ?? ""
    }

    var sessionEntry: BrowserSession.Tab {
        guard let url = page?.state.url else { return restored }
        guard isBrowserURL(url), url.user == nil, url.password == nil else { return .init() }
        let title = page?.state.title ?? ""
        return .init(url: url, title: title.isEmpty && url == restored.url ? restored.title : title, referenceID: referenceID)
    }

    func activate() {
        guard page == nil else { return }
        let page = BrowserPage()
        if let url = restored.url { page.load(url) }
        self.page = page
    }

    func openAddress() -> Bool {
        guard let page else { return false }
        let input = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return false }
        let candidate = input.contains("://") ? input : "https://" + input
        guard let url = URL(string: candidate), isBrowserURL(url),
              url.user == nil, url.password == nil else {
            page.showError("Enter a valid HTTP or HTTPS address.")
            return false
        }
        page.load(url)
        return true
    }
}

func isBrowserURL(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return false }
    return url.host?.isEmpty == false
}

@MainActor
extension BrowserPage {
    func runTool(_ action: BrowserPageAction, origin: URL, session: String,
                 element: String, value: String, cursor: String = "", reveal: String = "",
                 isCurrent: () -> Bool = { true }) async -> [String: Any] {
        guard !Task.isCancelled, isCurrent(), !state.isLoading, state.error == nil else {
            return ["error": "The tab is loading or unavailable. Inspect it again when it is ready."]
        }
        if action == .read {
            #if FRITZ_CHROMIUM
            let data: Data? = await withCheckedContinuation { continuation in
                browser.readPage(origin: origin) { continuation.resume(returning: $0) }
            }
            guard !Task.isCancelled else { return ["error": "Inspection cancelled."] }
            guard let data, let result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                return ["error": "Invalid native page observation."]
            }
            return result
            #else
            let navigation = currentNavigation
            return await WebKitPageReader.read(webView, origin: origin) {
                self.currentNavigation === navigation && !self.webView.isLoading
                    && self.webView.navigationDelegate === self && self.state.error == nil
            }
            #endif
        }
        return await BrowserTools.run(action, origin: origin, session: session, element: element, value: value,
                                      cursor: cursor, reveal: reveal, isCurrent: {
            isCurrent() && !self.state.isLoading && self.state.error == nil
        }, evaluate: evaluateToolScript)
    }
}

#if FRITZ_CHROMIUM
@MainActor @Observable
final class BrowserPage {
    private let browser: FritzChromiumPage
    private(set) var state = BrowserPageState()
    var view: NSView { browser.view }

    init() {
        browser = FritzChromiumPage()
        browser.onChange = { [weak self] url, title, loading, back, forward, error in
            self?.state = BrowserPageState(url: url, title: title, isLoading: loading,
                                           canGoBack: back, canGoForward: forward, error: error)
        }
    }

    func fillPassword(account: WebsiteAccount, password: String) async throws -> Bool {
        let script = try passwordFillScript(account: account, password: password)
        return await withCheckedContinuation { continuation in
            browser.evaluateFillScript(script) { continuation.resume(returning: $0) }
        }
    }

    fileprivate func evaluateToolScript(_ script: String) async -> String? {
        let token = UUID().uuidString
        return await withTaskCancellationHandler {
            guard !Task.isCancelled else { return nil }
            return await withCheckedContinuation { continuation in
                browser.evaluateToolScript(script, token: token) { continuation.resume(returning: $0) }
            }
        } onCancel: {
            // A dispatched click may already have executed. Prevent future CDP
            // stages from dispatching when this tool is cancelled.
            Task { @MainActor in self.browser.cancelToolScript(token) }
        }
    }

    func load(_ url: URL) {
        state.isLoading = true
        browser.load(url)
    }
    func goBack() { browser.goBack() }
    func goForward() { browser.goForward() }
    func reload() {
        if let url = state.url, state.error != nil { load(url) }
        else { browser.reload() }
    }
    func stop() { browser.stop() }
    func close() { browser.close() }
    func showError(_ message: String) { state.error = message }
}
#else
@MainActor @Observable
final class BrowserPage: NSObject, WKNavigationDelegate, WKUIDelegate {
    private let webView: WKWebView
    private let toolWorld = WKContentWorld.world(name: "Fritz Live Browser Tools")
    var view: NSView { webView }
    private(set) var state = BrowserPageState()
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var currentNavigation: WKNavigation?

    fileprivate func display(in surface: NSView) {
        webView.frame = surface.bounds
        webView.autoresizingMask = [.width, .height]
        surface.addSubview(webView)
    }

    fileprivate func detach(from surface: NSView) {
        guard webView.superview === surface else { return }
        webView.removeFromSuperview()
    }

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = BrowserCookieStore.websiteData
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        observations = [
            observe(\.url), observe(\.title), observe(\.isLoading),
            observe(\.canGoBack), observe(\.canGoForward),
        ]
    }

    private func observe<Value>(_ keyPath: KeyPath<WKWebView, Value>) -> NSKeyValueObservation {
        webView.observe(keyPath) { [weak self] _, _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    private func refresh() {
        if let url = webView.url, isBrowserURL(url) { state.url = url }
        state.title = webView.title ?? ""
        state.isLoading = webView.isLoading
        state.canGoBack = webView.canGoBack
        state.canGoForward = webView.canGoForward
    }

    func load(_ url: URL) {
        state.url = url
        state.isLoading = true
        begin(webView.load(URLRequest(url: url)))
    }

    private func begin(_ navigation: WKNavigation?) {
        currentNavigation = navigation
        state.error = nil
    }

    func goBack() { begin(webView.goBack()) }
    func goForward() { begin(webView.goForward()) }
    func reload() {
        if let url = state.url, state.error != nil || webView.url == nil { load(url) }
        else { begin(webView.reload()) }
    }
    func stop() { webView.stopLoading() }
    func close() {
        observations.removeAll()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        stop()
    }

    func fillPassword(account: WebsiteAccount, password: String) async throws -> Bool {
        let script = try passwordFillScript(account: account, password: password)
        return try await webView.evaluateJavaScript(script) as? Bool == true
    }

    fileprivate func evaluateToolScript(_ script: String) async -> String? {
        return await withCheckedContinuation { continuation in
            var pending: CheckedContinuation<String?, Never>? = continuation
            let finish: @MainActor @Sendable (String?) -> Void = { text in
                let current = pending
                pending = nil
                current?.resume(returning: text)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { finish(nil) }
            webView.evaluateJavaScript(script, in: nil, in: toolWorld, completionHandler: { result in
                finish((try? result.get()) as? String)
            })
        }
    }

    func showError(_ message: String) { state.error = message }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        begin(navigation)
        refresh()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: any Error) {
        webViewNavigationFailed(navigation, error: error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        webViewNavigationFailed(navigation, error: error)
    }

    private func webViewNavigationFailed(_ navigation: WKNavigation?, error: any Error) {
        guard navigation === currentNavigation else { return }
        let failure = error as NSError
        guard failure.domain != NSURLErrorDomain || failure.code != NSURLErrorCancelled else { return }
        showError(error.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        showError("The page process closed. Reload to try again.")
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard !action.shouldPerformDownload else { return .cancel }
        guard action.targetFrame?.isMainFrame != false else { return .allow }
        guard let url = action.request.url, isBrowserURL(url) else { return .cancel }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        response.canShowMIMEType ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil, action.navigationType == .linkActivated,
           let url = action.request.url, isBrowserURL(url) {
            begin(webView.load(action.request))
        }
        return nil
    }
}

/// SwiftUI can keep the closed window’s representable in a detached view
/// hierarchy. Only a window-backed surface should take the live web view.
@MainActor
final class WebKitTabSurface: NSView {
    private let page: BrowserPage

    init(page: BrowserPage) {
        self.page = page
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { page.detach(from: self) }
        else { page.display(in: self) }
    }
}
#endif
