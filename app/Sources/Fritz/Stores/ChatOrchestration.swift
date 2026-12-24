import Foundation

/// The harness attaches the validated queue to the first routing or worker record.
/// Older records and invalid plans stay in the ordinary activity list.
enum WorkerEvent: Codable, Equatable, Sendable {
    struct Task: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let source: String
        let dependsOn: [String]
    }

    struct Assignment: Codable, Equatable, Sendable {
        let plan: [Task]?
        let workerId: String
        let role: String
        var roleName: String {
            switch role {
            case "default": "Worker"
            default: role.capitalized
            }
        }
        let modelId: String
        let provider: String
        let blocked: Bool
        let reason: String?
        let inputBudget: UInt64?
        let inputRate: Double?
    }

    struct Read: Codable, Equatable, Sendable {
        let workerId: String
        let tool: String
    }

    case routing([Task])
    case worker(Assignment)
    case read(Read)

    init?(name: String, arguments: String) {
        struct Routing: Decodable { let plan: [Task] }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            switch name {
            case "route_workers": self = .routing(try decoder.decode(Routing.self, from: Data(arguments.utf8)).plan)
            case "run_workers": self = .worker(try decoder.decode(Assignment.self, from: Data(arguments.utf8)))
            case "worker_read": self = .read(try decoder.decode(Read.self, from: Data(arguments.utf8)))
            default: return nil
            }
        } catch { return nil }
    }

    var plan: [Task]? {
        switch self {
        case .routing(let tasks): tasks
        case .worker(let worker): worker.plan
        case .read: nil
        }
    }
}

/// Only typed metadata can enter the journal. Never persist tool bodies here.
struct ExecutionEvent: Codable, Equatable, Identifiable, Sendable {
    enum Kind: Codable, Equatable, Sendable {
        case started(WorkerEvent)
        case finished(Bool)
        case usage(model: String, tokens: UInt64?, costUSD: Double?)
        /// Dated when the response began. Saved once, with the call that carries the plan.
        case turnStarted
    }

    enum Outcome: String, Codable, Sendable {
        case completed, partial, failed, blocked
        case insufficientEvidence = "insufficient_evidence"

        var status: ChatOrchestration.Status {
            switch self {
            case .completed: .completed
            case .failed: .failed
            case .partial: .partial
            case .blocked: .notStarted
            case .insufficientEvidence: .insufficientEvidence
            }
        }
    }

    var id = UUID()
    var date = Date()
    let callID: String
    let kind: Kind
    var outcome: Outcome?
    var corrected: Bool?

    /// Kinds added after version 1 use a new version so earlier readers skip them.
    var version: Int64 { kind == .turnStarted ? 2 : 1 }

    var start: WorkerEvent? {
        if case .started(let event) = kind { return event }
        return nil
    }

    var label: String {
        switch kind {
        case .started(.routing): return "Routing started"
        case .started(.worker(let target)): return "\(target.workerId) · \(target.modelId)"
        case .started(.read(let read)): return "\(read.workerId) · \(read.tool)"
        case .finished(let ok):
            let result = outcome?.status.label ?? (ok ? "Completed" : "Failed")
            return corrected == true ? "\(result) · Corrective attempt" : result
        case let .usage(model, tokens, cost):
            let count = tokens.map { "\($0) tokens" } ?? "Usage unavailable"
            return "\(model) · \(count)" + (cost.map { String(format: " · $%.6f", $0) } ?? "")
        case .turnStarted: return "Response started"
        }
    }
}

struct ChatOrchestration {
    /// Raw values are saved with the reply. Change the label, not the case name.
    enum Status: String, Codable, Sendable {
        case queued, running, completed, failed, notStarted, stopped, interrupted, partial, insufficientEvidence

        /// A value saved by a later version must not make the whole chat unreadable.
        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Self(rawValue: raw) ?? .interrupted
        }

        var label: String {
            switch self {
            case .queued: "Queued"
            case .running: "Running"
            case .completed: "Completed"
            case .failed: "Failed"
            case .notStarted: "Not started"
            case .stopped: "Stopped"
            case .interrupted: "Interrupted"
            case .partial: "Partial"
            case .insufficientEvidence: "Insufficient evidence"
            }
        }

        var symbol: String {
            switch self {
            case .queued: "clock"
            case .running: "arrow.triangle.2.circlepath"
            case .completed: "checkmark"
            case .partial: "circle.lefthalf.filled"
            case .insufficientEvidence: "questionmark.circle"
            case .failed: "exclamationmark.triangle"
            case .notStarted: "minus.circle"
            case .stopped, .interrupted: "stop.circle"
            }
        }

        var needsAttention: Bool { [.failed, .partial, .insufficientEvidence].contains(self) }
    }

    struct Worker: Identifiable {
        let task: WorkerEvent.Task
        var id: String { task.id }
        var assignment: WorkerEvent.Assignment?
        var activity: ChatToolActivity?
        var reads: [ChatToolActivity] = []
        var status: Status
    }

    struct Line: Identifiable {
        let event: ExecutionEvent
        let subject: String
        var id: UUID { event.id }
    }

    let timeline: [Line]
    private let unfinished: Status
    private(set) var routing: ChatToolActivity?
    private(set) var workers: [Worker] = []
    private(set) var other: [ChatToolActivity] = []

    func status(of activity: ChatToolActivity) -> Status {
        if case .worker(let assignment) = activity.workerEvent, assignment.blocked { return .notStarted }
        if let outcome = activity.events.last?.outcome { return outcome.status }
        if let success = activity.success { return success ? .completed : .failed }
        return unfinished
    }

    init(activities: [ChatToolActivity], isActive: Bool, wasStopped: Bool) {
        timeline = activities.flatMap { activity in
            activity.events.map { Line(event: $0, subject: activity.summary) }
        }.sorted { $0.event.date < $1.event.date }
        unfinished = isActive ? .running : (wasStopped ? .stopped : .interrupted)
        guard let tasks = activities.lazy.compactMap({ $0.workerEvent?.plan }).first,
              (1...4).contains(tasks.count), Set(tasks.map(\.id)).count == tasks.count else {
            other = activities
            return
        }
        workers = tasks.map { Worker(task: $0, status: isActive ? .queued : unfinished) }
        for activity in activities {
            switch activity.workerEvent {
            case .routing:
                routing = activity
                if activity.success == false {
                    for index in workers.indices { workers[index].status = .notStarted }
                }
            case .worker(let assignment):
                guard let index = workers.firstIndex(where: { $0.id == assignment.workerId }) else {
                    other.append(activity)
                    continue
                }
                workers[index].assignment = assignment
                workers[index].activity = activity
                workers[index].status = status(of: activity)
            case .read(let read):
                guard let index = workers.firstIndex(where: { $0.id == read.workerId }) else {
                    other.append(activity)
                    continue
                }
                workers[index].reads.append(activity)
            case nil:
                other.append(activity)
            }
        }
    }
}
