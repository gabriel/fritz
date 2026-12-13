import Foundation
import Observation

struct InboxRequest: Identifiable, Codable {
    enum Status: String, Codable {
        case captured, pending, acting, interrupted, started, finished, declined, failed
        case monitoring, matched, paused

        var needsAttention: Bool {
            self == .captured || self == .pending || self == .interrupted || self == .matched || self == .paused
        }
    }

    let id: UUID
    var title: String
    let projectID: UUID?
    var threadID: UUID?
    let entryID: UUID?
    let approval: IntegrationApproval?
    var startedThreadID: UUID? = nil
    var status: Status
    var outcome: String? = nil
    var updated = Date()
    var snoozedUntil: Date?
    var condition: InboxCondition?
    var github: GitHubInboxAlert?
    var workflow: ItemWorkflow?
    var linearReceipt: LinearStore.WriteReceipt?

    var isSnoozed: Bool { status.needsAttention && snoozedUntil != nil }
    var needsAttention: Bool { status.needsAttention && !isSnoozed }

    var nextStep: String {
        switch status {
        case .monitoring: "Checking periodically"
        case .matched: "Condition met"
        case .paused: "Check paused"
        case .captured: "Saved"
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

    func watch(_ instruction: String, projectID: UUID?, workflow: ItemWorkflow) -> Bool {
        save(.init(id: UUID(), title: instruction, projectID: projectID, entryID: nil, approval: nil,
                   status: .monitoring, workflow: workflow))
    }

    func monitor(_ text: String, projectID: UUID?, condition: InboxCondition) -> Bool {
        save(.init(id: UUID(), title: text, projectID: projectID, entryID: nil, approval: nil,
                   status: .monitoring, condition: condition))
    }

    func beginDueCheck() -> InboxRequest? {
        let due = requests.filter { $0.status == .monitoring && ($0.condition?.nextCheck ?? .distantFuture) <= .now }
            .min { ($0.condition?.nextCheck ?? .distantFuture) < ($1.condition?.nextCheck ?? .distantFuture) }
        guard var row = due, var condition = row.condition else { return nil }
        // Reserve the next interval before spending a model turn. An interrupted
        // process or a failed completion write must not start a tight retry loop.
        row.updated = .now
        condition.nextCheck = row.updated.addingTimeInterval(Double(condition.minutes) * 60)
        row.condition = condition
        return save(row) ? row : nil
    }

    func recordCheck(_ original: InboxRequest, verdict: InboxVerdict?, error: String? = nil) -> Bool {
        guard var row = requests.first(where: { $0.id == original.id }), row.status == .monitoring,
              row.updated == original.updated, var condition = row.condition else { return false }
        row.updated = .now
        if let verdict {
            condition.observation = verdict.observation
            condition.nextCheck = row.updated.addingTimeInterval(Double(condition.minutes) * 60)
            row.status = verdict.matched ? .matched : .monitoring
            row.outcome = verdict.observation
        } else {
            row.status = .paused
            row.outcome = error
        }
        row.condition = condition
        return save(row)
    }

    func reconcileGitHub(accountID: Int?, inScope: Set<Int>, refreshed: Set<Int>,
                         alerts: [(GitHubInboxAlert, String)]) {
        guard isAvailable else { return }
        let active = requests.filter { $0.github?.active == true }
        var changes: [InboxRequest] = []
        for var row in active {
            guard let alert = row.github else { continue }
            let removed = alert.accountID != accountID || !inScope.contains(alert.repositoryID)
            let current = alerts.first { $0.0.matches(alert) }
            let ended = refreshed.contains(alert.repositoryID) && current == nil
            if !removed, !ended {
                if let (incoming, title) = current, row.title != title || alert != incoming {
                    row.title = title
                    row.github = incoming
                    changes.append(row)
                }
                continue
            }
            row.github?.active = false
            if row.status == .captured {
                row.status = .finished
                row.outcome = removed ? "GitHub monitoring stopped." : "This item no longer needs attention on GitHub."
                row.snoozedUntil = nil
                row.updated = .now
            }
            changes.append(row)
        }
        for (alert, title) in alerts where !active.contains(where: { $0.github?.matches(alert) == true }) {
            changes.append(.init(id: UUID(), title: title, projectID: nil, entryID: nil, approval: nil,
                                 status: .captured, github: alert))
        }
        guard !changes.isEmpty else { return }
        do {
            try database.saveInboxRequests(changes)
            let changedIDs = Set(changes.map(\.id))
            requests = (requests.filter { !changedIDs.contains($0.id) } + changes).sorted { $0.updated > $1.updated }
        } catch { self.error = error.localizedDescription }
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

    func completeApproval(_ id: UUID, result: [String: Any]) {
        guard let request = requests.first(where: { $0.id == id }), request.status == .acting else { return }
        let failure = result["error"] as? String
        var receipt: LinearStore.WriteReceipt?
        if failure == nil, request.approval?.linearTarget != nil, let resource = result["id"] as? String {
            receipt = .init(id: resource, identifier: result["identifier"] as? String,
                            url: (result["url"] as? String).flatMap(URL.init(string:)))
        }
        update(id, status: failure == nil ? .finished : .failed, outcome: failure, linearReceipt: receipt)
    }

    @discardableResult
    func update(_ id: UUID, status: InboxRequest.Status, outcome: String? = nil, threadID: UUID? = nil,
                linearReceipt: LinearStore.WriteReceipt? = nil) -> Bool {
        guard var request = requests.first(where: { $0.id == id }) else { return false }
        if status == .monitoring { request.condition?.nextCheck = .now }
        if let linearReceipt { request.linearReceipt = linearReceipt }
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
