import Foundation
import Fritz
import XCTest
@testable import FritzApp

@MainActor final class APIDirectoryTests: XCTestCase {
    func testSearchCombinesCategoryAndCapabilityAndOmitsEmptyGroups() {
        let groups = APIEntry.groups(matching: " TTS   audio ")
        XCTAssertEqual(groups.map(\.id), [.audio])
        let names = groups.flatMap(\.entries).map(\.name)
        XCTAssertTrue(names.contains("ElevenLabs") && names.contains("Deepgram"))
        XCTAssertFalse(names.contains("DeepL Free"))
        XCTAssertTrue(APIEntry.groups(matching: "wikipedia", filter: .keys).isEmpty)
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

    func testSavedKeysAreIsolatedAndReplacementRevokesApproval() async throws {
        let service = "dev.fritz.tests.keys.\(UUID())"
        let root = try directory()
        let owner = APIConnections(keychainService: service, configuration: configuration())
        let notion = try XCTUnwrap(KeyedAPI.all.first { $0.id == "notion_titles" })
        let brave = try XCTUnwrap(KeyedAPI.all.first { $0.id == "brave_web" })
        defer {
            try? owner.remove(notion)
            try? owner.remove(brave)
            owner.stop()
        }
        XCTAssertThrowsError(try owner.save(notion, key: "key\nsecond-header", enabled: true))
        try owner.save(notion, key: "notion-fixture", enabled: true)
        try owner.save(brave, key: "brave-fixture", enabled: false)
        let restored = APIConnections(keychainService: service, configuration: configuration())
        restored.start()
        defer { restored.stop() }
        let original = restored.grants
        XCTAssertNil(original[brave.id])
        let matches = APIEntry.groups(matching: "web", filter: .saved, saved: restored.saved)
        XCTAssertEqual(matches.flatMap(\.entries).map(\.name), ["Brave Search"])
        try restored.save(brave, key: "", enabled: true)
        let args = ["service": notion.id, "query": "Trip"]
        let pages = try await restored.execute(.apiLookup, args: args, scope: original, directory: root) { approval in
            XCTAssertTrue(approval.destination.contains("Notion"))
            XCTAssertEqual(approval.content, "Trip")
            return true
        }
        XCTAssertEqual(pages["results"] as? [[String: String]], [["pageTitle": "Trip plans"]])
        let web = try await restored.execute(.apiLookup, args: ["service": brave.id, "query": "C++"],
                                             scope: restored.grants, directory: root) { _ in true }
        XCTAssertEqual(web["results"] as? [[String: String]], [["title": "Compiler"]])
        do {
            _ = try await restored.execute(.apiLookup, args: args, scope: original, directory: root) { _ in
                do { try restored.save(notion, key: "replacement", enabled: true) }
                catch { XCTFail("Key replacement failed"); return false }
                return true
            }
            XCTFail("A pending call must not inherit a new credential.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("changed")) }
        try restored.remove(notion)
        restored.start()
        XCTAssertEqual(restored.saved, [brave.id])
        XCTAssertNotNil(restored.grants[brave.id])
    }

    func testSpeechAndTranslationCannotUseEachOthersGrants() async throws {
        let root = try directory()
        let connections = APIConnections(keychainService: "dev.fritz.tests.keys.\(UUID())", configuration: configuration())
        let translation = try XCTUnwrap(KeyedAPI.all.first { $0.id == "deepl_free" })
        let speech = try XCTUnwrap(KeyedAPI.all.first { $0.id == "deepgram" })
        defer {
            try? connections.remove(translation)
            try? connections.remove(speech)
            connections.stop()
        }
        try connections.save(translation, key: "translation-fixture", enabled: true)
        try connections.save(speech, key: "speech-fixture", enabled: true)
        let scope = connections.grants
        let args = ["service": translation.id, "text": "Hello", "target": "DE"]
        do {
            _ = try await connections.execute(.apiSpeech, args: args, scope: scope, directory: root) { _ in
                XCTFail("Invalid service must be rejected before approval."); return false
            }
            XCTFail("Unexpected service accepted.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("enabled service")) }
        let result = try await connections.execute(.apiTranslate, args: args, scope: scope, directory: root) { approval in
            XCTAssertTrue(approval.title.contains("DE"))
            return true
        }
        XCTAssertEqual(result["translation"] as? String, "Hallo")
        let audio = try await connections.execute(.apiSpeech, args: ["service": speech.id, "text": "Hallo"],
                                                  scope: scope, directory: root) { _ in true }
        let filename = try XCTUnwrap(audio["filename"] as? String)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(filename)), Data("ID3voice".utf8))
        XCTAssertFalse(String(describing: audio).contains("speech-fixture"))
    }

    func testVoxtralDecodesAudioFromJSONAndRejectsInvalidMP3() async throws {
        let transport = APITransport(configuration: configuration())
        defer { transport.session.invalidateAndCancel() }
        let api = try XCTUnwrap(KeyedAPI.all.first { $0.id == "mistral_voxtral" })
        guard case .audio(let bytes) = try await api.run("Hello", target: "", key: "voxtral-key", using: transport) else {
            return XCTFail("Missing audio")
        }
        XCTAssertEqual(bytes, Data("ID3narration".utf8))
        do {
            _ = try await api.run("Hello", target: "", key: "invalid-audio", using: transport)
            XCTFail("An error page cannot be saved as an MP3.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("unexpected response")) }
    }

    func testReflectedCredentialAndServerErrorsAreNotForwarded() async throws {
        let transport = APITransport(configuration: configuration())
        defer { transport.session.invalidateAndCancel() }
        let api = try XCTUnwrap(KeyedAPI.all.first { $0.id == "slack_messages" })
        for query in ["rejected", "reflected"] {
            do {
                _ = try await api.run(query, target: "", key: "private-token", using: transport)
                XCTFail("Unsafe response forwarded.")
            } catch {
                XCTAssertFalse(error.localizedDescription.contains("private-token"))
            }
        }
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
        case ("api.notion.com", "/v1/search"):
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer notion-fixture")
            XCTAssertNotNil(request.value(forHTTPHeaderField: "Notion-Version"))
            XCTAssertNil(url.query)
            body = #"{"results":[{"properties":{"Topic":{"title":[{"plain_text":"Trip "},{"plain_text":"plans"}]},"Secret":{"rich_text":"private"}}}]}"#
        case ("api.search.brave.com", "/res/v1/web/search"):
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Subscription-Token"), "brave-fixture")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertTrue(url.absoluteString.contains("q=C%2B%2B"))
            XCTAssertFalse(url.absoluteString.contains("brave-fixture"))
            body = #"{"web":{"results":[{"title":"Compiler","other":"hidden"}]}}"#
        case ("api-free.deepl.com", "/v2/translate"):
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "DeepL-Auth-Key translation-fixture")
            XCTAssertEqual(request.httpMethod, "POST")
            body = #"{"translations":[{"text":"Hallo"}]}"#
        case ("api.mistral.ai", "/v1/audio/speech"):
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            let content = request.value(forHTTPHeaderField: "Authorization") == "Bearer voxtral-key" ? "ID3narration" : "<html>"
            body = #"{"audio_data":"\#(Data(content.utf8).base64EncodedString())"}"#
        case ("api.deepgram.com", "/v1/speak"):
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Token speech-fixture")
            XCTAssertEqual(request.httpMethod, "POST")
            mime = "audio/mpeg"
            body = "ID3voice"
        case ("slack.com", "/api/search.messages"):
            body = url.query?.contains("rejected") == true
                ? #"{"ok":false,"error":"private-token"}"#
                : #"{"ok":true,"messages":{"matches":[{"text":"private-token"}]}}"#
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
