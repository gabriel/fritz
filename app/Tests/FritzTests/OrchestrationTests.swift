import Fritz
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
        XCTAssertEqual(work().workers.map(\.status), [.failed, .notStarted])
        XCTAssertEqual(work().workers.last?.task.dependsOn, ["events"])
    }

    func testFinishedRunShowsWhenWhyAndHowEachStepEnded() throws {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        func finished(_ activity: ChatToolActivity, from began: TimeInterval, to ended: TimeInterval,
                      outcome: ExecutionEvent.Outcome? = nil) throws -> ChatToolActivity {
            var activity = activity.displaySummary
            let event = try XCTUnwrap(activity.workerEvent)
            activity.events = [.init(date: start + began, callID: activity.id, kind: .started(event)),
                               .init(date: start + ended, callID: activity.id, kind: .finished(activity.success == true),
                                     outcome: outcome)]
            return activity
        }
        var routing = try finished(route(success: true), from: 3, to: 4)
        routing.events.append(.init(date: start, callID: "route", kind: .turnStarted))
        let steps = ChatOrchestration(activities: [
            routing,
            try finished(worker("events", success: false), from: 4, to: 9, outcome: .insufficientEvidence),
            try finished(worker("compare", blocked: true, success: false), from: 9, to: 9, outcome: .blocked),
        ], isActive: false, wasStopped: false).steps(in: .init(model: "Plan", isComplete: true, elapsed: 12))

        XCTAssertEqual(steps.map(\.title), ["Plan", "Route", "events", "compare", "Answer"])
        XCTAssertEqual(steps.map(\.status), [.completed, .completed, .insufficientEvidence, .notStarted, .completed])
        XCTAssertEqual(steps.map { $0.duration(at: .distantFuture) }, [3, 1, 5, nil, 3])
        XCTAssertEqual(steps.map(\.column), [0, 0, 0, 1, 0])
        XCTAssertEqual(steps.waitingReason(for: steps[3]), "Needs events")
        XCTAssertEqual(steps.trigger(of: steps[4])?.title, "events")
        XCTAssertEqual(steps.headline, "0 of 2 completed · 1 insufficient evidence · 1 not started")
    }

    /// A mock agent whose `run_workers` call carries a one-task plan. `body` runs for each chat request.
    private func planScript(_ body: String) -> String {
        #"""
        import json, sys
        plan = [{"id": "events", "source": "calendar", "depends_on": []}]
        worker = {"workerId": "events", "role": "default", "provider": "ollama", "modelId": "local", "blocked": False, "plan": plan}
        call = {"toolCallId": "w1", "name": "run_workers"}
        start = dict(call, type="tool_start", summary="Worker", details=json.dumps(worker))
        for line in sys.stdin:
            request = json.loads(line)
            if request["method"] == "chat":
        """# + "\n" + body.split(separator: "\n").map { "        " + $0 }.joined(separator: "\n")
    }

    @MainActor private struct PlanFixture {
        let root: URL
        let repository: ChatRepository
        let thread: UUID
        let agent: AgentClient
        let chat: ChatStore

        func reopen() async -> ChatStore {
            let reopened = ChatStore(agent: agent, repository: ChatRepository(directory: root), threadID: thread)
            await reopened.restore()
            return reopened
        }

        func tearDown() {
            agent.stop()
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func makePlanFixture(_ body: String) async throws -> PlanFixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let repository = ChatRepository(directory: root)
        let thread = try await repository.createTestChat()
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", planScript(body)], environment: ["PATH": "/usr/bin:/bin"])
        agent.start()
        let chat = ChatStore(agent: agent, repository: repository, threadID: thread)
        await chat.restore()
        chat.select(ChatModelOption(connection: ProviderConnection(name: "Mock", provider: .openAICompatible, modelID: "fixture")))
        return PlanFixture(root: root, repository: repository, thread: thread, agent: agent, chat: chat)
    }

    func testReplySavesPlanStartAndSummaryOnlyWhenItRanAPlan() async throws {
        let fixture = try await makePlanFixture("""
            events = [{"type": "delta", "text": "Done"}, {"type": "result", "result": {}}]
            if request["params"]["messages"][-1]["content"] == "Use a plan":
                events[:0] = [start, dict(call, type="tool_end", success=True, details="{}", workerOutcome="completed")]
            for event in events:
                print(json.dumps(dict(event, id=request["id"])), flush=True)
            """)
        defer { fixture.tearDown() }
        let chat = fixture.chat
        for prompt in ["Hello", "Use a plan"] {
            let answered = expectation(description: "\(prompt) was answered")
            chat.onIdle = { answered.fulfill() }
            chat.draft = prompt
            chat.send()
            await fulfillment(of: [answered], timeout: 5)
        }

        let reopened = await fixture.reopen()
        let replies = reopened.messages.filter { $0.role == "assistant" }
        XCTAssertEqual(replies.map { $0.orchestration?.steps.map(\.status) }, [nil, [.completed, .completed, .completed]])
        XCTAssertEqual(replies.map(\.orchestration), chat.messages.filter { $0.role == "assistant" }.map(\.orchestration))
        let ordinary = try await reopened.repository.executionEvents(replies[0].id)
        XCTAssertTrue(ordinary.isEmpty)
        let saved = try await reopened.repository.tools(replies[1].id)
        let steps = ChatOrchestration(activities: saved, isActive: false, wasStopped: false)
            .steps(in: replies[1].orchestrationTurn(isActive: false))
        XCTAssertNotNil(steps.first?.start, "The saved plan start must survive reopening")
        XCTAssertEqual(steps.summary, replies[1].orchestration)
    }

    func testSavedStatusFromALaterVersionStillOpensTheChat() throws {
        let saved = #"{"steps":[{"kind":"task","status":"completed"},{"kind":"answer","status":"paused"}]}"#
        let summary = try JSONDecoder().decode(ChatOrchestration.Summary.self, from: Data(saved.utf8))
        XCTAssertEqual(summary.steps.map(\.status), [.completed, .interrupted])
    }

    func testStoppedPlanReopensWithTheSameSummaryAndPlaceholders() async throws {
        // The worker starts and never finishes, so only the user's stop ends the reply.
        let fixture = try await makePlanFixture("""
            print(json.dumps(dict(start, id=request["id"])), flush=True)
            """)
        defer { fixture.tearDown() }
        let chat = fixture.chat
        let stopped = expectation(description: "The stopped reply was saved")
        chat.onIdle = { stopped.fulfill() }
        chat.draft = "Use a plan"
        chat.send()
        let deadline = ContinuousClock.now + .seconds(5)
        while ChatOrchestration(activities: chat.activeTools, isActive: true, wasStopped: false).workers.first?.status != .running {
            guard ContinuousClock.now < deadline else { return XCTFail("The worker never appeared") }
            try await Task.sleep(for: .milliseconds(10))
        }
        chat.stopByUser()
        await fulfillment(of: [stopped], timeout: 5)

        let reopened = await fixture.reopen()
        let reply = try XCTUnwrap(reopened.messages.last { $0.role == "assistant" })
        XCTAssertTrue(reply.wasStoppedByUser)
        let saved = try await reopened.repository.tools(reply.id)
        let steps = ChatOrchestration(activities: saved, isActive: false, wasStopped: reply.wasStoppedByUser)
            .steps(in: reply.orchestrationTurn(isActive: false))
        XCTAssertEqual(steps.summary, reply.orchestration)
        XCTAssertTrue(steps.headline.hasPrefix("Stopped"), steps.headline)
        let placeholders = try XCTUnwrap(reply.orchestration).placeholders
        XCTAssertEqual(placeholders.map(\.id), steps.map(\.id))
        XCTAssertEqual(placeholders.map(\.kind), steps.map(\.kind))
        XCTAssertEqual(placeholders.map(\.status), steps.map(\.status))
    }

    func testHeadlineNamesWhatTheRunIsDoingNow() {
        func headline(_ activities: [ChatToolActivity]) -> String {
            ChatOrchestration(activities: activities.map(\.displaySummary), isActive: true, wasStopped: false)
                .steps(in: .init(isActive: true)).headline
        }
        XCTAssertEqual(headline([route()]), "Choosing models")
        XCTAssertEqual(headline([route(success: true), worker("events")]), "Running events")
        XCTAssertEqual(headline([route(success: true), worker("events", success: true), worker("compare", success: true)]),
                       "Writing answer")
    }

    func testLanesScaleOnOneAxisAndKeepEveryBarInsideTheCard() {
        let origin = Date(timeIntervalSinceReferenceDate: 800_000_000)
        func step(_ id: String, _ kind: ChatOrchestration.Step.Kind, from start: TimeInterval, to end: TimeInterval) -> ChatOrchestration.Step {
            var step = ChatOrchestration.Step(id: id, kind: kind, title: id, status: .completed)
            step.start = origin + start
            step.end = origin + end
            return step
        }
        // The answer starts at the end of the axis, where its bar would have no room.
        let steps = [step("plan", .plan, from: 0, to: 4), step("route", .route, from: 4, to: 5),
                     step("task/0", .task, from: 5, to: 11), step("task/1", .task, from: 11, to: 14),
                     step("answer", .answer, from: 14, to: 14)]
        for width in [CGFloat(300), 720] {
            let geometry = OrchestrationGeometry(steps: steps, choice: .lanes, isExpanded: true, width: width, now: origin + 14)
            let card = CGRect(x: 0, y: 0, width: width, height: geometry.height)
            let frames = geometry.frames
            XCTAssertTrue(frames.allSatisfy { card.contains($0) }, "\(width)")
            XCTAssertEqual(frames.map(\.minX), frames.map(\.minX).sorted(), "Later starts sit further right at \(width)")
            XCTAssertEqual(frames[3].minX, frames[2].maxX, accuracy: 0.01, "Back to back steps share an edge at \(width)")
            XCTAssertEqual(frames[2].width, 2 * frames[3].width, accuracy: 0.01, "Twice the time takes twice the length at \(width)")
            XCTAssertGreaterThanOrEqual(frames[4].width, 8, "The answer stays visible at \(width)")
        }
        let narrow = OrchestrationGeometry(steps: steps, choice: .lanes, isExpanded: true, width: 300, now: origin + 14)
        let wide = OrchestrationGeometry(steps: steps, choice: .lanes, isExpanded: true, width: 720, now: origin + 14)
        XCTAssertGreaterThan(wide.frames[2].width, narrow.frames[2].width)
    }

    func testEveryPlanFitsItsWidthWithoutOverlap() throws {
        // Each bit adds one possible dependency, so this covers every plan of one to four tasks.
        for count in 1...4 {
            for mask in 0..<(1 << (count * (count - 1) / 2)) {
                var bit = 0
                let tasks = (0..<count).map { task in
                    let needs = (0..<task).filter { _ in
                        defer { bit += 1 }
                        return mask & (1 << bit) != 0
                    }
                    return #"{"id":"t\#(task)","source":"none","depends_on":[\#(needs.map { "\"t\($0)\"" }.joined(separator: ","))]}"#
                }
                let route = ChatToolActivity(id: "route", name: "route_workers", summary: "Routing",
                                             arguments: #"{"plan":[\#(tasks.joined(separator: ","))]}"#)
                let steps = ChatOrchestration(activities: [route.displaySummary], isActive: true, wasStopped: false)
                    .steps(in: .init(isActive: true))
                XCTAssertEqual(steps.count, count + 3)
                for choice in OrchestrationGeometry.Choice.allCases {
                    for width in stride(from: CGFloat(300), through: 720, by: 20) {
                        let geometry = OrchestrationGeometry(steps: steps, choice: choice, isExpanded: true, width: width, now: .now)
                        let card = CGRect(x: 0, y: OrchestrationGeometry.headerHeight, width: width,
                                          height: geometry.height - OrchestrationGeometry.headerHeight)
                        for (index, frame) in geometry.frames.enumerated() {
                            let context = "\(choice) \(width) \(steps[index].title) in \(tasks)"
                            XCTAssertTrue(card.contains(frame), context)
                            XCTAssertFalse(geometry.frames[..<index].contains { $0.intersects(frame) }, context)
                        }
                    }
                }
            }
        }
    }

    func testFlowKeepsTaskNamesReadableAsWidthShrinks() {
        let steps = ChatOrchestration(activities: [route().displaySummary], isActive: true, wasStopped: false)
            .steps(in: .init(isActive: true))
        func arrangement(_ width: CGFloat) -> OrchestrationGeometry.Arrangement {
            OrchestrationGeometry(steps: steps, choice: .flow, isExpanded: true, width: width, now: .now).arrangement
        }
        XCTAssertEqual([672, 510, 320].map(arrangement), [.flow, .compactFlow, .list])
    }

    func testStartedWorkerWithoutFinishHasNoDurationWhenRunIsNotActive() throws {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var activity = worker("events", fixed: true).displaySummary
        let event = try XCTUnwrap(activity.workerEvent)
        activity.events = [.init(date: start, callID: activity.id, kind: .started(event))]
        let steps = ChatOrchestration(activities: [activity], isActive: false, wasStopped: false)
            .steps(in: .init(isActive: false))
        let task = try XCTUnwrap(steps.first { $0.kind == .task })
        XCTAssertNotNil(task.start)
        XCTAssertNil(task.end)
        XCTAssertNil(task.duration(at: start + 60), "An interrupted step must not count up")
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
        XCTAssertEqual(work.workers.map(\.status), [.notStarted, .notStarted])
        let steps = work.steps(in: .init(isComplete: true))
        XCTAssertEqual(steps.headline, "Routing failed")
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
