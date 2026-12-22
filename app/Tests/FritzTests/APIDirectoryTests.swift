import Foundation
import Fritz
import XCTest
@testable import FritzApp

@MainActor final class APIDirectoryTests: XCTestCase {
    func testSearchCombinesCategoryAndCapabilityAndOmitsEmptyGroups() {
        let groups = APIEntry.groups(matching: " TTS   audio ")
        XCTAssertEqual(groups.map(\.id), [.audio])
        XCTAssertEqual(groups.first?.entries.map(\.name), ["ElevenLabs"])
        XCTAssertEqual(APIEntry.groups(matching: "text-to-speech").first?.entries.first?.name, "ElevenLabs")
        XCTAssertEqual(APIEntry.groups(matching: "sheets").first?.entries.first?.name, "Google Drive")
        XCTAssertTrue(APIEntry.groups(matching: "no-such-api").isEmpty)
    }

    func testRevokingSearchDuringApprovalInvalidatesTheTurnEvenAfterReenabling() async throws {
        let root = try directory()
        let database = AppDatabase(directory: root)
        let api = try XCTUnwrap(PublicSearch.all.first { $0.id == .github })
        let owner = DesktopIntegrations(database: database, agent: AgentClient())
        defer { owner.stop() }
        let before = await owner.scope()
        XCTAssertFalse(before.tools.contains(.github))
        try owner.set(api, enabled: true)
        let restored = DesktopIntegrations(database: database, agent: AgentClient())
        defer { restored.stop() }
        let scope = await restored.scope()
        XCTAssertTrue(scope.tools.contains(.github))
        let result = await restored.execute(.github, details: #"{"query":"Swift"}"#, scope: scope) { approval in
            XCTAssertEqual(approval.content, "Swift")
            XCTAssertEqual(approval.destination, "GitHub")
            do {
                try restored.set(api, enabled: false)
                try restored.set(api, enabled: true)
            } catch { XCTFail("Could not change search access"); return false }
            return true
        }
        XCTAssertTrue((result["error"] as? String)?.contains("changed") == true)
    }

    func testSearchEscapesQueryAndProjectsNestedRecords() async throws {
        let transport = APITransport(configuration: configuration())
        defer { transport.session.invalidateAndCancel() }
        let api = try XCTUnwrap(PublicSearch.all.first { $0.id == .npm })
        let results = try await api.search("c++ &size=100", using: transport)
        XCTAssertEqual(results, [["package.name": "example", "package.links.npm": "https://example.test/package"]])
    }

    func testElevenLabsVoicePersistenceApprovalAndRevocation() async throws {
        let root = try directory()
        let service = "dev.fritz.tests.audio.\(UUID())"
        let client = ElevenLabs(keychainService: service, configuration: configuration())
        defer { try? client.disconnect(); client.stop() }
        do {
            try await client.loadVoices(key: "rejected")
            XCTFail("Rejected credentials must not connect.")
        } catch {
            XCTAssertFalse(error.localizedDescription.contains("sensitive"))
            XCTAssertFalse(client.enabled)
        }
        try await client.loadVoices(key: "fixture-key")
        try client.select("narrator")
        client.stop()

        let restored = ElevenLabs(keychainService: service, configuration: configuration())
        restored.start()
        defer { restored.stop() }
        XCTAssertEqual(restored.voice?.name, "Robin")
        let revision = restored.revision
        do {
            _ = try await restored.generate(text: "Hello", effect: false, revision: revision, directory: root) { _ in false }
            XCTFail("Declining must prevent generation.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("declined")) }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)

        let file = try await restored.generate(text: "Hello", effect: false, revision: revision, directory: root) { approval in
            XCTAssertTrue(approval.destination.contains("Robin"))
            XCTAssertEqual(approval.content, "Hello")
            return true
        }
        XCTAssertEqual(try Data(contentsOf: file), Data("ID3fixture".utf8))
        let effect = try await restored.generate(text: "Rain", effect: true, revision: revision, directory: root) { approval in
            XCTAssertEqual(approval.content, "Rain")
            return true
        }
        XCTAssertEqual(try Data(contentsOf: effect), Data("ID3rain".utf8))
        do {
            _ = try await restored.generate(text: "Thunder", effect: true, revision: revision, directory: root) { _ in
                do { try restored.disconnect() } catch { XCTFail("Disconnect failed"); return false }
                return true
            }
            XCTFail("Disconnection must invalidate pending approval.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("changed")) }
        let empty = ElevenLabs(keychainService: service, configuration: configuration())
        empty.start()
        defer { empty.stop() }
        XCTAssertNil(empty.voice)
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [APIFixture.self]
        return config
    }
}

// Requests are intercepted with immutable fixtures. No shared mutable state.
private final class APIFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let body: String
        var mime = "application/json"
        var status = 200
        switch (url.host, url.path) {
        case ("registry.npmjs.org", "/-/v1/search"):
            XCTAssertNil(request.value(forHTTPHeaderField: "xi-api-key"))
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(items?.first { $0.name == "text" }?.value, "c++ &size=100")
            XCTAssertTrue(url.absoluteString.contains("c%2B%2B"))
            body = #"{"objects":[{"package":{"name":"example","links":{"npm":"https://example.test/package"},"maintainers":["private"]}}]}"#
        case ("api.elevenlabs.io", "/v2/voices") where request.value(forHTTPHeaderField: "xi-api-key") == "rejected":
            status = 401
            body = "sensitive server error"
        case ("api.elevenlabs.io", "/v2/voices"):
            XCTAssertEqual(request.value(forHTTPHeaderField: "xi-api-key"), "fixture-key")
            body = #"{"voices":[{"voice_id":"first","name":"Morgan"},{"voice_id":"narrator","name":"Robin"}]}"#
        case ("api.elevenlabs.io", "/v1/sound-generation"):
            XCTAssertEqual(request.httpMethod, "POST")
            mime = "audio/mpeg"
            body = "ID3rain"
        case ("api.elevenlabs.io", "/v1/text-to-speech/narrator"):
            XCTAssertEqual(request.value(forHTTPHeaderField: "xi-api-key"), "fixture-key")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(url.query, "output_format=mp3_44100_128")
            mime = "audio/mpeg"
            body = "ID3fixture"
        default:
            XCTFail("Unexpected API destination")
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": mime])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
