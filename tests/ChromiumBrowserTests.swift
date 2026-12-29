import AppKit

// A test-only application gives CEF its real helpers, run loop and isolated
// world. The regular SwiftPM test bundle uses WebKit and cannot initialize CEF.
@main @MainActor
enum ChromiumBrowserTests {
    static func main() {
        FritzChromiumApplication.prepare()
        NSApp.setActivationPolicy(.prohibited)
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        guard let url = URL(string: CommandLine.arguments[2]),
              FritzChromiumApplication.startBrowser(dataDirectory: directory, workspace: UUID()) else {
            fatalError("Could not start the Chromium fixture")
        }
        Task {
            let status: Int32
            do {
                try await run(url)
                print("PASS: Browser Use in Chromium")
                status = EXIT_SUCCESS
            } catch {
                print("Chromium browser fixture failed — \(error)")
                status = EXIT_FAILURE
            }
            if FritzChromiumApplication.finishBrowserShutdown({ exit(status) }) { exit(status) }
        }
        NSApp.run()
    }

    private static func run(_ url: URL) async throws {
        let page = FritzChromiumPage()
        let window = NSWindow(contentRect: page.view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = page.view
        defer { page.close(); window.contentView = nil }
        var loaded = false
        page.onChange = { _, title, loading, _, _, error in
            loaded = !loading && error == nil && title == "Live Tool Fixture"
        }
        page.load(url)
        let deadline = ContinuousClock.now + .seconds(15)
        while !loaded {
            guard ContinuousClock.now < deadline else { throw BrowserToolScenarios.Failure("Chromium did not load") }
            try await Task.sleep(for: .milliseconds(25))
        }
        func evaluate(_ script: String) async -> String? {
            await withCheckedContinuation { continuation in
                page.evaluateToolScript(script, token: UUID().uuidString) { continuation.resume(returning: $0) }
            }
        }
        let session = UUID().uuidString
        let suite = BrowserToolScenarios { action, element, value, cursor, reveal in
            await BrowserTools.run(action, origin: url, session: session, element: element, value: value,
                                   cursor: cursor, reveal: reveal, isCurrent: { loaded }, evaluate: evaluate)
        } evaluate: { script in
            guard let result = await evaluate(script) else { throw BrowserToolScenarios.Failure("Fixture script failed") }
            return result
        }
        try await suite.run()
    }
}
