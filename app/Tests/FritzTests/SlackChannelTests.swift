import Foundation
import Fritz
import FritzState
import XCTest
@testable import FritzApp

@MainActor final class SlackChannelTests: XCTestCase {
    private let service = "dev.fritz.tests.slack.\(UUID())"

    private func makeChannel() -> SlackChannel {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SlackFixture.self]
        return SlackChannel(keychainService: service, configuration: configuration)
    }

    func testOnlyTheApprovedSlackDestinationReceivesText() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let slack = makeChannel()
        defer { try? slack.disconnect(); slack.stop() }
        let integrations = DesktopIntegrations(database: AppDatabase(directory: root), agent: AgentClient(), slack: slack)
        let empty = await integrations.scope()
        XCTAssertFalse(empty.tools.contains(.sendMessage))
        try await slack.connect(token: "xoxb-fixture", channelID: " C123 ")
        let restored = makeChannel()
        defer { restored.stop() }
        restored.start()
        XCTAssertEqual(slack.destination, restored.destination)
        let scope = await integrations.scope()
        XCTAssertEqual(scope.writableChannels, ["slack"])
        XCTAssertFalse(scope.tools.contains(.readWhatsAppMessages))
        let declined = await integrations.execute(.sendMessage, details: #"{"channel":"slack","text":"Decline"}"#, scope: scope) { _ in false }
        XCTAssertTrue((declined["error"] as? String)?.contains("not approved") == true)
        let wrong = await integrations.execute(.sendMessage, details: #"{"channel":"slack","groupId":"C456","text":"Wrong"}"#, scope: scope) { _ in
            XCTFail("A model cannot redirect a send.")
            return true
        }
        XCTAssertNotNil(wrong["error"])
        let details = #"{"channel":"slack","text":"A & B <!channel>"}"#
        let result = await integrations.execute(.sendMessage, details: details, scope: scope) { approval in
            XCTAssertEqual(approval.destination, "Slack · Fixtures · #team (C123)")
            XCTAssertEqual(approval.content, "A & B <!channel>")
            return true
        }
        XCTAssertEqual(result["sent"] as? Bool, true)
        let revoked = await integrations.execute(.sendMessage, details: details, scope: scope) { _ in
            do { try slack.disconnect() } catch { XCTFail("Could not disconnect Slack.") }
            return true
        }
        XCTAssertTrue((revoked["error"] as? String)?.contains("changed") == true)
        restored.start()
        XCTAssertNil(restored.destination)
        try await slack.connect(token: "xoxb-fixture", channelID: "C123")
        let stale = await integrations.execute(.sendMessage, details: details, scope: scope) { _ in
            XCTFail("Reconnecting must invalidate the old approval scope.")
            return true
        }
        XCTAssertNotNil(stale["error"])
    }

    func testBadCredentialsAndInaccessibleChannelsAreNeverSaved() async throws {
        let slack = makeChannel()
        defer { try? slack.disconnect(); slack.stop() }
        for (token, id, hint) in [
            ("xoxb-fixture\nsecond", "C123", "token"),
            ("xoxb-fixture", "D123", "channel ID"),
            ("xoxb-rejected", "C123", "permissions"),
            ("xoxb-fixture", "C456", "Invite"),
        ] {
            do {
                try await slack.connect(token: token, channelID: id)
                XCTFail("Slack accepted an invalid connection.")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains(hint))
                XCTAssertFalse(error.localizedDescription.contains("private"))
            }
            slack.start()
            XCTAssertNil(slack.loadError)
            XCTAssertNil(slack.destination)
        }
    }
}

private final class SlackFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(url.host, "slack.com")
        XCTAssertEqual(url.scheme, "https")
        let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
        XCTAssertTrue(["Bearer xoxb-fixture", "Bearer xoxb-rejected"].contains(auth))
        let response: String
        switch url.path {
        case "/api/auth.test":
            XCTAssertEqual(request.httpMethod, "POST")
            response = #"{"ok":true,"team":"Fixtures","bot_id":"B123"}"#
        case "/api/conversations.info" where auth == "Bearer xoxb-rejected":
            response = #"{"ok":false,"error":"missing_scope","detail":"private"}"#
        case "/api/conversations.info":
            XCTAssertEqual(request.httpMethod, "GET")
            let id = url.query == "channel=C456" ? "C456" : "C123"
            XCTAssertEqual(url.query, "channel=\(id)")
            response = """
            {"ok":true,"channel":{"id":"\(id)","name":"team","is_channel":true,"is_group":false,
            "is_member":\(id == "C123"),"is_archived":false,"is_mpim":false,"is_ext_shared":false}}
            """
        case "/api/chat.postMessage":
            XCTAssertEqual(request.httpMethod, "POST")
            let body: [String: Any]?
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                body = try? JSONSerialization.jsonObject(with: stream) as? [String: Any]
            } else {
                body = try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
            }
            XCTAssertEqual(body?["channel"] as? String, "C123")
            XCTAssertEqual(body?["text"] as? String, "A &amp; B &lt;!channel&gt;")
            XCTAssertEqual(body?["mrkdwn"] as? Bool, false)
            XCTAssertEqual(body?["unfurl_links"] as? Bool, false)
            response = #"{"ok":true,"channel":"C123","ts":"123.456"}"#
        default:
            XCTFail("Unexpected Slack method.")
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
