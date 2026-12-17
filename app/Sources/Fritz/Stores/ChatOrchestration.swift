import Foundation

/// The harness attaches the validated queue to the first routing or worker record.
/// Older records and invalid plans stay in the ordinary activity list.
enum WorkerEvent: Sendable {
    struct Task: Decodable, Identifiable, Sendable {
        let id: String
        let source: String
        let dependsOn: [String]
    }

    struct Assignment: Decodable, Sendable {
        let plan: [Task]?
        let workerId: String
        let role: String
        let modelId: String
        let provider: String
        let blocked: Bool
    }

    struct Read: Decodable, Sendable {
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

struct ChatOrchestration {
    enum Status: String {
        case queued = "Queued", running = "Running", completed = "Completed"
        case failed = "Failed", blocked = "Blocked", stopped = "Stopped", interrupted = "Interrupted"
        case skipped = "Not started"
    }

    struct Worker: Identifiable {
        let task: WorkerEvent.Task
        var id: String { task.id }
        var assignment: WorkerEvent.Assignment?
        var activity: ChatToolActivity?
        var reads: [ChatToolActivity] = []
        var status: Status
    }

    private let unfinished: Status
    private(set) var routing: ChatToolActivity?
    private(set) var workers: [Worker] = []
    private(set) var other: [ChatToolActivity] = []

    func status(of activity: ChatToolActivity) -> Status {
        if case .worker(let assignment) = activity.workerEvent, assignment.blocked { return .blocked }
        if let success = activity.success { return success ? .completed : .failed }
        return unfinished
    }

    init(activities: [ChatToolActivity], isActive: Bool, wasStopped: Bool) {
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
                    for index in workers.indices { workers[index].status = .skipped }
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
