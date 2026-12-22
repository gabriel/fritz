import Foundation
import Fritz
import SQLite3

/// A new read-only connection for each lookup includes committed WAL changes.
/// Only the app knows the database location. The model supplies search terms and IDs.
actor AppleMessagesHistory {
    struct Page: Sendable {
        var messages: [[String: String]] = []
        var nextCursor: String?
        var skippedBodies = 0
    }

    private let databaseURL: URL

    init(databaseURL: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages/chat.db")) {
        self.databaseURL = databaseURL
    }

    func checkAccess() throws {
        try withStatement(inChat: false) { _ in }
    }

    func search(query: String?, chatID: String?, cursor: String?) throws -> Page {
        var bounds = [Int64.max, Int64.max, Int64.max]
        if let cursor {
            let parts = cursor.split(separator: ":", omittingEmptySubsequences: false)
            bounds = parts.compactMap { Int64($0) }
            guard parts.count == 3, bounds.count == 3, bounds.allSatisfy({ $0 > 0 }) else {
                throw AgentFailure(message: "Use a cursor returned by search_messages.")
            }
        }
        let chat = chatID.flatMap { Int64($0) }
        guard chatID == nil || (chat ?? 0) > 0 else {
            throw AgentFailure(message: "Use a chatId returned by search_messages.")
        }
        if let chat { bounds.append(chat) }
        return try withStatement(inChat: chat != nil) { statement in
            for (index, value) in bounds.enumerated() {
                guard sqlite3_bind_int64(statement, Int32(index + 1), value) == SQLITE_OK else {
                    throw AgentFailure(message: "Could not apply the Messages search filters.")
                }
            }
            return try read(statement, query: query)
        }
    }

    private func withStatement<T>(inChat: Bool, _ body: (OpaquePointer) throws -> T) throws -> T {
        try Task.checkCancellation()
        var connection: OpaquePointer?
        defer { sqlite3_close(connection) }
        guard sqlite3_open_v2(databaseURL.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw AgentFailure(message: "Open Messages to set it up. Allow Fritz to read Messages in System Settings → Privacy & Security, then reopen Fritz. Older macOS versions require Full Disk Access.")
        }
        sqlite3_busy_timeout(connection, 1_000)

        // Older versions have no retraction timestamp. Read only messages still
        // linked to a chat, excluding reactions and retracted messages.
        let hasRetractions = sqlite3_table_column_metadata(connection, "main", "message", "date_retracted",
                                                          nil, nil, nil, nil, nil) == SQLITE_OK
        let sql = """
            SELECT m.date, m.ROWID, j.chat_id, COALESCE(NULLIF(c.display_name, ''), c.chat_identifier),
                   CASE WHEN m.is_from_me THEN 'Me' ELSE h.id END, m.text, m.attributedBody
            FROM message m
            JOIN chat_message_join j ON j.message_id = m.ROWID
            JOIN chat c ON c.ROWID = j.chat_id
            LEFT JOIN handle h ON h.ROWID = m.handle_id
            WHERE m.date > 0 AND COALESCE(m.associated_message_type, 0) = 0
              AND (m.date, m.ROWID, j.chat_id) < (?1, ?2, ?3)
              \(inChat ? "AND j.chat_id = ?4" : "")
              \(hasRetractions ? "AND COALESCE(m.date_retracted, 0) = 0" : "")
            ORDER BY m.date DESC, m.ROWID DESC, j.chat_id DESC
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            try Task.checkCancellation()
            throw AgentFailure(message: "Cannot read the Messages database. Check Fritz’s access in Privacy & Security and try again. This database format may be unsupported.")
        }
        defer { sqlite3_finalize(statement) }
        // A large sort can take time before sqlite3_step returns the first row.
        var deadline = ContinuousClock.now + .seconds(15)
        return try withUnsafeMutablePointer(to: &deadline) { pointer in
            sqlite3_progress_handler(connection, 10_000, { context in
                guard let context else { return 1 }
                let deadline = context.assumingMemoryBound(to: ContinuousClock.Instant.self).pointee
                return Task.isCancelled || ContinuousClock.now >= deadline ? 1 : 0
            }, pointer)
            defer { sqlite3_progress_handler(connection, 0, nil, nil) }
            return try body(statement)
        }
    }

    private func read(_ statement: OpaquePointer, query: String?) throws -> Page {
        var page = Page()
        let deadline = ContinuousClock.now + .seconds(10)
        var scanned = 0
        var lastCursor: String?
        while true {
            try Task.checkCancellation()
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return page }
            guard status == SQLITE_ROW else {
                try Task.checkCancellation()
                if status == SQLITE_INTERRUPT {
                    throw AgentFailure(message: "Messages search timed out. Try searching one conversation.")
                }
                throw AgentFailure(message: "Could not finish reading Messages. Check Fritz’s access and try again.")
            }
            if page.messages.count == 8 || scanned == 50_000 || (scanned > 0 && ContinuousClock.now >= deadline) {
                page.nextCursor = lastCursor
                return page
            }
            scanned += 1
            let date = sqlite3_column_int64(statement, 0)
            let id = sqlite3_column_int64(statement, 1)
            let chatID = sqlite3_column_int64(statement, 2)
            lastCursor = "\(date):\(id):\(chatID)"
            let chat = string(statement, 3)
            let sender = string(statement, 4)
            var text = string(statement, 5)
            if text.isEmpty, let bytes = sqlite3_column_blob(statement, 6) {
                let size = Int(sqlite3_column_bytes(statement, 6))
                guard size <= 1_048_576, let body = Self.attributedText(Data(bytes: bytes, count: size)) else {
                    page.skippedBodies += 1
                    continue
                }
                text = body
            }
            text = text.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }

            let match = query.flatMap { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) }
            if let query, match == nil, !chat.localizedStandardContains(query), !sender.localizedStandardContains(query) {
                continue
            }
            let seconds = date > 10_000_000_000 ? Double(date) / 1_000_000_000 : Double(date)
            page.messages.append([
                "chatId": String(chatID), "chat": String(chat.unicodeScalars.prefix(128)),
                "from": String(sender.unicodeScalars.prefix(128)),
                "date": Date(timeIntervalSinceReferenceDate: seconds).ISO8601Format(),
                "text": Self.excerpt(text, match: match)
            ])
        }
    }

    private func string(_ statement: OpaquePointer, _ column: Int32) -> String {
        guard let bytes = sqlite3_column_text(statement, column) else { return "" }
        return String(cString: bytes)
    }

    private static func excerpt(_ text: String, match: Range<String.Index>?) -> String {
        let scalars = text.unicodeScalars
        if scalars.prefix(901).count <= 900 { return text }
        let start = match.flatMap { scalars.index($0.lowerBound, offsetBy: -300, limitedBy: scalars.startIndex) }
            ?? scalars.startIndex
        let excerpt = scalars[start...].prefix(900)
        return (start == scalars.startIndex ? "" : "…") + String(excerpt) + (excerpt.endIndex == scalars.endIndex ? "" : "…")
    }

    // Modern Messages often stores only a typedstream NSAttributedString.
    // Read the first NSString's length-prefixed UTF-8 field, never instantiate
    // archived objects or interpret later attribute strings as message text.
    private static func attributedText(_ data: Data) -> String? {
        let header = data.prefix(160)
        guard header.starts(with: "\u{04}\u{0b}streamtyped".utf8),
              let root = header.range(of: Data("NSAttributedString".utf8)),
              let string = header[root.upperBound...].range(of: Data("NSString".utf8)) else { return nil }
        // Version 1, NSObject reference (plain or mutable root), then the '+' field.
        let field = header[string.upperBound...]
        guard field.starts(with: [1, 0x94, 0x84, 1, 0x2b]) || field.starts(with: [1, 0x95, 0x84, 1, 0x2b]),
              string.upperBound + 5 < data.count else { return nil }
        var offset = string.upperBound + 5
        let tag = data[offset]
        offset += 1
        let length: Int
        switch tag {
        case 0...127: length = Int(tag)
        case 0x81, 0x82:
            let width = tag == 0x81 ? 2 : 4
            guard offset + width <= data.count else { return nil }
            length = data[offset..<(offset + width)].reversed().reduce(0) { ($0 << 8) | Int($1) }
            offset += width
        default: return nil
        }
        let end = offset + length
        guard end < data.count, data[end] == 0x86 else { return nil }
        return String(data: data[offset..<end], encoding: .utf8)
    }
}
