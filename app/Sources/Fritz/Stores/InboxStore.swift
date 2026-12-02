import Foundation
import Observation

struct InboxRequest: Identifiable, Codable {
    enum Status: String, Codable {
        case captured, pending, acting, interrupted, started, finished, declined, failed

        var needsAttention: Bool {
            self == .captured || self == .pending || self == .interrupted
        }
    }

    let id: UUID
    let title: String
    let projectID: UUID?
    var threadID: UUID?
    let entryID: UUID?
    let approval: IntegrationApproval?
    var startedThreadID: UUID? = nil
    var status: Status
    var outcome: String? = nil
    var updated = Date()
    var snoozedUntil: Date?

    var isSnoozed: Bool { status.needsAttention && snoozedUntil != nil }
    var needsAttention: Bool { status.needsAttention && !isSnoozed }

    var nextStep: String {
        switch status {
        case .captured: "Start in Chat"
        case .pending: approval?.reviewLabel ?? "Review"
        case .acting: "In progress"
        case .interrupted: "Review again in Chat"
        case .started: "Started"
        case .finished: "Completed"
        case .declined: "Declined"
        case .failed: "Action failed"
        }
    }
}

@MainActor @Observable final class InboxStore {
    private let database: AppDatabase
    private(set) var requests: [InboxRequest] = []
    private(set) var isAvailable = false
    var error: String?

    init(database: AppDatabase) { self.database = database }

    func restore() {
        do {
            requests = try database.loadInbox()
            isAvailable = true
            wakeDueRequests()
        } catch {
            self.error = error.localizedDescription
        }
    }

    var attentionCount: Int { requests.count(where: \.needsAttention) }

    func snooze(_ id: UUID, until date: Date?) {
        guard var request = requests.first(where: { $0.id == id }), request.status.needsAttention else { return }
        request.snoozedUntil = date
        save(request)
    }

    func wakeDueRequests() {
        for request in requests {
            if request.isSnoozed, let until = request.snoozedUntil, until <= .now {
                snooze(request.id, until: nil)
            }
        }
    }

    @discardableResult
    func capture(_ text: String, projectID: UUID?, threadID: UUID? = nil, entryID: UUID? = nil, id: UUID = UUID()) -> Bool {
        save(.init(id: id, title: text, projectID: projectID, threadID: threadID,
                   entryID: entryID, approval: nil, status: .captured))
    }

    @discardableResult
    func propose(_ approval: IntegrationApproval, projectID: UUID?, threadID: UUID, entryID: UUID) -> Bool {
        save(.init(id: approval.id, title: approval.content, projectID: projectID,
                   threadID: threadID, entryID: entryID, approval: approval, status: .pending))
    }

    @discardableResult
    func update(_ id: UUID, status: InboxRequest.Status, outcome: String? = nil, threadID: UUID? = nil) -> Bool {
        guard var request = requests.first(where: { $0.id == id }) else { return false }
        request.status = status
        request.outcome = outcome
        if !status.needsAttention { request.snoozedUntil = nil }
        if let threadID { request.startedThreadID = threadID }
        request.updated = .now
        return save(request)
    }

    @discardableResult
    private func save(_ request: InboxRequest) -> Bool {
        guard isAvailable else { return false }
        do {
            try database.saveInboxRequest(request)
            publish(request)
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func publish(_ request: InboxRequest) {
        requests.removeAll { $0.id == request.id }
        requests.insert(request, at: 0)
    }
}
