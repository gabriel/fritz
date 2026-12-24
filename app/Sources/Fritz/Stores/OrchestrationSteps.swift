import Foundation
import Fritz
import FritzUI

/// The run as ordered steps, derived only from journal events and the reply's outcome.
extension ChatOrchestration {
    /// What the reply knows about its own response.
    struct Turn: Equatable, Sendable {
        var model: String?
        var isActive = false
        var isComplete = false
        var wasStopped = false
        var didFail = false
        var elapsed: TimeInterval?
    }

    struct Read: Equatable, Identifiable, Sendable {
        let id: String
        let title: String
        let status: Status
        let start: Date?
        let end: Date?
    }

    struct Step: Equatable, Identifiable, Sendable {
        enum Kind: String, Codable, Sendable { case plan, route, task, answer }

        let id: String
        let kind: Kind
        let title: String
        var status: Status
        var start: Date?
        var end: Date?
        /// Steps that finish first. Tasks list their dependencies.
        var needs: [String] = []
        /// Longest dependency chain before a task.
        var column = 0
        var source: String?
        var model: String?
        var role: String?
        var reason: String?
        var reads: [Read] = []
        var tokens: UInt64?
        var costUSD: Double?
        var corrected = false
        var activityID: String?
    }

    /// Enough to draw a finished run's collapsed line without loading its events.
    struct Summary: Codable, Equatable, Sendable {
        struct Step: Codable, Equatable, Sendable {
            let kind: ChatOrchestration.Step.Kind
            let status: Status
        }

        let steps: [Step]
    }

    func steps(in turn: Turn) -> [Step] {
        guard !workers.isEmpty else { return [] }
        let events = timeline.map(\.event)
        let started = events.first { $0.kind == .turnStarted }?.date
        let ended = turn.isActive ? nil : started.flatMap { start in turn.elapsed.map { start + $0 } }

        var plan = Step(id: "plan", kind: .plan, title: "Plan", status: .completed, model: turn.model)
        if let started {
            plan.start = started
            plan.end = events.first { $0.kind != .turnStarted }?.date
        }
        var steps = [plan]
        if let routing {
            var route = Step(id: "route", kind: .route, title: "Route", status: status(of: routing), needs: ["plan"])
            route.record(routing, ended: ended)
            route.role = "Decision"
            steps.append(route)
        }

        let entry = steps[steps.count - 1].id
        let ids = Dictionary(uniqueKeysWithValues: workers.enumerated().map { ($1.id, "task/\($0)") })
        var columns: [String: Int] = [:]
        for worker in workers {
            let column = worker.task.dependsOn.compactMap { columns[$0] }.max().map { $0 + 1 } ?? 0
            columns[worker.id] = column
            var task = Step(id: ids[worker.id]!, kind: .task, title: worker.id, status: worker.status, column: column)
            let needs = worker.task.dependsOn.compactMap { ids[$0] }
            task.needs = needs.isEmpty ? [entry] : needs
            task.source = worker.task.source
            if let activity = worker.activity { task.record(activity, ended: ended) }
            if let assignment = worker.assignment, !assignment.blocked {
                task.model = assignment.modelId
                task.role = assignment.roleName
                task.reason = assignment.reason
            } else {
                // A skipped task has a paired start and finish but never ran.
                task.start = nil
                task.end = nil
            }
            task.reads = worker.reads.map { read in
                let title = if case .read(let event) = read.workerEvent {
                    event.tool.replacingOccurrences(of: "_", with: " ").capitalized
                } else { read.summary }
                return Read(id: read.id, title: title, status: status(of: read),
                            start: read.events.first?.date, end: read.finished ?? ended)
            }
            steps.append(task)
        }

        let settled = routing?.success == false || workers.allSatisfy { $0.activity?.success != nil }
        var answer = Step(id: "answer", kind: .answer, title: "Answer", status: .queued, model: turn.model)
        let needed = Set(steps.flatMap(\.needs))
        answer.needs = steps.filter { $0.kind == .task && !needed.contains($0.id) }.map(\.id)
        if turn.isActive {
            answer.status = settled ? .running : .queued
        } else if !settled {
            answer.status = .notStarted
        } else if turn.isComplete {
            answer.status = .completed
        } else {
            answer.status = turn.wasStopped ? .stopped : turn.didFail ? .failed : .interrupted
        }
        if settled, started != nil {
            answer.start = events.last { if case .finished = $0.kind { true } else { false } }?.date
            answer.end = ended
        }
        return steps + [answer]
    }
}

private extension ChatToolActivity {
    var finished: Date? {
        events.last { if case .finished = $0.kind { true } else { false } }?.date
    }
}

private extension ChatOrchestration.Step {
    mutating func record(_ activity: ChatToolActivity, ended: Date?) {
        activityID = activity.id
        start = activity.events.first { $0.start != nil }?.date
        end = activity.finished ?? ended
        corrected = activity.events.last?.corrected == true
        let usage = activity.events.compactMap { event -> (model: String, tokens: UInt64?, cost: Double?)? in
            if case let .usage(model, tokens, cost) = event.kind { return (model, tokens, cost) }
            return nil
        }
        guard !usage.isEmpty else { return }
        model = usage.last?.model
        let known = usage.compactMap(\.tokens)
        tokens = known.isEmpty ? nil : known.reduce(0, +)
        let costs = usage.compactMap(\.cost)
        costUSD = costs.count == usage.count ? costs.reduce(0, +) : nil
    }
}

extension ChatOrchestration.Step {
    var isSettled: Bool { status != .queued && status != .running }

    /// Never ran, or has not run yet.
    var isPending: Bool { status == .queued || status == .notStarted }

    var shortModel: String? { model.map { ChatModelOption.orchestrationName($0) } }

    var sourceName: String? {
        guard let source else { return nil }
        return source == "none" ? "Analysis" : source.capitalized
    }

    /// Running steps count up to `now`. A step without an end that is not running, such as one
    /// left open by a crash, has no duration rather than a false one.
    func duration(at now: Date) -> TimeInterval? {
        guard let start else { return nil }
        if let end { return max(0, end.timeIntervalSince(start)) }
        return status == .running ? max(0, now.timeIntervalSince(start)) : nil
    }
}

extension ChatOrchestration.Summary {
    /// Stands in for the full steps, with the same identities, until events load.
    var placeholders: [ChatOrchestration.Step] {
        var task = -1
        return steps.map { step in
            if step.kind == .task { task += 1 }
            let id = step.kind == .task ? "task/\(task)" : step.kind.rawValue
            return .init(id: id, kind: step.kind, title: "", status: step.status)
        }
    }
}

extension [ChatOrchestration.Step] {
    var summary: ChatOrchestration.Summary { .init(steps: map { .init(kind: $0.kind, status: $0.status) }) }

    /// The header line: what is happening now, or how the run ended.
    var headline: String {
        let running = filter { $0.status == .running }
        if running.contains(where: { $0.kind == .route }) { return "Choosing models" }
        if running.contains(where: { $0.kind == .answer }) { return "Writing answer" }
        if !running.isEmpty { return "Running \(running.map(\.title).formatted(.list(type: .and)))" }
        if contains(where: { $0.status == .queued }) { return "Working" }
        if contains(where: { $0.kind == .route && $0.status == .failed }) { return "Routing failed" }

        let tasks = filter { $0.kind == .task }
        func count(_ status: ChatOrchestration.Status) -> Int { tasks.count { $0.status == status } }
        var parts = ["\(count(.completed)) of \(tasks.count) completed"]
        for status in [ChatOrchestration.Status.failed, .partial, .insufficientEvidence, .notStarted] where count(status) > 0 {
            parts.append("\(count(status)) \(status.label.lowercased())")
        }
        let ending = [ChatOrchestration.Status.stopped, .interrupted].first { status in contains { $0.status == status } }
        return ([ending?.label].compactMap { $0 } + parts).joined(separator: " · ")
    }

    /// Why a step has not run, naming the tasks it still needs.
    func waitingReason(for step: ChatOrchestration.Step) -> String? {
        let needed = filter { step.needs.contains($0.id) }
        switch step.status {
        case .queued:
            let open = needed.filter { !$0.isSettled }.map(\.title)
            return open.isEmpty ? "Waiting for a slot" : "Needs \(open.formatted(.list(type: .and)))"
        case .notStarted:
            let missing = needed.filter { $0.isSettled && $0.status != .completed }.map(\.title)
            return missing.isEmpty ? nil : "Needs \(missing.formatted(.list(type: .and)))"
        default: return nil
        }
    }

    /// The step whose finish let this one start. The scheduler only starts work
    /// when something else finishes, so the latest earlier finish is the cause.
    func trigger(of step: ChatOrchestration.Step) -> ChatOrchestration.Step? {
        guard let start = step.start else { return nil }
        return filter { $0.id != step.id && $0.end.map { $0 <= start } == true }.max { $0.end! < $1.end! }
    }
}

extension ChatMessage {
    func orchestrationTurn(isActive: Bool, modelName: String? = nil) -> ChatOrchestration.Turn {
        .init(model: usageSummary?.modelName ?? modelName, isActive: isActive, isComplete: isComplete && !isActive,
              wasStopped: wasStoppedByUser, didFail: failureMessage != nil, elapsed: isActive ? nil : elapsedTime)
    }
}
