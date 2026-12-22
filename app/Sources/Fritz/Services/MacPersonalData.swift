import AppKit
import Contacts
import EventKit
import Foundation
import Fritz

actor MacPersonalData {
    struct Contact: Codable, Sendable {
        let name: String
        let emails: [String]
    }

    struct Reminder: Codable, Sendable {
        let title: String
        let list: String
        let dueDate: String?
    }

    struct ReminderList: Equatable, Sendable {
        let id: String
        let title: String
    }

    private let reminders = EKEventStore()
    private let contacts = CNContactStore()

    func requestContacts() async throws -> Bool {
        do { return try await contacts.requestAccess(for: .contacts) && Self.contactsAllowed }
        catch where CNContactStore.authorizationStatus(for: .contacts) == .denied { return false }
    }

    func requestReminders() async throws -> Bool {
        do { return try await reminders.requestFullAccessToReminders() && Self.remindersAllowed }
        catch where EKEventStore.authorizationStatus(for: .reminder) == .denied { return false }
    }

    static var contactsAllowed: Bool {
        CNContactStore.authorizationStatus(for: .contacts) == .authorized
    }

    static var remindersAllowed: Bool {
        EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
    }

    func findContacts(_ name: String) throws -> [Contact] {
        guard Self.contactsAllowed else { throw AgentFailure(message: "Contacts access is unavailable.") }
        let fetch = CNContactFetchRequest(keysToFetch: [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName), CNContactEmailAddressesKey as CNKeyDescriptor,
        ])
        fetch.predicate = CNContact.predicateForContacts(matchingName: name)
        var results: [Contact] = []
        try contacts.enumerateContacts(with: fetch) { contact, stop in
            if let name = CNContactFormatter.string(from: contact, style: .fullName) {
                results.append(Contact(name: String(name.prefix(160)),
                                       emails: contact.emailAddresses.prefix(4).map { String(($0.value as String).prefix(254)) }))
            }
            if results.count == 10 { stop.pointee = true }
        }
        return results
    }

    func listReminders(list: String?, dueBy: Date?) async throws -> [Reminder] {
        guard Self.remindersAllowed else { throw AgentFailure(message: "Reminders access is unavailable.") }
        let calendars = try list.map { name in [try findList(name)] }
        let predicate = reminders.predicateForIncompleteReminders(withDueDateStarting: nil, ending: dueBy, calendars: calendars)
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<[Reminder], Never>) in
            reminders.fetchReminders(matching: predicate) { items in
                let ordered = (items ?? []).sorted {
                    ($0.dueDateComponents?.date ?? .distantFuture) < ($1.dueDateComponents?.date ?? .distantFuture)
                }
                let records = ordered.prefix(20).map { item in
                    Reminder(title: String((item.title ?? "").prefix(240)), list: String(item.calendar.title.prefix(120)),
                             dueDate: item.dueDateComponents?.date.map { ISO8601DateFormatter().string(from: $0) })
                }
                continuation.resume(returning: records)
            }
        }
        try Task.checkCancellation()
        guard Self.remindersAllowed else { throw AgentFailure(message: "Reminders access was revoked.") }
        return result
    }

    func reminderList(_ name: String?) throws -> ReminderList {
        guard Self.remindersAllowed else { throw AgentFailure(message: "Reminders access is unavailable.") }
        let selected = try name.map(findList) ?? reminders.defaultCalendarForNewReminders()
        guard let selected, selected.allowsContentModifications else {
            throw AgentFailure(message: "Choose a writable list in Apple Reminders.")
        }
        return ReminderList(id: selected.calendarIdentifier, title: selected.title)
    }

    func createReminder(title: String, list: ReminderList, dueDate: Date?) throws {
        try Task.checkCancellation()
        guard Self.remindersAllowed,
              let calendar = reminders.calendar(withIdentifier: list.id), calendar.title == list.title,
              calendar.allowsContentModifications else {
            throw AgentFailure(message: "Reminders permission or the selected list changed.")
        }
        let item = EKReminder(eventStore: reminders)
        item.calendar = calendar
        item.title = title
        item.dueDateComponents = dueDate.map { Calendar.current.dateComponents([.year, .month, .day], from: $0) }
        try reminders.save(item, commit: true)
    }

    private func findList(_ title: String) throws -> EKCalendar {
        let matches = reminders.calendars(for: .reminder).filter { $0.title.caseInsensitiveCompare(title) == .orderedSame }
        guard matches.count == 1, let list = matches.first else {
            throw AgentFailure(message: "Choose an Apple Reminders list with a unique name.")
        }
        return list
    }

    nonisolated static func localDate(_ value: String) throws -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        guard value.utf8.count == 10, let date = formatter.date(from: value), formatter.string(from: date) == value else {
            throw AgentFailure(message: "Use a valid local date in YYYY-MM-DD.")
        }
        return date
    }
}
