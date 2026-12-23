import Foundation
import XCTest
@testable import FritzApp

@MainActor final class CalendarAccessTests: XCTestCase {
    func testDeniedCalendarAccessPreservesSavedChoicesWithoutGrantingAccess() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = AppDatabase(directory: root)
        let denied = CalendarAccess(database: database, reader: CalendarFixture(authorized: false))
        await denied.connect()
        XCTAssertEqual(denied.issue, .denied("Calendars"))
        XCTAssertFalse(denied.connected)

        let allowed = CalendarAccess(database: database, reader: CalendarFixture())
        await allowed.connect()
        allowed.select("allowed", enabled: true)
        let revoked = CalendarAccess(database: database, reader: CalendarFixture(authorized: false))
        await revoked.refresh()
        XCTAssertEqual(revoked.issue, .denied("Calendars"))
        XCTAssertNil(revoked.scope())
        XCTAssertEqual(revoked.selected, ["allowed"])
        revoked.disconnect()
        XCTAssertNil(revoked.issue)
    }

    func testSelectedCalendarAndDateScopeAndSourceRevocation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = AppDatabase(directory: root)
        let reader = CalendarFixture()
        let access = CalendarAccess(database: database, reader: reader)
        await access.connect()
        XCTAssertNil(access.scope(), "Connecting must leave every calendar unselected.")
        access.select("allowed", enabled: true)
        let scope = try XCTUnwrap(access.scope())

        let invalidRange = await access.read(
            #"{"startDate":"2027-01-12","endDate":"2027-01-20"}"#, scope: scope
        )
        XCTAssertNotNil(invalidRange["error"])
        let details = #"{"startDate":"2027-01-12","endDate":"2027-01-13"}"#
        let result = await access.read(details, scope: scope)
        let events = try XCTUnwrap(result["events"] as? [[String: Any]])
        XCTAssertEqual(events.compactMap { $0["title"] as? String }, ["Scoped fixture event"])
        let url = try XCTUnwrap((events.first?["sourceURL"] as? String).flatMap(URL.init(string:)))
        XCTAssertEqual(url.host, "calendar-event")
        let source = try XCTUnwrap(UUID(uuidString: url.lastPathComponent))

        let restored = CalendarAccess(database: AppDatabase(directory: root), reader: reader)
        let opened = try await restored.openSource(source)
        XCTAssertEqual(opened.title, "Scoped fixture event")
        access.disconnect()
        let staleRead = await access.read(details, scope: scope)
        XCTAssertNotNil(staleRead["error"])
        do {
            _ = try await access.openSource(source)
            XCTFail("A disconnected Calendar source must be unavailable.")
        } catch {}
        let afterDisconnect = CalendarAccess(database: AppDatabase(directory: root), reader: reader)
        XCTAssertNil(afterDisconnect.scope())
        XCTAssertNil(try database.calendarSource(source))
    }
}

private struct CalendarFixture: CalendarReading {
    var authorized = true

    func requestAccess() async throws -> Bool { authorized }
    func calendars() async -> [CalendarOption] {
        [
            CalendarOption(id: "allowed", title: "Allowed", account: "On My Mac"),
            CalendarOption(id: "excluded", title: "Excluded", account: "On My Mac"),
        ]
    }

    func events(in range: DateInterval, calendars: Set<String>) async -> [CalendarEventSource] {
        guard calendars == ["allowed"] else { return [] }
        return [
            event("allowed", title: "Scoped fixture event", start: range.start.addingTimeInterval(3_600)),
            event("excluded", title: "Another calendar", start: range.start.addingTimeInterval(3_600)),
            event("allowed", title: "Outside the window", start: range.end),
        ]
    }

    func event(_ reference: CalendarEventReference) async -> CalendarEventSource? {
        guard reference.calendarID == "allowed", reference.eventID == "fixture" else { return nil }
        return event("allowed", title: "Scoped fixture event", start: reference.start)
    }

    private func event(_ calendar: String, title: String, start: Date) -> CalendarEventSource {
        CalendarEventSource(
            reference: CalendarEventReference(calendarID: calendar, eventID: "fixture", start: start),
            title: title, calendar: "Fixture", start: start,
            end: start.addingTimeInterval(1_800), allDay: false
        )
    }
}
