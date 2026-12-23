import EventKit
import Fritz
import Foundation
import Observation

struct CalendarOption: Identifiable, Sendable {
    let id: String
    let title: String
    let account: String
}

struct CalendarEventReference: Codable, Sendable {
    let calendarID: String
    let eventID: String
    let start: Date
}

struct CalendarEventSource: Sendable {
    let reference: CalendarEventReference
    let title: String
    let calendar: String
    let start: Date
    let end: Date
    let allDay: Bool
}

protocol CalendarReading: Sendable {
    var authorized: Bool { get }
    func requestAccess() async throws -> Bool
    func calendars() async -> [CalendarOption]
    func events(in range: DateInterval, calendars: Set<String>) async -> [CalendarEventSource]
    func event(_ reference: CalendarEventReference) async -> CalendarEventSource?
}

private actor EventKitCalendarReader: CalendarReading {
    private let store = EKEventStore()

    nonisolated var authorized: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    func requestAccess() async throws -> Bool {
        do { return try await store.requestFullAccessToEvents() }
        catch where EKEventStore.authorizationStatus(for: .event) == .denied { return false }
    }

    func calendars() -> [CalendarOption] {
        guard authorized else { return [] }
        return store.calendars(for: .event).map {
            CalendarOption(id: $0.calendarIdentifier, title: $0.title, account: $0.source.title)
        }.sorted { ($0.title, $0.account, $0.id) < ($1.title, $1.account, $1.id) }
    }

    func events(in range: DateInterval, calendars: Set<String>) -> [CalendarEventSource] {
        guard authorized, !calendars.isEmpty else { return [] }
        let allowed = store.calendars(for: .event).filter { calendars.contains($0.calendarIdentifier) }
        guard !allowed.isEmpty else { return [] }
        let predicate = store.predicateForEvents(withStart: range.start, end: range.end, calendars: allowed)
        return store.events(matching: predicate).compactMap { event in
            guard allowed.contains(where: { $0.calendarIdentifier == event.calendar.calendarIdentifier }),
                  event.startDate < range.end,
                  event.endDate > range.start || event.startDate >= range.start else { return nil }
            return Self.source(event)
        }.sorted { $0.start < $1.start }.prefix(21).map { $0 }
    }

    func event(_ reference: CalendarEventReference) -> CalendarEventSource? {
        guard authorized, let calendar = store.calendar(withIdentifier: reference.calendarID) else { return nil }
        let day = Calendar.current.dateInterval(of: .day, for: reference.start)
        guard let day else { return nil }
        let predicate = store.predicateForEvents(withStart: day.start, end: day.end, calendars: [calendar])
        return store.events(matching: predicate).first {
            $0.eventIdentifier == reference.eventID && $0.startDate == reference.start
        }.flatMap(Self.source)
    }

    private static func source(_ event: EKEvent) -> CalendarEventSource? {
        guard let eventID = event.eventIdentifier, let start = event.startDate, let end = event.endDate else { return nil }
        return CalendarEventSource(
            reference: CalendarEventReference(calendarID: event.calendar.calendarIdentifier, eventID: eventID, start: start),
            title: String((event.title ?? "Untitled Event").prefix(240)),
            calendar: String(event.calendar.title.prefix(120)),
            start: start, end: end, allDay: event.isAllDay
        )
    }
}

@MainActor @Observable final class CalendarAccess {
    struct Scope: Equatable {
        fileprivate let revision: UUID
        fileprivate let calendars: Set<String>
    }

    private(set) var connected = false
    private(set) var calendars: [CalendarOption] = []
    private(set) var selected: Set<String> = []
    private(set) var authorized = false
    private(set) var isConnecting = false
    private(set) var issue: ConnectedAppIssue?
    private var revision = UUID()
    private let database: AppDatabase
    private let reader: any CalendarReading

    init(database: AppDatabase, reader: (any CalendarReading)? = nil) {
        self.database = database
        self.reader = reader ?? EventKitCalendarReader()
        authorized = self.reader.authorized
        do {
            if let saved: Set<String> = try database.setting("calendarAllowedIDs") {
                selected = saved
                connected = true
            }
        } catch {
            issue = .failure(error.localizedDescription)
        }
    }

    var canRead: Bool { connected && authorized && !selected.isEmpty }

    func refresh() async {
        let revision = self.revision
        authorized = reader.authorized
        if connected, authorized {
            let options = await reader.calendars()
            guard revision == self.revision else { return }
            authorized = reader.authorized
            calendars = authorized ? options : []
        } else {
            calendars = []
        }
        if authorized {
            if case .denied = issue { issue = nil }
        } else if connected, issue == nil {
            issue = .denied("Calendars")
        }
    }

    func connect() async {
        guard !isConnecting else { return }
        isConnecting = true
        let revision = self.revision
        defer { isConnecting = false }
        do {
            if !reader.authorized {
                let granted = try await reader.requestAccess()
                guard revision == self.revision else { return }
                guard granted, reader.authorized else {
                    authorized = false
                    issue = .denied("Calendars")
                    return
                }
            }
            try Task.checkCancellation()
            if !connected { try setSelection([]) }
            await refresh()
        } catch is CancellationError {
            return
        } catch {
            if revision == self.revision { issue = .failure(error.localizedDescription) }
        }
    }

    func select(_ id: String, enabled: Bool) {
        guard connected, reader.authorized, calendars.contains(where: { $0.id == id }) else { return }
        var ids = selected
        if enabled { ids.insert(id) } else { ids.remove(id) }
        do { try setSelection(ids) }
        catch { issue = .failure(error.localizedDescription) }
    }

    func disconnect() {
        revision = UUID()
        connected = false
        selected = []
        calendars = []
        do {
            try database.disconnectCalendar()
            issue = nil
        } catch {
            issue = .failure(error.localizedDescription)
        }
    }

    private func setSelection(_ ids: Set<String>) throws {
        try database.set(ids, for: "calendarAllowedIDs")
        revision = UUID()
        selected = ids
        connected = true
        issue = nil
    }

    func scope() -> Scope? {
        guard canRead, reader.authorized else { return nil }
        return Scope(revision: revision, calendars: selected)
    }

    func read(_ details: String?, scope: Scope) async -> [String: Any] {
        struct Arguments: Decodable { let startDate: String; let endDate: String }
        guard self.scope() == scope else { return ["error": "Calendar access is unavailable for this message."] }
        guard let details, let arguments = try? JSONDecoder().decode(Arguments.self, from: Data(details.utf8)),
              let range = Self.dateRange(start: arguments.startDate, end: arguments.endDate) else {
            return ["error": "Use local dates (YYYY-MM-DD), with an exclusive end date 1–7 days after the start date."]
        }
        let events = await reader.events(in: range, calendars: scope.calendars)
        guard !Task.isCancelled, self.scope() == scope else { return ["error": "Calendar access was revoked."] }
        let permitted = events.filter { event in
            scope.calendars.contains(event.reference.calendarID) &&
            event.start < range.end && (event.end > range.start || event.start >= range.start)
        }
        let timestamps = ISO8601DateFormatter()
        timestamps.timeZone = .current
        timestamps.formatOptions = [.withInternetDateTime]
        do {
            let results = try database.recordCalendarSources(Array(permitted.prefix(20))).map { id, event in
                [
                    "title": event.title, "calendar": event.calendar,
                    "start": timestamps.string(from: event.start), "end": timestamps.string(from: event.end),
                    "allDay": event.allDay, "sourceURL": "fritz://calendar-event/\(id.uuidString.lowercased())",
                ] as [String: Any]
            }
            return ["events": results, "truncated": permitted.count > 20]
        } catch {
            return ["error": "Could not save Calendar source links: \(error.localizedDescription)"]
        }
    }

    func allows(_ reference: CalendarEventReference) -> Bool {
        scope()?.calendars.contains(reference.calendarID) == true
    }

    func openSource(_ id: UUID) async throws -> CalendarEventSource {
        guard let scope = scope(), let reference = try database.calendarSource(id),
              scope.calendars.contains(reference.calendarID) else {
            throw AgentFailure(message: "This Calendar source is unavailable. Check Calendar access in Fritz Settings.")
        }
        guard let event = await reader.event(reference), !Task.isCancelled, self.scope() == scope else {
            throw AgentFailure(message: "This Calendar event is unavailable or has changed.")
        }
        return event
    }

    private static func dateRange(start: String, end: String) -> DateInterval? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        guard let first = formatter.date(from: start), formatter.string(from: first) == start,
              let last = formatter.date(from: end), formatter.string(from: last) == end,
              last > first, let limit = calendar.date(byAdding: .day, value: 7, to: first), last <= limit else { return nil }
        return DateInterval(start: first, end: last)
    }
}
