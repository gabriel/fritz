import ApplicationServices
import Fritz
import WebKit
import XCTest
@testable import FritzApp

/// Opt-in live evaluations. Each case uses the staged agent, a local model, and the app's browser tools.
@MainActor
final class WebsiteInteractionEvals: XCTestCase {
    private func turn(prompt: String, tools: [String: Any],
                      execute: (AgentEvent) async throws -> [String: Any]) async throws -> String {
        let env = ProcessInfo.processInfo.environment
        let binary = try XCTUnwrap(env["FRITZ_WEBSITE_EVAL_AGENT"])
        let model = env["FRITZ_WEBSITE_EVAL_MODEL"] ?? "qwen3.5-9b-q4_k_m"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var child = env.filter { ["HOME", "PATH", "TMPDIR", "FRITZ_MODELS_DIR"].contains($0.key) }
        child["FRITZ_DATA_DIR"] = root.path
        child["FRITZ_KEYCHAIN_SERVICE"] = "dev.fritz.website-eval." + UUID().uuidString
        let agent = AgentClient(executableURL: URL(fileURLWithPath: binary), environment: child)
        agent.start()
        defer { agent.stop() }
        let timeout = Task {
            try await Task.sleep(for: .seconds(240))
            agent.stop()
        }
        defer { timeout.cancel() }
        let connection = UUID().uuidString
        struct Saved: Decodable {}
        _ = try await agent.request("providers.save", params: ["connection": ["id": connection, "name": "Website eval",
            "modelId": model, "provider": "fritz"], "makeDefault": true], as: Saved.self)
        let session = UUID().uuidString
        let start = agent.stream(method: "chat.startLocal", params: ["connectionId": connection, "model": model,
            "context": ["contextTokens": 16_384], "quantizeKVCache": true], id: session)
        for try await data in start {
            if try JSONDecoder().decode(AgentEvent.self, from: data).contextTokens != nil { break }
        }
        let id = UUID().uuidString
        var params = tools
        params["connectionId"] = connection
        params["localSessionId"] = session
        params["model"] = model
        params["maxTurns"] = 10
        params["messages"] = [["role": "user", "content": prompt]]
        var answer = ""
        var successes = Set<String>()
        for try await data in agent.stream(method: "chat", params: params, id: id) {
            let event = try JSONDecoder().decode(AgentEvent.self, from: data)
            switch event.type {
            case "host_tool_call":
                let result = try await execute(event)
                try agent.replyToHostTool(requestID: id, callID: XCTUnwrap(event.toolCallId), result: result)
            case "tool_end" where event.success == true:
                successes.insert(try XCTUnwrap(event.name))
            case "delta": answer += event.text ?? ""
            case "result":
                let required = tools["desktopTools"] as? [String] ?? ["read_page"]
                XCTAssertTrue(Set(required).isSubset(of: successes), "Successful tools: \(successes)")
                return answer
            default: break
            }
        }
        throw AgentFailure(message: "Website evaluation ended without a completed answer.")
    }

    private func research(_ prompt: String, host: String, facts: [String], engine: WebSearchEngine) async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["FRITZ_WEBSITE_EVAL_AGENT"] != nil, "Run mise eval-websites.")
        func containsFacts(_ text: String) -> Bool {
            facts.allSatisfy { pattern in
                text.range(of: pattern, options: [.caseInsensitive, .regularExpression]) != nil
            }
        }
        let browser = WebResearch(engine: engine)
        var sources = [String]()
        let answer = try await turn(prompt: prompt, tools: ["desktopTools": WebResearch.Tool.allCases.map(\.rawValue)]) { event in
            let tool = try XCTUnwrap(event.name.flatMap(WebResearch.Tool.init(rawValue:)))
            let result = await browser.execute(tool, details: event.details)
            if tool == .read, let address = result["url"] as? String, URL(string: address)?.host == host,
               let text = result["text"] as? String, containsFacts(text) {
                sources.append(address)
            }
            if let error = result["error"] { print("\(engine.rawValue) \(tool.rawValue): \(error)") }
            return result
        }
        XCTAssertTrue(sources.contains(where: { answer.contains($0) }), "\(engine.rawValue): expected a citation to a verified page on \(host). Answer: \(answer)")
        XCTAssertTrue(containsFacts(answer), "Expected \(facts) in the answer: \(answer)")
    }

    func testMusicDiscovery() async throws {
        for engine in WebSearchEngine.allCases {
            try await research("Look up the UpToHear list '40 Albums Beyond the Algorithm'. Which Faith Plates album does it recommend? Cite the article.",
                               host: "www.uptohearmusic.com", facts: ["Pattern Recognition"], engine: engine)
        }
    }

    func testMuseumVisit() async throws {
        for engine in WebSearchEngine.allCases {
            try await research("Find the Exploratorium’s official page for its Thursday evening event. What is its name, what time does it end, and what is the minimum age? Use 12-hour time and cite the museum page.",
                               host: "www.exploratorium.edu", facts: ["After Dark", #"\b10(:00)?\s*p\.?m"#, #"\b18\b"#], engine: engine)
        }
    }

    func testDocumentationLookup() async throws {
        for engine in WebSearchEngine.allCases {
            try await research("Look up Python's pathlib documentation. Name its concrete Windows path class and cite the official reference.",
                               host: "docs.python.org", facts: ["WindowsPath"], engine: engine)
        }
    }

    func testNativeObservationOfTicketSelection() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["FRITZ_WEBSITE_EVAL_AGENT"] != nil, "Run mise eval-websites.")
        XCTAssertTrue(AXIsProcessTrusted(), "The native observation eval requires macOS Accessibility access.")
        NSApplication.shared.finishLaunching()
        let page = BrowserPage()
        defer { page.close() }
        let address = try XCTUnwrap(URL(string: "https://tickets.example/pickup"))
        let view = try XCTUnwrap(page.view as? WKWebView)
        view.loadHTMLString("""
            <title>Ticket delivery</title><fieldset><legend>Delivery</legend>
            <label><input type="radio" name="method">Mail</label>
            <label><input type="radio" name="method" checked>Will Call</label></fieldset>
            """, baseURL: address)
        let deadline = ContinuousClock.now + .seconds(8)
        while page.state.title != "Ticket delivery" || page.state.isLoading {
            guard ContinuousClock.now < deadline else { return XCTFail("Ticket fixture did not load.") }
            try await Task.sleep(for: .milliseconds(50))
        }
        let scope = BrowserToolScope(prompt: "", tabs: [.init(id: "tickets", title: "Ticket delivery", url: address)],
                                     observationOnly: true) { $0 == "tickets" ? page : nil }
        let answer = try await turn(prompt: "Read the referenced tab. Reply with just the label of the selected delivery method.",
                                    tools: ["browserTabs": scope.descriptors]) { event in
            await scope.execute(event)
        }
        XCTAssertTrue(answer.localizedCaseInsensitiveContains("Will Call"), answer)
        XCTAssertFalse(answer.localizedCaseInsensitiveContains("Mail"), answer)
    }
}
