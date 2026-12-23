import Foundation
import Fritz
import XCTest
@testable import FritzApp

@MainActor final class CloudflareSitesTests: XCTestCase {
    func testPublicDeploymentRequiresCurrentApprovalAndUsesReviewedBytes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let site = root.appendingPathComponent("dist")
        try FileManager.default.createDirectory(at: site.appendingPathComponent("css"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let index = site.appendingPathComponent("index.html")
        try Data("Hello".utf8).write(to: index)
        try Data("body{}".utf8).write(to: site.appendingPathComponent("css/main.css"))
        try Data("secret".utf8).write(to: site.appendingPathComponent(".env"))
        let service = "dev.fritz.tests.cloudflare.\(UUID())"
        let agent = fixtureAgent()
        defer { agent.stop() }
        let sites = CloudflareSites(keychainService: service, agent: agent)
        defer { try? sites.disconnect(); sites.stop() }
        let integrations = DesktopIntegrations(database: AppDatabase(directory: root),
                                               agent: AgentClient(executableURL: nil), cloudflare: sites)
        let initial = await integrations.scope()
        XCTAssertFalse(initial.tools.contains(.deploySite))
        try await sites.connect(account: "0123456789abcdef0123456789abcdef", token: "fixture-token")
        let scope = await integrations.scope(folder: root)
        let details = #"{"name":"hello","directory":"dist"}"#
        let declined = await integrations.execute(.deploySite, details: details, scope: scope) { review in
            XCTAssertEqual(review.destination, "https://hello.example.workers.dev")
            XCTAssertTrue(review.content.contains("/css/main.css"))
            XCTAssertFalse(review.content.contains(".env"))
            return false
        }
        XCTAssertNotNil(declined["error"])
        let stale = await integrations.execute(.deploySite, details: details, scope: scope) { _ in
            do { try sites.set(enabled: false); try sites.set(enabled: true) }
            catch { XCTFail(error.localizedDescription) }
            return true
        }
        XCTAssertTrue((stale["error"] as? String)?.contains("changed") == true)
        let before = try await agent.request("history", as: [String].self)
        XCTAssertEqual(before, ["cloudflare.subdomain"])

        let active = await integrations.scope(folder: root)
        let published = await integrations.execute(.deploySite, details: details, scope: active) { review in
            XCTAssertTrue(review.content.contains("/index.html (5 bytes)"))
            do { try Data("Changed".utf8).write(to: index) } catch { XCTFail(error.localizedDescription) }
            return true
        }
        XCTAssertEqual(published["url"] as? String, "https://hello.example.workers.dev", "\(published)")
        let restored = CloudflareSites(keychainService: service, agent: agent)
        defer { restored.stop() }
        restored.start()
        let updated = try await restored.publish(["name": "hello", "html": "Hello"], folder: nil, revision: restored.revision) { review in
            XCTAssertTrue(review.title.contains("Replace"))
            XCTAssertEqual(review.content, "Hello")
            return true
        }
        XCTAssertEqual(updated, "https://hello.example.workers.dev")
        do {
            _ = try await restored.publish(["name": "hello", "html": "Unconfirmed"], folder: nil, revision: restored.revision) { _ in true }
            XCTFail("An unconfirmed upload must not create a version.")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Deployment unconfirmed.")
        }
        let after = try await agent.request("history", as: [String].self)
        XCTAssertEqual(after, ["cloudflare.subdomain", "cloudflare.create", "cloudflare.deploy",
                               "cloudflare.deploy", "cloudflare.deploy"])
    }

    // The desktop owns approval, the frozen snapshot and the saved Worker identity.
    private func fixtureAgent() -> AgentClient {
        let script = #"""
        import json, sys, base64
        history = []
        worker = "abcdef0123456789abcdef0123456789"
        def handle(call):
            method, params = call["method"], call["params"]
            def reply(result):
                print(json.dumps(dict(id=call["id"], type="result", result=result)), flush=True)
            if method == "history":
                reply(history)
                return
            history.append(method)
            assert params["account"] == "0123456789abcdef0123456789abcdef"
            assert params["token"] == "fixture-token"
            if method == "cloudflare.subdomain":
                reply(dict(subdomain="example"))
                return
            assert params["name"] == "hello" and params["subdomain"] == "example"
            if method == "cloudflare.create":
                reply(dict(worker=worker))
                return
            assert method == "cloudflare.deploy" and params["worker"] == worker
            files = {k: base64.b64decode(v["data"]) for k,v in params["files"].items()}
            if files == {"/index.html": b"Unconfirmed"}:
                print(json.dumps(dict(id=call["id"],type="error",message="Deployment unconfirmed.")), flush=True)
                return
            expected = {"/index.html": b"Hello"}
            if history.count(method) == 1:
                expected["/css/main.css"] = b"body{}"
            assert files == expected
            reply(dict(deployed=True))
        for line in sys.stdin:
            call = json.loads(line)
            try:
                handle(call)
            except Exception as error:
                print(json.dumps(dict(id=call["id"], type="error", message=f"Fixture request failed: {error}")), flush=True)
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script], environment: ["PATH": "/usr/bin:/bin"])
        agent.start()
        return agent
    }

    func testRejectsAmbiguousSourcesAndFolderEscapes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("attached")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("Private".utf8).write(to: root.appendingPathComponent("index.html"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("outside"), withDestinationURL: root)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("index.html"),
                                                   withDestinationURL: root.appendingPathComponent("index.html"))
        for args in [["directory": ".."], ["directory": root.path], ["directory": "outside"], ["directory": "."],
                     ["html": "OK", "directory": "."], ["html": "OK", "token": "ignored"]] {
            do {
                _ = try await StaticSite.prepare(args.merging(["name": "hello"]) { _, new in new }, folder: folder)
                XCTFail("Accepted an unsafe site source.")
            } catch is AgentFailure {}
        }
    }
}
