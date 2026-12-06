import Foundation
import Fritz
import Observation

struct SectionWatch: Codable {
    let url: URL
    let heading: String
    let minutes: Int
    var baseline: String
    var nextCheck: Date
    var issue: String?
}

struct InboxRequest: Identifiable, Codable {
    enum Status: String, Codable {
        case captured, pending, acting, interrupted, started, finished, declined, failed
        case watching, watchPaused, sectionChanged

        var needsAttention: Bool {
            self == .sectionChanged || self == .captured || self == .pending || self == .interrupted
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

    var watch: SectionWatch?
    var sourceWatchID: UUID?

    var isSnoozed: Bool { status.needsAttention && snoozedUntil != nil }
    var needsAttention: Bool { (status.needsAttention && !isSnoozed) || (status == .watching && watch?.issue != nil) }

    var nextStep: String {
        switch status {
        case .watching: watch?.issue == nil ? "Watching" : "Check failed"
        case .watchPaused: "Paused"
        case .sectionChanged: "Review change"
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

    private let agent: AgentClient
    @ObservationIgnored private var scheduler: Task<Void, Never>?
    private(set) var checkingID: UUID?
    private var shuttingDown = false

    init(database: AppDatabase, agent: AgentClient) { self.database = database; self.agent = agent }

    func startScheduler() {
        guard !shuttingDown, scheduler == nil, requests.contains(where: { $0.status == .watching }) else { return }
        scheduler = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                guard self.requests.contains(where: { $0.status == .watching }) else {
                    self.scheduler = nil
                    return
                }
                if self.agent.isRunning, let due = self.requests.last(where: {
                    $0.status == .watching && ($0.watch?.nextCheck ?? .distantFuture) <= .now
                }) { await self.check(due.id) }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }

    func shutdown() {
        shuttingDown = true
        scheduler?.cancel()
        scheduler = nil
    }

    func preview(url: URL, heading: String) async throws -> SectionReading {
        try await SectionReader(url: url).read(heading: heading, agent: agent)
    }

    func startWatch(_ watch: SectionWatch, projectID: UUID?) -> Bool {
        save(.init(id: UUID(), title: watch.heading, projectID: projectID, entryID: nil,
                   approval: nil, status: .watching, watch: watch))
    }

    func check(_ id: UUID) async {
        guard checkingID == nil, var row = requests.first(where: { $0.id == id && $0.status == .watching }),
              var watch = row.watch else { return }
        checkingID = id
        defer { checkingID = nil }
        let revision = row.updated
        var change: InboxRequest?
        do {
            let reading = try await preview(url: watch.url, heading: watch.heading)
            if reading.text != watch.baseline {
                change = .init(id: UUID(), title: "Changed: " + watch.heading, projectID: row.projectID,
                               entryID: nil, approval: nil, status: .sectionChanged,
                               outcome: "\(watch.url.absoluteString)\n\nBefore\n\(watch.baseline)\n\nAfter\n\(reading.text)",
                               sourceWatchID: id)
            }
            watch.baseline = reading.text
            watch.issue = nil
        } catch { watch.issue = error.localizedDescription }
        guard !shuttingDown, !Task.isCancelled, requests.contains(where: { $0.id == id && $0.status == .watching && $0.updated == revision }) else { return }
        row.updated = .now
        watch.nextCheck = row.updated.addingTimeInterval(Double(watch.minutes) * 60)
        row.watch = watch
        do {
            try database.saveWatchCheck(row, change: change)
            publish(row)
            if let change { publish(change) }
        } catch { self.error = error.localizedDescription }
    }

    func restore() {
        do {
            requests = try database.loadInbox()
            isAvailable = true
            wakeDueRequests()
            startScheduler()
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
        if request.status != .sectionChanged || outcome != nil { request.outcome = outcome }
        request.status = status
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
        if request.status == .watching { startScheduler() }
    }
}
