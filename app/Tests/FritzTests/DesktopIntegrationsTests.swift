import Foundation
import Fritz
import SQLite3
import SwiftUI
import XCTest
@testable import FritzApp

@MainActor final class DesktopIntegrationsTests: XCTestCase {
    func testConnectionFeedbackKeepsSwitchRowHeight() {
        for scheme in [ColorScheme.light, .dark] {
            for width: CGFloat in [460, 600] {
                func height(_ issue: ConnectedAppIssue?) -> CGFloat {
                    let row = ConnectedAppRow("Contacts", isOn: .constant(false), issue: issue)
                        .toggleStyle(.switch)
                        .environment(\.colorScheme, scheme)
                        .frame(width: width)
                    return NSHostingView(rootView: row).fittingSize.height
                }
                let normal = height(nil)
                XCTAssertGreaterThan(normal, 0)
                XCTAssertEqual(height(.denied("Contacts")), normal)
                XCTAssertEqual(height(.failure("Could not save.\nCheck permissions and try again.")), normal)
            }
        }
    }

    func testMessagesHistoryRequiresSeparateAccessAndReadsOnlyLiveTexts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("chat.db")
        let history = AppleMessagesHistory(databaseURL: url)
        let integrations = DesktopIntegrations(database: AppDatabase(directory: root), agent: AgentClient(executableURL: nil),
                                               messagesHistory: history)
        await integrations.set(.messages, enabled: true)
        let drafts = await integrations.scope()
        XCTAssertFalse(drafts.tools.contains(.searchMessages))
        await integrations.set(.messagesHistory, enabled: true)
        let failure = try XCTUnwrap(integrations.issues[.messagesHistory])
        await integrations.set(.mail, enabled: true)
        XCTAssertNil(integrations.issues[.mail])
        XCTAssertEqual(integrations.issues[.messagesHistory], failure)
        XCTAssertFalse(integrations.isEnabled(.messagesHistory))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        // Plain and mutable typedstream strings with single- and two-byte lengths.
        let plain = "040b73747265616d747970656481e803840140848484124e5341747472696275746564537472696e67008484084e534f626a"
            + "656374008592848484084e53537472696e67019484012b14436166c3a92520746f6d6f72726f773f20e298958686"
        let mutable = "040b73747265616d747970656481e803840140848484194e534d757461626c6541747472696275746564537472696e670084"
            + "84124e5341747472696275746564537472696e67008484084e534f626a6563740085928484840f4e534d757461626c655374"
            + "72696e67018484084e53537472696e67019584012b819000"
            + String(repeating: "f09f8d95", count: 36) + "8686"
        let sql = """
            PRAGMA journal_mode=WAL;
            CREATE TABLE chat(display_name TEXT, chat_identifier TEXT);
            CREATE TABLE handle(id TEXT);
            CREATE TABLE message(date INTEGER, handle_id INTEGER, is_from_me INTEGER, text TEXT,
                                 attributedBody BLOB, associated_message_type INTEGER DEFAULT 0,
                                 date_retracted INTEGER DEFAULT 0);
            CREATE TABLE chat_message_join(chat_id INTEGER, message_id INTEGER);
            INSERT INTO chat VALUES('Weekend', 'group1'), ('', 'b@example.com');
            INSERT INTO handle VALUES('a@example.com');
            INSERT INTO message(date,handle_id,is_from_me,text,attributedBody) VALUES
                (700000000000000000,1,0,NULL,X'\(plain)'),
                (700000001000000000,0,1,NULL,X'\(mutable)'),
                (700000002000000000,0,1,'A different chat',NULL),
                (700000003000000000,1,0,'Unsent',NULL),
                (700000004000000000,1,0,'Reaction',NULL),
                (700000005000000000,1,0,NULL,X'040B73747265616D7479706564'),
                (700000006000000000,1,0,'No longer in chat',NULL);
            UPDATE message SET date_retracted = 1 WHERE ROWID = 4;
            UPDATE message SET associated_message_type = 2001 WHERE ROWID = 5;
            INSERT INTO chat_message_join VALUES(1,1),(1,2),(2,3),(1,4),(1,5),(1,6);
            """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        await integrations.set(.messagesHistory, enabled: true)
        XCTAssertNil(integrations.issues[.messagesHistory])
        let scope = await integrations.scope()
        let tool = try XCTUnwrap(DesktopIntegrations.Tool(rawValue: "search_messages"))
        let result = await integrations.execute(tool, details: #"{"query":"CAFE%"}"#, scope: scope) { _ in false }
        let messages = try XCTUnwrap(result["messages"] as? [[String: String]])
        XCTAssertEqual(messages.map { $0["text"] }, ["Café% tomorrow? ☕"])
        XCTAssertEqual(messages.first?["from"], "a@example.com")
        XCTAssertEqual(messages.first?["date"], "2023-03-08T20:26:40Z")
        XCTAssertEqual(result["skippedBodies"] as? Int, 1)
        let chatID = try XCTUnwrap(messages.first?["chatId"])
        let chat = try await history.search(query: nil, chatID: chatID, cursor: nil)
        XCTAssertEqual(chat.messages.compactMap { $0["from"] }, ["Me", "a@example.com"])
        XCTAssertEqual(chat.messages.first?["text"], String(repeating: "🍕", count: 36))
        let recent = try await history.search(query: nil, chatID: nil, cursor: nil)
        XCTAssertEqual(recent.messages.first?["chat"], "b@example.com")
        XCTAssertEqual(recent.messages.count, 3)

        // With a shared timestamp, the next page must neither repeat nor skip a row.
        let more = """
            WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i < 9)
            INSERT INTO message(date, is_from_me, text)
                SELECT 700000007000000000, 1, 'Ticket ' || i FROM n;
            INSERT INTO chat_message_join SELECT 2, ROWID FROM message WHERE ROWID > 7;
            """
        XCTAssertEqual(sqlite3_exec(db, more, nil, nil, nil), SQLITE_OK)
        let first = try await history.search(query: "ticket", chatID: "2", cursor: nil)
        let second = try await history.search(query: "ticket", chatID: "2", cursor: XCTUnwrap(first.nextCursor))
        XCTAssertEqual((first.messages + second.messages).compactMap { $0["text"] },
                       (1...9).reversed().map { "Ticket \($0)" })
        XCTAssertNil(second.nextCursor)

        await integrations.set(.messagesHistory, enabled: false)
        let revoked = await integrations.execute(tool, details: "{}", scope: scope) { _ in false }
        XCTAssertNotNil(revoked["error"])
        XCTAssertNil(revoked["messages"])
        XCTAssertTrue(integrations.isEnabled(.messages))
    }

    func testMessagesDraftRequiresCurrentAccessAndApprovalForOneRecipient() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let agent = AgentClient(executableURL: nil)
        let settings = DesktopIntegrations(database: AppDatabase(directory: root), agent: agent)
        let initial = await settings.scope()
        XCTAssertFalse(initial.tools.contains(.draftMessage))
        await settings.set(.messages, enabled: true)

        let restored = DesktopIntegrations(database: AppDatabase(directory: root), agent: agent)
        let scope = await restored.scope()
        let tool = try XCTUnwrap(DesktopIntegrations.Tool(rawValue: "draft_message"))
        let invalid = await restored.execute(tool, details: #"{"to":"a@example.com,b@example.com","text":"Hello"}"#,
                                             scope: scope) { _ in
            XCTFail("A recipient list must be rejected before review.")
            return false
        }
        XCTAssertNotNil(invalid["error"])

        var reviews: [IntegrationApproval] = []
        let declined = await restored.execute(tool, details: #"{"to":"+12025550123","text":"Pizza & tea?\n🍕"}"#,
                                              scope: scope) { approval in
            reviews.append(approval)
            return false
        }
        XCTAssertNotNil(declined["error"])
        XCTAssertEqual(reviews.first?.destination, "+12025550123")
        XCTAssertEqual(reviews.first?.content, "Pizza & tea?\n🍕")

        let stale = await restored.execute(tool, details: #"{"to":"a@example.com","text":"Hello"}"#,
                                           scope: scope) { approval in
            reviews.append(approval)
            await restored.set(.messages, enabled: false)
            await restored.set(.messages, enabled: true)
            return true
        }
        XCTAssertEqual(reviews.map(\.destination), ["+12025550123", "a@example.com"])
        XCTAssertEqual(stale["error"] as? String, "Integration access changed. Start a new turn.")
    }
}
