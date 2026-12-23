import Fritz
import SwiftUI
import XCTest
@testable import FritzApp

@MainActor final class OrchestrationTests: XCTestCase {
    private let plan = #"[{"id":"events","source":"calendar","depends_on":[]},{"id":"compare","source":"none","depends_on":["events"]}]"#

    private func route(success: Bool? = nil) -> ChatToolActivity {
        ChatToolActivity(id: "route", name: "route_workers", summary: "Routing",
                         arguments: #"{"plan":\#(plan)}"#, success: success)
    }

    private func worker(_ id: String, fixed: Bool = false, blocked: Bool = false, success: Bool? = nil) -> ChatToolActivity {
        let arguments = #"""
        {"workerId":"\#(id)","role":"default","provider":"ollama","modelId":"local",
         "blocked":\#(blocked),"plan":\#(fixed ? plan : "null")}
        """#
        return ChatToolActivity(id: id, name: "run_workers", summary: "Worker", arguments: arguments, success: success)
    }

    func testLivePlanKeepsWorkersAndReadsBeyondRecentActivityLimit() {
        var activities = [ChatToolActivity]()
        func work() -> ChatOrchestration {
            ChatOrchestration(activities: activities, isActive: true, wasStopped: false)
        }
        activities.updateLiveActivity(route())
        XCTAssertEqual(work().workers.map(\.status), [.queued, .queued])
        activities.updateLiveActivity(route(success: true))
        activities.updateLiveActivity(worker("events"))
        for index in 1...8 {
            activities.updateLiveActivity(ChatToolActivity(id: "other\(index)", name: "search_web", summary: "Search",
                arguments: "Private query", result: "Private result", success: true))
        }
        activities.updateLiveActivity(ChatToolActivity(id: "read", name: "worker_read", summary: "Read",
            arguments: #"{"workerId":"events","tool":"read_calendar_events"}"#, success: true))
        XCTAssertEqual(work().routing?.success, true)
        XCTAssertEqual(work().workers.map(\.status), [.running, .queued])
        XCTAssertEqual(work().workers.first?.reads.map(\.id), ["read"])
        XCTAssertEqual(work().other.count, 6)
        XCTAssertTrue(activities.allSatisfy { $0.arguments.isEmpty && $0.result == nil })

        activities.updateLiveActivity(worker("events", success: false))
        activities.updateLiveActivity(worker("compare", blocked: true, success: false))
        XCTAssertEqual(work().workers.map(\.status), [.failed, .blocked])
        XCTAssertEqual(work().workers.last?.task.dependsOn, ["events"])
    }

    func testMonitorLaysOutExpandedPlanAtNarrowAndRegularWidths() {
        let records = [route(success: true), worker("events"), worker("compare", blocked: true, success: false)]
        let work = ChatOrchestration(activities: records.map(\.displaySummary), isActive: true, wasStopped: false)
        for scheme in [ColorScheme.light, .dark] {
            func height(width: CGFloat) -> CGFloat {
                let view = ChatOrchestrationView(work: work) { _ in EmptyView() }
                    .environment(\.colorScheme, scheme)
                    .frame(width: width)
                return NSHostingView(rootView: view).fittingSize.height
            }
            let regular = height(width: 620)
            XCTAssertGreaterThan(regular, 80, "The expanded monitor must include routing and both worker rows")
            XCTAssertGreaterThanOrEqual(height(width: 300), regular)
        }
    }

    func testIncompleteEvidenceIsDistinctFromFailure() {
        var activity = worker("events", fixed: true, success: false)
        activity.events = [.init(callID: activity.id, kind: .finished(false), outcome: .insufficientEvidence, corrected: true)]
        let work = ChatOrchestration(activities: [activity.displaySummary], isActive: false, wasStopped: false)
        XCTAssertEqual(work.workers.first?.status, .insufficientEvidence)
        XCTAssertEqual(work.timeline.first?.event.label, "Insufficient evidence · Corrective attempt")
        activity.events[0].outcome = .partial
        XCTAssertEqual(work.status(of: activity), .partial)
    }

    func testRoutingFailureAndLegacyActivity() {
        let old = ChatToolActivity(id: "old", name: "run_workers", summary: "Worker · test", arguments: "{}")
        let work = ChatOrchestration(activities: [old.displaySummary, route(success: false).displaySummary],
                                     isActive: false, wasStopped: false)
        XCTAssertEqual(work.workers.map(\.status), [.skipped, .skipped])
        XCTAssertEqual(work.other.map(\.id), ["old"])
    }

    func testFixedPlanReopensWithoutLeavingUnfinishedWorkersRunning() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = ChatRepository(directory: root)
        let thread = try await repository.createTestChat()
        let turn = UUID()
        let model = ChatModelOption(connection: ProviderConnection(name: "Fixture", provider: .ollama, modelID: "local"))
        _ = try await repository.beginTurn(thread: thread, turn: turn, prompt: "Check", preferences: .init(), model: model)
        try await repository.checkpoint(turn: turn, text: "", tool: worker("events", fixed: true))
        try await repository.recordEvent(.init(callID: "events", kind: .usage(model: "local", tokens: 42, costUSD: nil)), turn: turn)
        try await repository.checkpoint(turn: turn, text: "", tool: worker("events", fixed: true, success: true))
        try await repository.checkpoint(turn: turn, text: "", tool: worker("compare"),
            terminal: TurnMetadata(complete: false, provider: model.provider, modelID: model.modelID))

        let reopened = ChatRepository(directory: root)
        let saved = try await reopened.tools(turn)
        let page = try await reopened.work(thread)
        XCTAssertEqual(page.tasks.map(\.title), ["Check", "events · Calendar", "compare · Analysis"])
        XCTAssertEqual(page.tasks.map(\.detail), ["Interrupted", "Completed", "Interrupted"])
        let work = ChatOrchestration(activities: saved, isActive: false, wasStopped: false)
        XCTAssertEqual(work.timeline.count, 4)
        XCTAssertEqual(work.timeline[1].event.label, "local · 42 tokens")
        XCTAssertNotNil(work.timeline.first?.event.start?.plan)
        XCTAssertNil(work.routing)
        XCTAssertEqual(work.workers.map(\.id), ["events", "compare"])
        XCTAssertEqual(work.workers.first?.assignment?.modelId, "local")
        XCTAssertEqual(work.workers.map(\.status), [.completed, .interrupted])
        let stopped = ChatOrchestration(activities: saved, isActive: false, wasStopped: true)
        XCTAssertEqual(stopped.workers.map(\.status), [.completed, .stopped])
    }
}
