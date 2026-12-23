import Foundation
import Fritz
import Synchronization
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
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CloudflareFixture.self]
        let sites = CloudflareSites(keychainService: service, configuration: configuration)
        defer { try? sites.disconnect(); sites.stop() }
        let integrations = DesktopIntegrations(database: AppDatabase(directory: root), agent: AgentClient(executableURL: nil),
                                               cloudflare: sites)
        let initial = await integrations.scope()
        XCTAssertFalse(initial.tools.contains(.deploySite))
        try await sites.connect(account: CloudflareFixture.account, token: "fixture-token")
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
        XCTAssertEqual(CloudflareFixture.requests.withLock { $0 }, ["GET subdomain"])

        let active = await integrations.scope(folder: root)
        let published = await integrations.execute(.deploySite, details: details, scope: active) { review in
            XCTAssertTrue(review.content.contains("/index.html (5 bytes)"))
            do { try Data("Changed".utf8).write(to: index) } catch { XCTFail(error.localizedDescription) }
            return true
        }
        XCTAssertEqual(published["url"] as? String, "https://hello.example.workers.dev", "\(published)")
        let restored = CloudflareSites(keychainService: service, configuration: configuration)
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
            XCTAssertFalse(error.localizedDescription.contains("private"))
        }
        let worker = "workers/" + CloudflareFixture.worker
        let manifest = "POST scripts/hello/assets-upload-session"
        XCTAssertEqual(CloudflareFixture.requests.withLock { $0 }, [
            "GET subdomain", "GET subdomain", "POST workers", manifest, "POST assets/upload", "POST assets/upload",
            "POST \(worker)/versions", "GET \(worker)", manifest, "POST \(worker)/versions",
            "GET \(worker)", manifest,
        ])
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

private final class CloudflareFixture: URLProtocol, @unchecked Sendable {
    static let account = "0123456789abcdef0123456789abcdef"
    static let worker = "abcdef0123456789abcdef0123456789"
    static let requests = Mutex<[String]>([])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private func body() -> Data {
        guard let stream = request.httpBodyStream else { return request.httpBody ?? Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data
    }

    override func startLoading() {
        let url = request.url!
        let prefix = "/client/v4/accounts/\(Self.account)/workers/"
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "api.cloudflare.com")
        XCTAssertTrue(url.path.hasPrefix(prefix))
        let path = String(url.path.dropFirst(prefix.count))
        Self.requests.withLock { $0.append("\(request.httpMethod!) \(path)") }
        let auth = request.value(forHTTPHeaderField: "Authorization")
        XCTAssertEqual(auth, path == "assets/upload" ? "Bearer upload" : "Bearer fixture-token")
        let data = body()
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let result: [String: Any]
        var status = 200
        switch path {
        case "subdomain":
            result = ["subdomain": "example"]
        case "workers", "workers/\(Self.worker)":
            if path == "workers" {
                XCTAssertEqual(json?["name"] as? String, "hello")
                XCTAssertEqual((json?["subdomain"] as? [String: Bool])?["enabled"], true)
            }
            result = ["id": Self.worker, "name": "hello",
                      "subdomain": ["enabled": true, "url": "https://hello.example.workers.dev"]]
        case "scripts/hello/assets-upload-session":
            let files = json?["manifest"] as? [String: [String: Any]] ?? [:]
            if files["/index.html"]?["size"] as? Int == 11 {
                result = ["jwt": "private", "buckets": [["unknown-hash"]]]
                break
            }
            XCTAssertEqual(files["/index.html"]?["size"] as? Int, 5)
            if let css = files["/css/main.css"]?["hash"] as? String {
                XCTAssertEqual(files.count, 2)
                let html = files["/index.html"]?["hash"] as? String ?? ""
                XCTAssertEqual(html.count, 32)
                result = ["jwt": "upload", "buckets": [[html], [css]]]
            } else {
                XCTAssertEqual(files.count, 1)
                result = ["jwt": "complete", "buckets": []]
            }
        case "assets/upload":
            XCTAssertEqual(url.query, "base64=true")
            let part = String(decoding: data, as: UTF8.self)
            if part.contains("Content-Type: text/html") {
                XCTAssertTrue(part.contains("\r\n\r\nSGVsbG8=\r\n"))
                status = 202
                result = [:]
            } else {
                XCTAssertTrue(part.contains("Content-Type: text/css"))
                XCTAssertTrue(part.contains("\r\n\r\nYm9keXt9\r\n"))
                status = 201
                result = ["jwt": "complete"]
            }
        case "workers/\(Self.worker)/versions":
            XCTAssertEqual(url.query, "deploy=true")
            XCTAssertEqual((json?["assets"] as? [String: String])?["jwt"], "complete")
            result = ["id": "version"]
        default:
            XCTFail("Unexpected endpoint.")
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: ["success": true, "result": result]))
        client?.urlProtocolDidFinishLoading(self)
    }
}
