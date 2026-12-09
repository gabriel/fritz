import Foundation
import FritzState
import FritzUI

/// The app owns this schema. FritzState owns SQLite connections and migrations.
@MainActor final class AppDatabase: ModelsPreferences {
    private let storage: Result<StateDatabase, Error>

    init(directory: URL) {
        storage = Result {
            // The previous workspace also used version 1 for its settings table.
            // Read only that table and leave any old projects and transcripts in place.
            try StateDatabase(url: directory.appendingPathComponent("workspace.sqlite"), migrations: ["""
                CREATE TABLE settings (key TEXT PRIMARY KEY NOT NULL, payload TEXT NOT NULL CHECK(json_valid(payload)));
                """, """
                CREATE TABLE calendar_sources (id TEXT PRIMARY KEY NOT NULL, payload TEXT NOT NULL CHECK(json_valid(payload)));
                """, """
                CREATE TABLE inbox_requests (id TEXT PRIMARY KEY NOT NULL, payload TEXT NOT NULL CHECK(json_valid(payload)));
                """], schema: ["settings": ["key", "payload"], "calendar_sources": ["id", "payload"],
                               "inbox_requests": ["id", "payload"]],
                checkDataOnOpen: false, allowAdditionalTables: true, durableCommits: true)
        }
    }

    func setting<T: Decodable>(_ key: String, as: T.Type = T.self) throws -> T? {
        try storage.get().query("SELECT payload FROM settings WHERE key = ?", [.text(key)]).first.map { try decode($0) }
    }

    func set<T: Encodable>(_ value: T, for key: String) throws {
        try storage.get().execute("INSERT INTO settings VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET payload = excluded.payload", [.text(key), try encode(value)])
    }

    func deleteSetting(_ key: String) throws {
        try storage.get().execute("DELETE FROM settings WHERE key = ?", [.text(key)])
    }

    func recordCalendarSources(_ events: [CalendarEventSource]) throws -> [(UUID, CalendarEventSource)] {
        let database = try storage.get()
        return try database.transaction {
            try events.map { event in
                let id = UUID()
                try database.execute("INSERT INTO calendar_sources VALUES (?, ?)",
                                     [.text(id.uuidString), try encode(event.reference)])
                return (id, event)
            }
        }
    }

    func calendarSource(_ id: UUID) throws -> CalendarEventReference? {
        try storage.get().query("SELECT payload FROM calendar_sources WHERE id = ?", [.text(id.uuidString)])
            .first.map { try decode($0) }
    }

    func disconnectCalendar() throws {
        let database = try storage.get()
        try database.transaction {
            try database.execute("DELETE FROM settings WHERE key = 'calendarAllowedIDs'")
            try database.execute("DELETE FROM calendar_sources")
        }
    }

    func loadInbox() throws -> [InboxRequest] {
        let database = try storage.get()
        return try database.transaction {
            let requests: [InboxRequest] = try database.query("SELECT payload FROM inbox_requests").map { try decode($0) }
            return try requests.map { request in
                var restored = request
                switch request.status {
                case .pending:
                    restored.status = .interrupted
                    restored.outcome = "The original approval session ended."
                case .acting:
                    restored.status = .failed
                    restored.outcome = "Fritz closed before it could confirm the outcome. Check the destination before trying again."
                default:
                    return request
                }
                try saveInboxRequest(restored)
                return restored
            }.sorted { $0.updated > $1.updated }
        }
    }

    func saveInboxRequest(_ request: InboxRequest) throws {
        try storage.get().execute("""
            INSERT INTO inbox_requests VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET payload = excluded.payload
            """, [.text(request.id.uuidString), try encode(request)])
    }

    func saveInboxRequests(_ requests: [InboxRequest]) throws {
        try storage.get().transaction {
            for request in requests { try saveInboxRequest(request) }
        }
    }

    private func encode<T: Encodable>(_ value: T) throws -> SQLValue { .text(String(decoding: try JSONEncoder().encode(value), as: UTF8.self)) }
    private func decode<T: Decodable>(_ row: [String: SQLValue]) throws -> T {
        guard let payload = row["payload"]?.string else { throw StateDatabaseError("Missing state record.") }
        return try JSONDecoder().decode(T.self, from: Data(payload.utf8))
    }
}
