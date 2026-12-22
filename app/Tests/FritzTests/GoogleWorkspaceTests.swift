import Foundation
import XCTest
@testable import FritzApp

@MainActor final class GoogleWorkspaceTests: XCTestCase {
    func testCallbackRejectsUnrelatedAndAmbiguousRequests() {
        for target in ["/favicon.ico", "/?code=secret", "/?state=other&code=secret",
                       "/?state=expected&state=other&code=secret", "/?state=expected&code=a&code=b"] {
            XCTAssertNil(GoogleOAuth.callback("GET \(target) HTTP/1.1", state: "expected"))
        }
        XCTAssertEqual(GoogleOAuth.callback("GET /?state=expected&error=access_denied HTTP/1.1", state: "expected"), .denied)
    }

    func testGoogleConsentPersistenceAndRevocation() async throws {
        let namespace = "dev.fritz.tests.google.\(UUID().uuidString)"
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GoogleFixture.self]
        let google = GoogleWorkspace(keychainService: namespace, configuration: config)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: file)
            try? google.disconnect()
            google.stop()
        }
        try Data(#"{"installed":{"client_id":"fixture.apps.googleusercontent.com","client_secret":"fixture"}}"#.utf8).write(to: file)
        try await google.connect(file: file, services: [.gmail, .drive]) { url in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func field(_ name: String) -> String? { items.first { $0.name == name }?.value }
            XCTAssertEqual(url.host, "accounts.google.com")
            XCTAssertEqual(field("code_challenge_method"), "S256")
            XCTAssertEqual(field("code_challenge")?.count, 43)
            XCTAssertEqual(field("scope"), "https://www.googleapis.com/auth/drive.readonly https://www.googleapis.com/auth/gmail.readonly")
            guard let state = field("state"), let redirect = field("redirect_uri"),
                  let callback = URL(string: redirect), callback.host == "127.0.0.1" else { return false }
            let reply = callback.appending(queryItems: [.init(name: "state", value: state), .init(name: "code", value: "fixture")])
            URLSession.shared.dataTask(with: reply).resume()
            return true
        }
        XCTAssertEqual(google.email, "reader@example.test")
        let original = google.revision
        let gmail = try await google.read(.gmail("from:me+tag"), revision: original)
        let match = try XCTUnwrap((gmail["messages"] as? [[String: Any]])?.first)
        XCTAssertEqual(match["subject"] as? String, "Trip")
        XCTAssertNil(match["bcc"])
        let mail = try await google.read(.message(XCTUnwrap(match["id"] as? String)), revision: original)
        XCTAssertEqual(mail["text"] as? String, "Hello")
        try google.set(.gmail, enabled: false)
        try google.set(.gmail, enabled: true)
        do {
            _ = try await google.read(.message("abc"), revision: original)
            XCTFail("Re-enabling access must not restore an old turn’s authorization.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("changed")) }
        try google.set(.gmail, enabled: false)
        google.stop()

        let restored = GoogleWorkspace(keychainService: namespace, configuration: config)
        restored.start()
        defer { restored.stop() }
        XCTAssertFalse(restored.tools.contains(.searchGmail))
        do {
            _ = try await restored.read(.message("abc"), revision: restored.revision)
            XCTFail("A disabled mailbox must remain inaccessible after restart.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Enable")) }
        let page = try await restored.read(.drive("Lee's trip"), revision: restored.revision)
        let fileID = try XCTUnwrap((page["files"] as? [[String: String]])?.first?["id"])
        let document = try await restored.read(.document(fileID), revision: restored.revision)
        XCTAssertEqual(document["text"] as? String, "Trip report")
        let sheet = try await restored.read(.spreadsheet("budget", range: "'Trip costs'!A1:B1"), revision: restored.revision)
        XCTAssertEqual(sheet["values"] as? [[String]], [["Fare", "$25"]])
        try restored.disconnect()
        let disconnected = GoogleWorkspace(keychainService: namespace, configuration: config)
        disconnected.start()
        XCTAssertNil(disconnected.email)
        XCTAssertTrue(disconnected.tools.isEmpty)
        disconnected.stop()
    }
}

// Each intercepted request is answered from immutable fixtures, with no shared mutable state.
private final class GoogleFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if url.host != "oauth2.googleapis.com" {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
        }
        let body: String
        switch (url.host, url.path) {
        case ("oauth2.googleapis.com", "/token"):
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertNil(url.query)
            body = #"{"access_token":"access","expires_in":3600,"refresh_token":"refresh","scope":"https://www.googleapis.com/auth/drive.readonly https://www.googleapis.com/auth/gmail.readonly"}"#
        case ("gmail.googleapis.com", "/gmail/v1/users/me/profile"):
            body = #"{"emailAddress":"reader@example.test"}"#
        case ("gmail.googleapis.com", "/gmail/v1/users/me/messages"):
            XCTAssertTrue(fields.contains(.init(name: "q", value: "from:me+tag")))
            body = #"{"messages":[{"id":"abc"}]}"#
        case ("gmail.googleapis.com", "/gmail/v1/users/me/messages/abc"):
            if fields.contains(.init(name: "format", value: "metadata")) {
                body = #"{"payload":{"headers":[{"name":"Subject","value":"Trip"},{"name":"Bcc","value":"private"}]}}"#
            } else {
                body = #"{"payload":{"parts":[{"filename":"hidden.txt","mimeType":"text/plain","body":{"data":"bm8="}},{"mimeType":"text/plain","body":{"data":"SGVsbG8"}}]}}"#
            }
        case ("www.googleapis.com", "/drive/v3/files"):
            XCTAssertTrue(fields.contains(.init(name: "q", value: "trashed = false and fullText contains 'Lee\\'s trip'")))
            body = #"{"files":[{"id":"trip_1"}]}"#
        case ("www.googleapis.com", "/drive/v3/files/trip_1/export"):
            XCTAssertTrue(fields.contains(.init(name: "mimeType", value: "text/plain")))
            body = "Trip report"
        case ("sheets.googleapis.com", "/v4/spreadsheets/budget/values/'Trip costs'!A1:B1"):
            body = #"{"values":[["Fare","$25"]]}"#
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
