# Orchestration Monitor Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the text list in an orchestrated reply with a live diagram of the plan, as described in delivery step 1 of the [design spec](orchestration-activity-spec.md).

**Architecture:** `ChatOrchestration` turns journal events into an ordered list of `Step` values. `OrchestrationGeometry`, a pure function, gives each step a frame for the current width and layout. One view tree draws the steps at those frames, so changing the layout animates the same views. A compact summary saved with the reply draws the collapsed line without loading events.

**Tech Stack:** Swift 6, SwiftUI on macOS 15 and later, SQLite through `FritzState`, XCTest, the Python mock provider.

![Prototype of Flow, Lanes, collapsed, compact Flow and list](mockups/orchestration-monitor-prototype.png)

The image shows the built monitor rendered with sample data. Reviews during the
build corrected some of the code below: pinned details, Escape, Reduce Motion,
state labels and loading the saved record when a reply ends. The merged code is
the reference. The `Sources/FritzUI` paths in this plan now live in the
[Swift Component Catalog](https://github.com/gabriel/swift-component-catalog).

## Global Constraints

- The target is macOS 15. Use native glass only through Fritz's existing button styles. Steps and rows use solid fills.
- Color marks only what is live or needs attention. Every state also has a symbol and text.
- Never show or save assignments, source contents, reports or estimated progress.
- No layout scrolls horizontally. Task columns are never narrower than 132 points.
- With Reduce Motion, changes crossfade and nothing rotates or pulses. Nothing animates when no step is running or the monitor is off screen.
- `OrchestrationMonitor` must not depend on `ChatStore`.
- Do not add text that describes what a button does.
- **Out of scope:** canceling a task, archiving, artifacts in the monitor, the Activity window. Each has its own delivery step.
- **Tests run on the Mac mini**, through `mise test` or the pull request's checks. Do not run the app's tests, or anything that takes focus, on the local desktop without the user's permission. Local builds are fine.
- Work in a checkout folder named `Fritz`. XcodeGen writes the folder's name into the project file, so any other name changes the package reference.
- Use only synthetic data, `FRITZ_DATA_DIR` and the mock provider.

## Setup

- [ ] Use superpowers:using-git-worktrees to create the branch from an up-to-date `origin/main`:

```sh
git fetch origin
git worktree add -b codex/orchestration-monitor ../Fritz-worktrees/orchestration-monitor/Fritz origin/main
cd ../Fritz-worktrees/orchestration-monitor/Fritz && mise setup
```

- [ ] Read the spec's sections “The monitor”, “Recorded data” and “SwiftUI structure”, then the `swiftui-patterns` and `test-audit` skills.

**Build command.** Each task refers to this as *the build*:

```sh
python3 scripts/build-cache.py /bin/bash -e -o pipefail -c \
  'swift build --build-tests --package-path app --scratch-path "$FRITZ_APP_SWIFT_BUILD" --cache-path "$FRITZ_SWIFT_CACHE"'
```

It compiles the app and its tests without running them.

## Files

| File | Responsibility |
| --- | --- |
| `app/Sources/Fritz/Stores/ChatOrchestration.swift` | Events, states and their labels and symbols |
| `app/Sources/Fritz/Stores/OrchestrationSteps.swift` (new) | Steps, timing, headline, waiting reasons, saved summary |
| `app/Sources/Fritz/Stores/ChatStore.swift`, `ChatRepository.swift` | Record the plan start and the summary |
| `app/Sources/Fritz/Views/OrchestrationGeometry.swift` (new) | Steps, width and layout to frames |
| `app/Sources/Fritz/Views/OrchestrationEdge.swift` (new) | Connections and their pulse |
| `app/Sources/Fritz/Views/OrchestrationStepView.swift` (new) | One step as a card, row, bar or dot |
| `app/Sources/Fritz/Views/OrchestrationDetails.swift` (new) | Popover, keyboard and VoiceOver |
| `app/Sources/Fritz/Views/OrchestrationMonitor.swift` (new) | Header, layout choice, clock, motion |
| `app/Sources/Fritz/Views/ChatOrchestrationReply.swift` (new) | Live and saved replies share one monitor |
| `Sources/FritzUI/FritzPreviewPopover.swift` (new) | Hover to preview, click to pin |
| `app/Sources/Fritz/Views/ChatOrchestrationView.swift` | Deleted in Task 6 |

---

### Task 1: Derive steps from saved activity

**Files:**
- Create: `app/Sources/Fritz/Stores/OrchestrationSteps.swift`
- Modify: `app/Sources/Fritz/Stores/ChatOrchestration.swift`, `app/Sources/Fritz/Stores/ChatWork.swift`, `app/Sources/Fritz/Stores/ChatStore.swift`, `app/Sources/Fritz/Views/ChatComposer.swift`, `app/Sources/Fritz/Views/ChatOrchestrationView.swift`
- Test: `app/Tests/FritzTests/OrchestrationTests.swift`

**Interfaces:**
- Consumes: the existing `ChatOrchestration(activities:isActive:wasStopped:)`.
- Produces:
  - `ChatOrchestration.Status`: `String, Codable` with `label`, `symbol`, `needsAttention`. “Blocked” and “Skipped” become `.notStarted`.
  - `ExecutionEvent.Kind.turnStarted` and `ExecutionEvent.version: Int64`
  - `ChatOrchestration.Turn(model:isActive:isComplete:wasStopped:didFail:elapsed:)`, `.Step`, `.Read`, `.Summary` (with `placeholders`)
  - `func steps(in turn: Turn) -> [Step]`
  - On `[Step]`: `summary`, `headline`, `waitingReason(for:)`, `trigger(of:)`
  - `ChatMessage.orchestrationTurn(isActive:modelName:) -> ChatOrchestration.Turn`

`Status` raw values are saved with replies from Task 2 on. Changing a case name later would need a migration.

- [ ] **Step 1: Write the failing tests**

Update the existing expectations and add the finished-run test:

`app/Tests/FritzTests/OrchestrationTests.swift`:

```diff
@@ -43,5 +43,5 @@
         activities.updateLiveActivity(worker("events", success: false))
         activities.updateLiveActivity(worker("compare", blocked: true, success: false))
-        XCTAssertEqual(work().workers.map(\.status), [.failed, .blocked])
+        XCTAssertEqual(work().workers.map(\.status), [.failed, .notStarted])
         XCTAssertEqual(work().workers.last?.task.dependsOn, ["events"])
     }
@@ -63,4 +63,32 @@
     }

+    func testFinishedRunShowsWhenWhyAndHowEachStepEnded() throws {
+        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
+        func finished(_ activity: ChatToolActivity, from began: TimeInterval, to ended: TimeInterval,
+                      outcome: ExecutionEvent.Outcome? = nil) throws -> ChatToolActivity {
+            var activity = activity.displaySummary
+            let event = try XCTUnwrap(activity.workerEvent)
+            activity.events = [.init(date: start + began, callID: activity.id, kind: .started(event)),
+                               .init(date: start + ended, callID: activity.id, kind: .finished(activity.success == true),
+                                     outcome: outcome)]
+            return activity
+        }
+        var routing = try finished(route(success: true), from: 3, to: 4)
+        routing.events.append(.init(date: start, callID: "route", kind: .turnStarted))
+        let steps = ChatOrchestration(activities: [
+            routing,
+            try finished(worker("events", success: false), from: 4, to: 9, outcome: .insufficientEvidence),
+            try finished(worker("compare", blocked: true, success: false), from: 9, to: 9, outcome: .blocked),
+        ], isActive: false, wasStopped: false).steps(in: .init(model: "Plan", isComplete: true, elapsed: 12))
+
+        XCTAssertEqual(steps.map(\.title), ["Plan", "Route", "events", "compare", "Answer"])
+        XCTAssertEqual(steps.map(\.status), [.completed, .completed, .insufficientEvidence, .notStarted, .completed])
+        XCTAssertEqual(steps.map { $0.duration(at: .distantFuture) }, [3, 1, 5, nil, 3])
+        XCTAssertEqual(steps.map(\.column), [0, 0, 0, 1, 0])
+        XCTAssertEqual(steps.waitingReason(for: steps[3]), "Needs events")
+        XCTAssertEqual(steps.trigger(of: steps[4])?.title, "events")
+        XCTAssertEqual(steps.headline, "0 of 2 completed · 1 insufficient evidence · 1 not started")
+    }
+
     func testIncompleteEvidenceIsDistinctFromFailure() {
         var activity = worker("events", fixed: true, success: false)
@@ -77,5 +105,7 @@
         let work = ChatOrchestration(activities: [old.displaySummary, route(success: false).displaySummary],
                                      isActive: false, wasStopped: false)
-        XCTAssertEqual(work.workers.map(\.status), [.skipped, .skipped])
+        XCTAssertEqual(work.workers.map(\.status), [.notStarted, .notStarted])
+        let steps = work.steps(in: .init(isComplete: true))
+        XCTAssertEqual(steps.headline, "Routing failed")
         XCTAssertEqual(work.other.map(\.id), ["old"])
     }
```

- [ ] **Step 2: Run the build and see it fail**

Expected: `error: type 'ChatOrchestration.Status' has no member 'notStarted'` and `value of type 'ChatOrchestration' has no member 'steps'`.

- [ ] **Step 3: Extend the event and state model**

`app/Sources/Fritz/Stores/ChatOrchestration.swift`:

```diff
@@ -3,6 +3,6 @@
 /// The harness attaches the validated queue to the first routing or worker record.
 /// Older records and invalid plans stay in the ordinary activity list.
-enum WorkerEvent: Codable, Sendable {
-    struct Task: Codable, Identifiable, Sendable {
+enum WorkerEvent: Codable, Equatable, Sendable {
+    struct Task: Codable, Equatable, Identifiable, Sendable {
         let id: String
         let source: String
@@ -10,5 +10,5 @@
     }

-    struct Assignment: Codable, Sendable {
+    struct Assignment: Codable, Equatable, Sendable {
         let plan: [Task]?
         let workerId: String
@@ -28,5 +28,5 @@
     }

-    struct Read: Codable, Sendable {
+    struct Read: Codable, Equatable, Sendable {
         let workerId: String
         let tool: String
@@ -61,9 +61,11 @@

 /// Only typed metadata can enter the journal. Never persist tool bodies here.
-struct ExecutionEvent: Codable, Identifiable, Sendable {
-    enum Kind: Codable, Sendable {
+struct ExecutionEvent: Codable, Equatable, Identifiable, Sendable {
+    enum Kind: Codable, Equatable, Sendable {
         case started(WorkerEvent)
         case finished(Bool)
         case usage(model: String, tokens: UInt64?, costUSD: Double?)
+        /// Dated when the response began. Saved once, with the call that carries the plan.
+        case turnStarted
     }

@@ -77,5 +79,5 @@
             case .failed: .failed
             case .partial: .partial
-            case .blocked: .blocked
+            case .blocked: .notStarted
             case .insufficientEvidence: .insufficientEvidence
             }
@@ -90,4 +92,7 @@
     var corrected: Bool?

+    /// Kinds added after version 1 use a new version so earlier readers skip them.
+    var version: Int64 { kind == .turnStarted ? 2 : 1 }
+
     var start: WorkerEvent? {
         if case .started(let event) = kind { return event }
@@ -101,9 +106,10 @@
         case .started(.read(let read)): return "\(read.workerId) · \(read.tool)"
         case .finished(let ok):
-            let result = outcome?.status.rawValue ?? (ok ? "Completed" : "Failed")
+            let result = outcome?.status.label ?? (ok ? "Completed" : "Failed")
             return corrected == true ? "\(result) · Corrective attempt" : result
         case let .usage(model, tokens, cost):
             let count = tokens.map { "\($0) tokens" } ?? "Usage unavailable"
             return "\(model) · \(count)" + (cost.map { String(format: " · $%.6f", $0) } ?? "")
+        case .turnStarted: return "Response started"
         }
     }
@@ -111,8 +117,36 @@

 struct ChatOrchestration {
-    enum Status: String {
-        case queued = "Queued", running = "Running", completed = "Completed"
-        case failed = "Failed", blocked = "Blocked", stopped = "Stopped", interrupted = "Interrupted"
-        case skipped = "Not started", partial = "Partial", insufficientEvidence = "Insufficient evidence"
+    /// Raw values are saved with the reply. Change the label, not the case name.
+    enum Status: String, Codable, Sendable {
+        case queued, running, completed, failed, notStarted, stopped, interrupted, partial, insufficientEvidence
+
+        var label: String {
+            switch self {
+            case .queued: "Queued"
+            case .running: "Running"
+            case .completed: "Completed"
+            case .failed: "Failed"
+            case .notStarted: "Not started"
+            case .stopped: "Stopped"
+            case .interrupted: "Interrupted"
+            case .partial: "Partial"
+            case .insufficientEvidence: "Insufficient evidence"
+            }
+        }
+
+        var symbol: String {
+            switch self {
+            case .queued: "clock"
+            case .running: "arrow.triangle.2.circlepath"
+            case .completed: "checkmark"
+            case .partial: "circle.lefthalf.filled"
+            case .insufficientEvidence: "questionmark.circle"
+            case .failed: "exclamationmark.triangle"
+            case .notStarted: "minus.circle"
+            case .stopped, .interrupted: "stop.circle"
+            }
+        }
+
+        var needsAttention: Bool { [.failed, .partial, .insufficientEvidence].contains(self) }
     }

@@ -139,5 +173,5 @@

     func status(of activity: ChatToolActivity) -> Status {
-        if case .worker(let assignment) = activity.workerEvent, assignment.blocked { return .blocked }
+        if case .worker(let assignment) = activity.workerEvent, assignment.blocked { return .notStarted }
         if let outcome = activity.events.last?.outcome { return outcome.status }
         if let success = activity.success { return success ? .completed : .failed }
@@ -161,5 +195,5 @@
                 routing = activity
                 if activity.success == false {
-                    for index in workers.indices { workers[index].status = .skipped }
+                    for index in workers.indices { workers[index].status = .notStarted }
                 }
             case .worker(let assignment):
```

`app/Sources/Fritz/Stores/ChatStore.swift`:

```diff
@@ -20,5 +20,5 @@
 }

-struct ChatToolActivity: Identifiable, Sendable {
+struct ChatToolActivity: Equatable, Identifiable, Sendable {
     let id: String
     let name: String
```

`app/Sources/Fritz/Stores/ChatWork.swift`:

```diff
@@ -37,5 +37,5 @@

         tasks.append(Item(source: Source(request), title: title,
-                          detail: status == .completed ? "Answered" : status.rawValue,
+                          detail: status == .completed ? "Answered" : status.label,
                           symbol: status.symbol, key: "request"))
         let work = ChatOrchestration(activities: tools, isActive: active, wasStopped: reply.wasStoppedByUser)
@@ -43,5 +43,5 @@
             let source = worker.task.source == "none" ? "Analysis" : worker.task.source.capitalized
             tasks.append(Item(source: Source(reply), title: "\(worker.id) · \(source)",
-                              detail: worker.status.rawValue, symbol: worker.status.symbol, key: "worker/\(worker.id)"))
+                              detail: worker.status.label, symbol: worker.status.symbol, key: "worker/\(worker.id)"))
         }
```

- [ ] **Step 4: Make the short model name available without a `ChatModelOption`**

`app/Sources/Fritz/Views/ChatComposer.swift`:

```diff
@@ -207,10 +207,12 @@
     }

+    var orchestrationName: String { Self.orchestrationName(displayName, provider: displayProvider.name) }
+
     // Strip vendor prefixes, version numbers and snapshot dates from the compact
     // label only. Keep the full provider-supplied name in the picker and help.
-    var orchestrationName: String {
-        let name = displayName.components(separatedBy: ": ").last ?? displayName
+    static func orchestrationName(_ fullName: String, provider: String = "") -> String {
+        let name = fullName.components(separatedBy: ": ").last ?? fullName
         let basename = name.split(separator: "/").last.map(String.init) ?? name
-        let vendors = [displayProvider.name.lowercased(), "openai", "anthropic", "google", "meta",
+        let vendors = [provider.lowercased(), "openai", "anthropic", "google", "meta",
                        "mistralai", "amazon", "alibaba", "openrouter"]
         var words = basename.split { $0.isWhitespace || "-_:()".contains($0) }.map(String.init)
```

- [ ] **Step 5: Keep the current view compiling until Task 6 replaces it**

`app/Sources/Fritz/Views/ChatOrchestrationView.swift`:

```diff
@@ -12,5 +12,5 @@
         if let route = work.routing, route.success == false { return "Routing failed" }
         let completed = work.workers.filter { $0.status == .completed }.count
-        let issues = work.workers.filter { [.failed, .blocked, .partial, .insufficientEvidence].contains($0.status) }.count
+        let issues = work.workers.filter { [.failed, .notStarted, .partial, .insufficientEvidence].contains($0.status) }.count
         let count = "\(completed) of \(work.workers.count) completed"
         return issues == 0 ? count : "\(count) · \(issues) incomplete"
@@ -106,7 +106,7 @@
                     Image(systemName: status.symbol).accessibilityHidden(true)
                 }
-                Text(status.rawValue)
+                Text(status.label)
             }
-            .foregroundStyle(status == .failed || status == .blocked ? Color.orange : Color.secondary)
+            .foregroundStyle(status.needsAttention ? Color.orange : Color.secondary)
             .fixedSize()
             if let tool {
@@ -127,18 +127,2 @@
     }
 }
-
-extension ChatOrchestration.Status {
-    var symbol: String {
-        switch self {
-        case .queued: "clock"
-        case .running: "arrow.triangle.2.circlepath"
-        case .completed: "checkmark.circle"
-        case .partial: "circle.lefthalf.filled"
-        case .insufficientEvidence: "questionmark.circle"
-        case .failed: "exclamationmark.triangle"
-        case .blocked: "nosign"
-        case .skipped: "minus.circle"
-        case .stopped, .interrupted: "stop.circle"
-        }
-    }
-}
```

- [ ] **Step 6: Add the steps**

`app/Sources/Fritz/Stores/OrchestrationSteps.swift`:

```swift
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

    func duration(at now: Date) -> TimeInterval? {
        start.map { max(0, (end ?? now).timeIntervalSince($0)) }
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
```

- [ ] **Step 7: Regenerate the Xcode project and run the build**

Run `mise exec -- xcodegen generate --spec app/project.yml`, then the build. Expected: `Build complete!`. Check that `git diff app/Fritz.xcodeproj` only adds the new file.

- [ ] **Step 8: Commit**

```sh
git add app
git commit -m "feat(chat): derive orchestration steps from saved activity" -m "Co-Authored-By: Claude Code <noreply@anthropic.com>"
```

---

### Task 2: Save the plan start and a compact summary

**Files:**
- Modify: `app/Sources/Fritz/Stores/ChatRepository.swift`, `app/Sources/Fritz/Stores/ChatStore.swift`
- Test: `app/Tests/FritzTests/OrchestrationTests.swift`

**Interfaces:**
- Consumes: `ExecutionEvent.version`, `.turnStarted`, `[Step].summary`, `ChatMessage.orchestrationTurn` from Task 1.
- Produces: `ChatMessage.orchestration: ChatOrchestration.Summary?`, set only for replies that ran a plan. While a plan runs, `ChatMessage.usageSummary` updates with each usage event.

Two ordering rules matter:

- The plan-start event is written **after** the `tool_start` checkpoint. The first event of a call must stay `.started`, because `displaySummary` reads the plan from it.
- It is written with `execution_events` version 2. Earlier versions of Fritz read only version 1, so they skip it instead of failing to decode it.

- [ ] **Step 1: Write the failing test**

Add to `OrchestrationTests`:

```swift
    func testReplySavesPlanStartAndSummaryOnlyWhenItRanAPlan() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = ChatRepository(directory: root)
        let thread = try await repository.createTestChat()
        let script = #"""
        import json, sys
        plan = [{"id": "events", "source": "calendar", "depends_on": []}]
        worker = {"workerId": "events", "role": "default", "provider": "ollama", "modelId": "local", "blocked": False, "plan": plan}
        for line in sys.stdin:
            request = json.loads(line)
            if request["method"] == "chat":
                events = [{"type": "delta", "text": "Done"}, {"type": "result", "result": {}}]
                if request["params"]["messages"][-1]["content"] == "Use a plan":
                    call = {"toolCallId": "w1", "name": "run_workers"}
                    events[:0] = [
                        dict(call, type="tool_start", summary="Worker", details=json.dumps(worker)),
                        dict(call, type="tool_end", success=True, details="{}", workerOutcome="completed"),
                    ]
                for event in events:
                    print(json.dumps(dict(event, id=request["id"])), flush=True)
        """#
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script], environment: ["PATH": "/usr/bin:/bin"])
        agent.start()
        defer { agent.stop() }
        let chat = ChatStore(agent: agent, repository: repository, threadID: thread)
        await chat.restore()
        chat.select(ChatModelOption(connection: ProviderConnection(name: "Mock", provider: .openAICompatible, modelID: "fixture")))
        for prompt in ["Hello", "Use a plan"] {
            let answered = expectation(description: "\(prompt) was answered")
            chat.onIdle = { answered.fulfill() }
            chat.draft = prompt
            chat.send()
            await fulfillment(of: [answered], timeout: 5)
        }

        let reopened = ChatStore(agent: agent, repository: ChatRepository(directory: root), threadID: thread)
        await reopened.restore()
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
```

- [ ] **Step 2: Run the build and see it fail**

Expected: `error: value of type 'ChatMessage' has no member 'orchestration'`.

- [ ] **Step 3: Read and write versioned events**

`app/Sources/Fritz/Stores/ChatRepository.swift`:

```diff
@@ -340,5 +340,5 @@
                                    toolCount: Int(row.number("tool_count")), elapsedTime: meta?.elapsedTime,
                                    usageSummary: meta?.usageSummary, contextUsage: meta?.contextUsage,
-                                   failureMessage: meta?.failureMessage,
+                                   failureMessage: meta?.failureMessage, orchestration: meta?.orchestration,
                                    attachmentNames: names ?? [])
         }
@@ -353,5 +353,5 @@
     func executionEvents(_ turn: UUID) throws -> [ExecutionEvent] {
         try db().query("""
-            SELECT payload FROM execution_events WHERE entry_id = ? AND version = 1 ORDER BY position
+            SELECT payload FROM execution_events WHERE entry_id = ? AND version IN (1, 2) ORDER BY position
             """, [.id(turn)]).map {
                 try JSONDecoder().decode(ExecutionEvent.self, from: Data($0.text("payload").utf8))
@@ -362,6 +362,6 @@
         try db().execute("""
             INSERT INTO execution_events(entry_id, version, payload)
-            SELECT id, 1, ? FROM entries WHERE id = ? AND status = 0
-            """, [.text(try encode(event)), .id(turn)])
+            SELECT id, ?, ? FROM entries WHERE id = ? AND status = 0
+            """, [.integer(event.version), .text(try encode(event)), .id(turn)])
     }
```

- [ ] **Step 4: Record the start, summary and live usage**

`app/Sources/Fritz/Stores/ChatStore.swift`:

```diff
@@ -16,6 +16,7 @@
     var usageSummary: ChatResponseUsageSummary?
     var contextUsage: ChatContextUsage?
     var failureMessage: String?
+    var orchestration: ChatOrchestration.Summary?
     var attachmentNames: [String] = []
 }

@@ -96,6 +97,7 @@
     var wasStoppedByUser: Bool?
     var contextUsage: ChatContextUsage?
     var failureMessage: String?
+    var orchestration: ChatOrchestration.Summary?
 }

 struct ContextToolExchange: Codable, Sendable {
@@ -635,6 +637,7 @@
         if run?.status.phase == .starting { activity = .status("Loading model…") }
         responseTask = Task {
             let started = Date()
+            turnStarted = started
             var complete = false
             var persisted = false
             var turnFailure: String?
@@ -800,11 +803,14 @@
                 let usage = modelCatalog.summary(usage: responseUsage, provider: model.provider,
                     modelID: model.modelID, modelName: model.displayName, speed: committedPreferences.speed)
                 let wasStoppedByUser = !complete && stopReason == .user
+                let steps = ChatOrchestration(activities: activeTools, isActive: false, wasStopped: wasStoppedByUser)
+                    .steps(in: .init(isComplete: complete, wasStopped: wasStoppedByUser, didFail: turnFailure != nil))
+                let orchestration = steps.isEmpty ? nil : steps.summary
                 let terminal = TurnMetadata(complete: complete, provider: model.provider, modelID: model.modelID,
                                             elapsedTime: elapsed, usageSummary: usage,
                                             wasStoppedByUser: wasStoppedByUser ? true : nil,
                                             contextUsage: complete ? turnContextUsage : nil,
-                                            failureMessage: turnFailure)
+                                            failureMessage: turnFailure, orchestration: orchestration)
                 do {
                     try await flush(turn: turn, terminal: terminal)
                 } catch {
@@ -817,6 +823,7 @@
                 activeMessage?.elapsedTime = elapsed
                 activeMessage?.usageSummary = usage
                 activeMessage?.failureMessage = turnFailure
+                activeMessage?.orchestration = orchestration
                 publishActive()
                 if complete, !stopRequested, let memorySession, let memoryGeneration,
                    memoryGeneration.session == memorySession, originalDraft.references.isEmpty {
@@ -843,6 +850,7 @@
         return true
     }

+    @ObservationIgnored private var turnStarted: Date?
     @ObservationIgnored private var hostToolTask: Task<Void, Error>?
     @ObservationIgnored private var approvalContinuation: CheckedContinuation<String?, Never>?
     @ObservationIgnored private var approvalTimeout: Task<Void, Never>?
@@ -1061,6 +1069,10 @@
                 tool = record
             }
             try await drainScheduledFlush(turn: turn, tool: tool)
+            if event.type == "tool_start", tool.displaySummary.workerEvent?.plan != nil, let turnStarted {
+                // The plan arrives once, so ordinary replies never write this event.
+                try await repository.recordEvent(ExecutionEvent(date: turnStarted, callID: id, kind: .turnStarted), turn: turn)
+            }
             if tool.displaySummary.workerEvent != nil {
                 tool.events = try await repository.executionEvents(turn).filter { $0.callID == id }
             }
@@ -1090,6 +1102,11 @@
                     }
                 }
                 responseTokens = Int(clamping: responseUsage.knownTokens)
+                if activeTools.contains(where: { $0.workerEvent != nil }) {
+                    activeMessage?.usageSummary = modelCatalog.summary(usage: responseUsage, provider: model.provider,
+                        modelID: model.modelID, modelName: model.displayName, speed: speed)
+                    publishActive()
+                }
             }
         default:
             break
```

- [ ] **Step 5: Run the build**

Expected: `Build complete!`

- [ ] **Step 6: Commit**

```sh
git add app
git commit -m "feat(chat): save when a plan started and how each step ended" -m "Co-Authored-By: Claude Code <noreply@anthropic.com>"
```

---

### Task 3: Place steps for every width

**Files:**
- Create: `app/Sources/Fritz/Views/OrchestrationGeometry.swift`
- Test: `app/Tests/FritzTests/OrchestrationTests.swift`

**Interfaces:**
- Consumes: `ChatOrchestration.Step` from Task 1.
- Produces: `OrchestrationGeometry(steps:choice:isExpanded:width:now:)` with `arrangement`, `frames` (one per step, in order) and `height`. `Choice` is `.flow` or `.lanes`. `Arrangement` is `.collapsed`, `.flow`, `.compactFlow`, `.list` or `.lanes`. Constants: `headerHeight` 44, `columnGap` 24, `laneLabelWidth` 104.

- [ ] **Step 1: Write the failing tests**

The first test covers every possible plan of one to four tasks, including a four-step chain. Add both to `OrchestrationTests`:

```swift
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
```

- [ ] **Step 2: Run the build and see it fail**

Expected: `error: cannot find 'OrchestrationGeometry' in scope`.

- [ ] **Step 3: Add the geometry**

`app/Sources/Fritz/Views/OrchestrationGeometry.swift`:

```swift
import SwiftUI

/// Pure placement for one run. Views only draw what this returns.
struct OrchestrationGeometry: Equatable {
    /// The user's choice, saved across chats.
    enum Choice: String, CaseIterable { case flow, lanes }
    enum Arrangement: Equatable { case collapsed, flow, compactFlow, list, lanes }

    static let headerHeight: CGFloat = 44
    static let minimumTaskWidth: CGFloat = 132
    static let columnGap: CGFloat = 24
    static let laneLabelWidth: CGFloat = 104
    private static let inset: CGFloat = 14

    let arrangement: Arrangement
    /// One frame per step, in step order.
    let frames: [CGRect]
    let height: CGFloat

    init(steps: [ChatOrchestration.Step], choice: Choice, isExpanded: Bool, width: CGFloat, now: Date) {
        guard isExpanded else {
            arrangement = .collapsed
            frames = steps.indices.map { CGRect(x: 16 + CGFloat($0) * 13, y: 17.5, width: 9, height: 9) }
            height = Self.headerHeight
            return
        }
        if choice == .lanes {
            arrangement = .lanes
            (frames, height) = Self.lanes(steps, width: width, now: now)
        } else if let flow = Self.flow(steps, width: width, endWidth: 92, gap: Self.columnGap) {
            arrangement = .flow
            (frames, height) = flow
        } else if let flow = Self.flow(steps, width: width, endWidth: 34, gap: 22) {
            arrangement = .compactFlow
            (frames, height) = flow
        } else {
            arrangement = .list
            frames = steps.indices.map {
                CGRect(x: 34, y: Self.headerHeight + 4 + CGFloat($0) * 44, width: width - 34 - Self.inset, height: 38)
            }
            height = Self.headerHeight + CGFloat(steps.count) * 44 + 8
        }
    }

    /// Returns nil when task columns would be too narrow to read.
    private static func flow(_ steps: [ChatOrchestration.Step], width: CGFloat, endWidth: CGFloat,
                             gap: CGFloat) -> ([CGRect], CGFloat)? {
        let tasks = steps.filter { $0.kind == .task }
        let columns = (tasks.map(\.column).max() ?? 0) + 1
        let ends = steps.count - tasks.count
        let available = width - 2 * inset - CGFloat(ends) * endWidth - CGFloat(ends + columns - 1) * gap
        let taskWidth = min(190, available / CGFloat(columns))
        guard taskWidth >= minimumTaskWidth else { return nil }

        let taskHeight: CGFloat = 58, spacing: CGFloat = 12, endHeight: CGFloat = 54
        let rows = (0..<columns).map { column in tasks.count { $0.column == column } }
        let tallest = CGFloat(rows.max() ?? 1)
        let body = tallest * taskHeight + (tallest - 1) * spacing
        let middle = headerHeight + 4 + body / 2

        var frames: [CGRect] = []
        var placed = Array(repeating: 0, count: columns)
        var x = inset
        let firstTask = inset + CGFloat(ends - 1) * (endWidth + gap)
        for step in steps {
            switch step.kind {
            case .plan, .route:
                frames.append(CGRect(x: x, y: middle - endHeight / 2, width: endWidth, height: endHeight))
                x += endWidth + gap
            case .task:
                let count = CGFloat(rows[step.column])
                let top = middle - (count * taskHeight + (count - 1) * spacing) / 2
                frames.append(CGRect(x: firstTask + CGFloat(step.column) * (taskWidth + gap),
                                     y: top + CGFloat(placed[step.column]) * (taskHeight + spacing),
                                     width: taskWidth, height: taskHeight))
                placed[step.column] += 1
            case .answer:
                frames.append(CGRect(x: firstTask + CGFloat(columns) * (taskWidth + gap), y: middle - endHeight / 2,
                                     width: endWidth, height: endHeight))
            }
        }
        return (frames, headerHeight + body + 20)
    }

    private static func lanes(_ steps: [ChatOrchestration.Step], width: CGFloat, now: Date) -> ([CGRect], CGFloat) {
        let origin = steps.compactMap(\.start).min() ?? now
        let last = steps.compactMap(\.end).max() ?? now
        let end = steps.contains { !$0.isSettled } ? max(now, last) : last
        // A short floor keeps the first seconds from filling the whole axis.
        let span = max(6, end.timeIntervalSince(origin))
        let left = inset + laneLabelWidth + 6, right = width - 58
        let scale = (right - left) / span
        let frames = steps.enumerated().map { index, step in
            let start = step.start ?? (step.kind == .plan ? origin : end)
            let length = (step.duration(at: end) ?? 0) * scale
            let x = min(left + start.timeIntervalSince(origin) * scale, right - 8)
            return CGRect(x: x, y: headerHeight + 6 + CGFloat(index) * 28, width: max(8, min(length, right - x)), height: 20)
        }
        return (frames, headerHeight + CGFloat(steps.count) * 28 + 14)
    }
}
```

- [ ] **Step 4: Regenerate the Xcode project and run the build**

Run `mise exec -- xcodegen generate --spec app/project.yml`, then the build. Expected: `Build complete!`

- [ ] **Step 5: Commit and run the tests**

```sh
git add app
git commit -m "feat(chat): place orchestration steps in flow, list and lanes" -m "Co-Authored-By: Claude Code <noreply@anthropic.com>"
```

Tasks 1 to 3 hold all of the monitor's logic, so test them before drawing anything:

```sh
git push -u origin codex/orchestration-monitor && mise test
```

Expected: all `OrchestrationTests` pass. Fix any failure before Task 4.

---

### Task 4: Share the hover and pin popover

**Files:**
- Create: `Sources/FritzUI/FritzPreviewPopover.swift`
- Modify: `Sources/FritzUI/ChatResponseUsageFooter.swift`

**Interfaces:**
- Produces: `View.fritzPreviewPopover(isPresented:isPinned:delay:details:)`, public in `FritzUI`.

This moves the response usage button's existing behavior without changing it. Hover opens the popover, a click pins it, Escape or a click elsewhere closes it, and the pointer has 180 ms to cross into it. The new `delay` keeps the monitor's popovers from opening while the pointer passes over steps.

- [ ] **Step 1: Add the shared modifier**

`Sources/FritzUI/FritzPreviewPopover.swift`:

```swift
import SwiftUI

extension View {
    /// Previews details on hover and keeps them open while pinned.
    public func fritzPreviewPopover<Details: View>(
        isPresented: Binding<Bool>, isPinned: Binding<Bool>, delay: Duration = .zero,
        @ViewBuilder details: @escaping () -> Details
    ) -> some View {
        modifier(FritzPreviewPopover(isPresented: isPresented, isPinned: isPinned, delay: delay, details: details))
    }
}

private struct FritzPreviewPopover<Details: View>: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var isPinned: Bool
    let delay: Duration
    @ViewBuilder let details: () -> Details
    @State private var isHoveringSource = false
    @State private var isHoveringPopover = false
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .onHover { isHoveringSource = $0 }
            .popover(isPresented: $isPresented) {
                details()
                    .onHover { isHoveringPopover = $0 }
                    .focusable(isPinned)
                    .focusEffectDisabled()
                    .focused($isFocused)
                    .onExitCommand { isPresented = false }
                    .task(id: isPinned) {
                        guard isPinned else { return }
                        await Task.yield()
                        if !Task.isCancelled { isFocused = true }
                    }
            }
            .onChange(of: isPinned) { _, pinned in isPresented = pinned }
            .onChange(of: isPresented) { _, presented in
                if !presented {
                    isPinned = false
                    isHoveringPopover = false
                }
            }
            .task(id: isHoveringSource) {
                guard isHoveringSource, !isPresented else { return }
                if delay > .zero { try? await Task.sleep(for: delay) }
                if !Task.isCancelled { isPresented = true }
            }
            .task(id: shouldDismiss) {
                guard shouldDismiss else { return }
                // Give the pointer time to cross from the source to the popover.
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled, shouldDismiss else { return }
                isPresented = false
            }
    }

    private var shouldDismiss: Bool { isPresented && !isPinned && !isHoveringSource && !isHoveringPopover }
}
```

- [ ] **Step 2: Use it in the response usage button**

`Sources/FritzUI/ChatResponseUsageFooter.swift`:

```diff
@@ -47,55 +47,18 @@
     @State private var isPresented = false
     @State private var isPinned = false
-    @State private var isHoveringButton = false
-    @State private var isHoveringPopover = false
-    @FocusState private var isPopoverFocused: Bool

     public init(summary: ChatResponseUsageSummary) { self.summary = summary }

     public var body: some View {
-        Button("Response usage", systemImage: "info.circle") {
-            isPinned.toggle()
-            isPresented = isPinned
-        }
-        .modifier(FritzPanelIconControl(isEmphasized: isPresented))
-        .onHover { hovering in
-            isHoveringButton = hovering
-            if hovering { isPresented = true }
-        }
-        .popover(isPresented: $isPresented) {
-            VStack(alignment: .leading, spacing: 8) {
-                Text(summary.modelName).font(.headline)
-                ChatResponseUsageFooter(summary: summary)
-            }
-            .padding(12)
-            .frame(idealWidth: 260)
-            .onHover { isHoveringPopover = $0 }
-            .focusable(isPinned)
-            .focusEffectDisabled()
-            .focused($isPopoverFocused)
-            .onExitCommand { isPresented = false }
-            .task(id: isPinned) {
-                guard isPinned else { return }
-                await Task.yield()
-                if !Task.isCancelled { isPopoverFocused = true }
-            }
-        }
-        .onChange(of: isPresented) { _, presented in
-            if !presented {
-                isPinned = false
-                isHoveringPopover = false
+        Button("Response usage", systemImage: "info.circle") { isPinned.toggle() }
+            .modifier(FritzPanelIconControl(isEmphasized: isPresented))
+            .fritzPreviewPopover(isPresented: $isPresented, isPinned: $isPinned) {
+                VStack(alignment: .leading, spacing: 8) {
+                    Text(summary.modelName).font(.headline)
+                    ChatResponseUsageFooter(summary: summary)
+                }
+                .padding(12)
+                .frame(idealWidth: 260)
             }
-        }
-        .task(id: shouldDismissPreview) {
-            guard shouldDismissPreview else { return }
-            // Give the pointer time to cross from the button to the popover.
-            try? await Task.sleep(for: .milliseconds(180))
-            guard !Task.isCancelled, shouldDismissPreview else { return }
-            isPresented = false
-        }
-    }
-
-    private var shouldDismissPreview: Bool {
-        isPresented && !isPinned && !isHoveringButton && !isHoveringPopover
     }
 }
```

- [ ] **Step 3: Run the build**

Expected: `Build complete!`. Task 7 checks the usage button by hand.

- [ ] **Step 4: Commit**

```sh
git add Sources
git commit -m "refactor(ui): share the hover and pin popover" -m "Co-Authored-By: Claude Code <noreply@anthropic.com>"
```

---

### Task 5: Draw the monitor

**Files:**
- Create: `app/Sources/Fritz/Views/OrchestrationEdge.swift`, `OrchestrationStepView.swift`, `OrchestrationDetails.swift`, `OrchestrationMonitor.swift`

**Interfaces:**
- Consumes: `Step`, `Turn`, `headline`, `waitingReason(for:)`, `trigger(of:)` (Task 1), `OrchestrationGeometry` (Task 3), `fritzPreviewPopover` (Task 4).
- Produces: `OrchestrationMonitor(steps:turn:usage:timeline:isExpanded:activityDetails:)`, where `activityDetails` builds a view from an activity ID.

Keep these details. Each one fixes a problem found in the prototype:

- `geometryGroup()` keeps text attached to its card while the layout changes.
- The first width measurement disables animation. Otherwise every monitor slides in from the default width.
- Cards have an opaque background, and connections turn only in the last gap. Otherwise a connection that skips a column runs through the text of the card between.
- Lanes shows the state symbol beside each name. Bar color alone would not identify a state.

There is no unit test here: the logic is covered by Tasks 1 to 3, and Task 7 checks the drawing in the app.

- [ ] **Step 1: Add connections**

`app/Sources/Fritz/Views/OrchestrationEdge.swift`:

```swift
import SwiftUI

/// A connection between two steps. Its endpoints animate with the step frames.
struct OrchestrationEdge: Shape {
    enum Route: Equatable {
        /// Left to right between columns.
        case flow
        /// Through the left margin of the vertical list.
        case margin
        /// Down from the end of one bar to the start of another.
        case elbow
    }

    var from: CGPoint
    var to: CGPoint
    let route: Route

    init(from source: CGRect, to target: CGRect, route: Route) {
        self.route = route
        switch route {
        case .flow:
            from = CGPoint(x: source.maxX, y: source.midY)
            to = CGPoint(x: target.minX, y: target.midY)
        case .margin:
            from = CGPoint(x: source.minX, y: source.midY)
            to = CGPoint(x: target.minX, y: target.midY)
        case .elbow:
            from = CGPoint(x: source.maxX, y: source.midY)
            to = CGPoint(x: target.minX + 4, y: target.midY < source.midY ? target.maxY : target.minY)
        }
    }

    var animatableData: AnimatablePair<CGPoint.AnimatableData, CGPoint.AnimatableData> {
        get { .init(from.animatableData, to.animatableData) }
        set {
            from.animatableData = newValue.first
            to.animatableData = newValue.second
        }
    }

    func path(in _: CGRect) -> Path {
        Path { path in
            path.move(to: from)
            switch route {
            case .flow:
                // Pass below or above skipped columns, then turn in the last gap.
                let turn = max(from.x, to.x - OrchestrationGeometry.columnGap)
                let middle = (turn + to.x) / 2
                path.addLine(to: CGPoint(x: turn, y: from.y))
                path.addCurve(to: to, control1: CGPoint(x: middle, y: from.y), control2: CGPoint(x: middle, y: to.y))
            case .margin:
                let bend = 9 + min(20, abs(to.y - from.y) / 10)
                path.addCurve(to: to, control1: CGPoint(x: from.x - bend, y: from.y),
                              control2: CGPoint(x: to.x - bend, y: to.y))
            case .elbow:
                path.addLine(to: CGPoint(x: to.x, y: from.y))
                path.addLine(to: to)
            }
        }
    }
}

struct OrchestrationEdgeView: View {
    let edge: OrchestrationEdge
    let source: ChatOrchestration.Status
    let target: ChatOrchestration.Status
    let animates: Bool

    private var isLive: Bool { target == .running && edge.route != .elbow }

    var body: some View {
        let isSolid = isLive || edge.route == .elbow || (source == .completed && target != .queued && target != .notStarted)
        edge.stroke(isLive ? AnyShapeStyle(.tint.opacity(0.7)) : AnyShapeStyle(.primary.opacity(0.25)),
                    style: StrokeStyle(lineWidth: isLive ? 1.75 : 1.25, dash: isSolid ? [] : [3, 4]))
        if isLive, animates {
            TimelineView(.animation(minimumInterval: 1 / 30)) { timeline in
                let head = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
                edge.trim(from: max(0, head - 0.18), to: head)
                    .stroke(.tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
            }
        }
    }
}
```

- [ ] **Step 2: Add the step view**

`app/Sources/Fritz/Views/OrchestrationStepView.swift`:

```swift
import SwiftUI

/// One step in any arrangement. The same view becomes a node, row, bar or dot,
/// so SwiftUI can animate between them.
struct OrchestrationStepView: View {
    let step: ChatOrchestration.Step
    let arrangement: OrchestrationGeometry.Arrangement
    let now: Date
    let isSelected: Bool
    let animates: Bool

    private var isMuted: Bool { step.isPending }
    private var isDot: Bool { arrangement == .collapsed }

    private var radius: CGFloat {
        switch arrangement {
        case .collapsed: 4.5
        case .lanes: 6
        case .list: 10
        case .flow, .compactFlow: 13
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape.fill(fill)
            .background { if !isDot { shape.fill(ChatVisualStyle.pageBackground) } }
            .overlay { shape.strokeBorder(.primary.opacity(isMuted ? (isDot ? 0.45 : 0.18) : 0), lineWidth: isDot ? 1.5 : 1) }
            .overlay { if step.status == .running, !isDot { RunningOutline(radius: radius, animates: animates) } }
            .overlay { if isSelected { shape.strokeBorder(.tint, lineWidth: 2) } }
            .overlay { content.transition(.opacity) }
            .contentShape(shape)
            // Text moves with its card when the arrangement changes.
            .geometryGroup()
    }

    private var fill: AnyShapeStyle {
        if step.status == .running { return AnyShapeStyle(.tint.opacity(isDot || arrangement == .lanes ? 0.9 : 0.16)) }
        if isMuted { return AnyShapeStyle(.clear) }
        if isDot { return step.status.needsAttention ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary.opacity(0.55)) }
        if arrangement == .lanes {
            return step.status.needsAttention ? AnyShapeStyle(.orange.opacity(0.7)) : AnyShapeStyle(.primary.opacity(0.2))
        }
        return AnyShapeStyle(.primary.opacity(0.08))
    }

    @ViewBuilder private var content: some View {
        switch arrangement {
        case .collapsed: EmptyView()
        case .flow: node
        case .compactFlow: if step.kind == .task { node } else { symbol }
        case .list: row
        case .lanes: readMarks
        }
    }

    private var symbol: some View { OrchestrationSymbol(status: step.status, animates: animates) }

    private var title: some View {
        Text(verbatim: step.title)
            .fontWeight(.medium)
            .foregroundStyle(isMuted ? .secondary : .primary)
            .truncationMode(.middle)
    }

    @ViewBuilder private var model: some View {
        if let source = step.source { Image(systemName: Self.sourceSymbol(source)).imageScale(.small) }
        if let model = step.shortModel { Text(verbatim: model) }
    }

    @ViewBuilder private var timing: some View {
        if let duration = step.duration(at: now) {
            Text(Self.short(duration)).monospacedDigit().contentTransition(.numericText())
        } else if isMuted {
            Text(step.status.label)
        }
    }

    private var node: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                symbol
                title
                Spacer(minLength: 0)
                readDots
            }
            HStack(spacing: 4) {
                model
                Spacer(minLength: 0)
                if step.kind == .task { timing.fixedSize() }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .font(.callout)
        .padding(.horizontal, 10)
    }

    private var row: some View {
        HStack(spacing: 6) {
            symbol
            title.layoutPriority(1)
            Spacer(minLength: 4)
            readDots
            HStack(spacing: 4) { model }.font(.caption).foregroundStyle(.secondary)
            timing.font(.caption).foregroundStyle(.secondary).fixedSize().frame(minWidth: 40, alignment: .trailing)
        }
        .lineLimit(1)
        .font(.callout)
        .padding(.horizontal, 10)
    }

    @ViewBuilder private var readDots: some View {
        if !step.reads.isEmpty {
            HStack(spacing: 3) {
                ForEach(step.reads) { read in
                    Circle()
                        .fill(read.status == .running ? AnyShapeStyle(.tint) : read.status == .failed
                            ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        .frame(width: 5, height: 5)
                        .transition(.scale.combined(with: .opacity))
                }
            }
        }
    }

    private var readMarks: some View {
        GeometryReader { proxy in
            if let start = step.start, let total = step.duration(at: now), total > 0 {
                ForEach(step.reads) { read in
                    if let began = read.start {
                        let length = max(0, (read.end ?? now).timeIntervalSince(began))
                        RoundedRectangle(cornerRadius: 2)
                            .fill(.primary.opacity(0.35))
                            .frame(width: max(2, proxy.size.width * length / total), height: 8)
                            .offset(x: proxy.size.width * began.timeIntervalSince(start) / total, y: 6)
                    }
                }
            }
        }
        .clipShape(.rect(cornerRadius: radius))
    }

    static func short(_ duration: TimeInterval) -> String {
        if duration < 10 { return String(format: "%.1fs", duration) }
        let seconds = Int(duration.rounded())
        return seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s"
    }

    static func sourceSymbol(_ source: String) -> String {
        switch source {
        case "calendar": "calendar"
        case "reminders": "checklist"
        case "mail": "envelope"
        case "history": "clock.arrow.circlepath"
        case "web": "globe"
        case "folder": "folder"
        default: "sparkle"
        }
    }
}

struct OrchestrationSymbol: View {
    let status: ChatOrchestration.Status
    let animates: Bool

    var body: some View {
        Image(systemName: status.symbol)
            .contentTransition(.symbolEffect(.replace))
            .symbolEffect(.rotate, options: .repeat(.continuous), isActive: status == .running && animates)
            .foregroundStyle(color)
            .font(.system(size: 11, weight: .semibold))
            .frame(width: 15)
    }

    private var color: AnyShapeStyle {
        if status == .running { return AnyShapeStyle(.tint) }
        return status.needsAttention ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)
    }
}

private struct RunningOutline: View {
    let radius: CGFloat
    let animates: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if !animates {
            shape.strokeBorder(.tint, lineWidth: 1.5)
        } else {
            TimelineView(.animation(minimumInterval: 1 / 30)) { timeline in
                let turn = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.4) / 2.4
                shape.strokeBorder(.tint.opacity(0.35), lineWidth: 1.5)
                shape.strokeBorder(.tint, lineWidth: 1.5)
                    .mask {
                        AngularGradient(colors: [.clear, .clear, .black, .clear], center: .center, angle: .degrees(turn * 360))
                    }
            }
        }
    }
}
```

- [ ] **Step 3: Add details, keyboard and VoiceOver**

`app/Sources/Fritz/Views/OrchestrationDetails.swift`:

```swift
import FritzUI
import SwiftUI

/// Hover, click, keyboard and VoiceOver access to one step's details.
struct OrchestrationStepInteraction<ActivityDetails: View>: ViewModifier {
    let step: ChatOrchestration.Step
    let dependencies: [String]
    let waiting: String?
    let now: Date
    let isEnabled: Bool
    @Binding var isPinned: Bool
    let move: (Int) -> Void
    @ViewBuilder let activityDetails: (String) -> ActivityDetails
    @State private var isPresented = false

    func body(content: Content) -> some View {
        content
            .onTapGesture { isPinned.toggle() }
            .fritzPreviewPopover(isPresented: $isPresented, isPinned: $isPinned, delay: .milliseconds(250)) {
                OrchestrationDetails(step: step, dependencies: dependencies, waiting: waiting, now: now, isPinned: isPinned,
                                     activityDetails: activityDetails)
            }
            .focusable(isEnabled)
            .focusEffectDisabled()
            .onKeyPress(keys: [.leftArrow, .upArrow]) { _ in move(-1); return .handled }
            .onKeyPress(keys: [.rightArrow, .downArrow]) { _ in move(1); return .handled }
            .onKeyPress(.space) { isPinned.toggle(); return .handled }
            .allowsHitTesting(isEnabled)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: "Show Details") { isPinned = true }
            .accessibilityHidden(!isEnabled)
    }

    private var spoken: String {
        let time = step.duration(at: now).map {
            Duration.seconds($0.rounded()).formatted(.units(allowed: [.minutes, .seconds], width: .wide))
        }
        return [step.title, step.status.label, step.sourceName, step.shortModel, time, waiting]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

struct OrchestrationDetails<ActivityDetails: View>: View {
    let step: ChatOrchestration.Step
    let dependencies: [String]
    let waiting: String?
    let now: Date
    let isPinned: Bool
    @ViewBuilder let activityDetails: (String) -> ActivityDetails
    @State private var showsActivity = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(verbatim: step.title).font(.headline)
                Spacer(minLength: 16)
                Text([step.status.label, waiting].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.secondary)
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                row("Model", step.model)
                row("Role", [step.role, step.reason].compactMap { $0 }.joined(separator: " · "))
                row("Source", step.sourceName)
                row("After", dependencies.formatted(.list(type: .and)))
                row("Time", step.duration(at: now).map(OrchestrationStepView.short))
                row("Usage", usage)
                if step.corrected { row("Retry", "Repeated a missing read") }
            }
            if !step.reads.isEmpty {
                Divider()
                ForEach(step.reads) { read in
                    HStack {
                        Text(verbatim: read.title)
                        Spacer(minLength: 16)
                        Text(read.status == .completed ? duration(of: read) : read.status.label).foregroundStyle(.secondary)
                    }
                }
            }
            if isPinned, let id = step.activityID {
                DisclosureGroup("Activity", isExpanded: $showsActivity) { activityDetails(id) }
            }
        }
        .font(.callout)
        .monospacedDigit()
        .padding(14)
        .frame(minWidth: 250, maxWidth: showsActivity ? 480 : 320)
    }

    @ViewBuilder private func row(_ title: LocalizedStringKey, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            GridRow {
                Text(title).foregroundStyle(.secondary)
                Text(verbatim: value).gridColumnAlignment(.trailing).frame(maxWidth: .infinity, alignment: .trailing)
                    .textSelection(.enabled)
            }
        }
    }

    private var usage: String? {
        let cost = step.costUSD.flatMap { $0 > 0 ? $0.formatted(.currency(code: "USD").precision(.fractionLength(4))) : nil }
        let parts = [step.tokens.map { "\($0.formatted()) tokens" }, cost].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func duration(of read: ChatOrchestration.Read) -> String {
        guard let start = read.start, let end = read.end else { return read.status.label }
        return OrchestrationStepView.short(max(0, end.timeIntervalSince(start)))
    }
}
```

- [ ] **Step 4: Add the monitor**

`app/Sources/Fritz/Views/OrchestrationMonitor.swift`:

```swift
import Fritz
import FritzUI
import SwiftUI

/// A live or finished run. It has no store: callers supply steps and actions.
struct OrchestrationMonitor<ActivityDetails: View>: View {
    let steps: [ChatOrchestration.Step]
    let turn: ChatOrchestration.Turn
    var usage: ChatResponseUsageSummary?
    var timeline: [ChatOrchestration.Line] = []
    @Binding var isExpanded: Bool
    @ViewBuilder let activityDetails: (String) -> ActivityDetails

    @AppStorage("orchestrationLayout") private var choice = OrchestrationGeometry.Choice.flow
    @State private var measuredWidth: CGFloat?
    @State private var isVisible = true
    @State private var pinned: String?
    @FocusState private var focused: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var width: CGFloat { measuredWidth ?? ChatVisualStyle.contentMaxWidth - 2 * ChatVisualStyle.horizontalPadding }
    private var animates: Bool { isVisible && !reduceMotion }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1, paused: !turn.isActive || !isVisible)) { clock in
            let now = turn.isActive ? clock.date : steps.compactMap(\.end).max() ?? clock.date
            card(OrchestrationGeometry(steps: steps, choice: choice, isExpanded: isExpanded, width: width, now: now), now: now)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { newWidth in
            // The first measurement is not a change the user made.
            var transaction = Transaction()
            transaction.disablesAnimations = measuredWidth == nil
            withTransaction(transaction) { measuredWidth = newWidth }
        }
        .onScrollVisibilityChange(threshold: 0.01) { isVisible = $0 }
        .onChange(of: turn.isActive) { _, isActive in
            if !isActive { AccessibilityNotification.Announcement(steps.headline).post() }
        }
        .onChange(of: steps.filter { $0.status == .failed }.map(\.title)) { old, new in
            guard turn.isActive, let failed = new.first(where: { !old.contains($0) }) else { return }
            AccessibilityNotification.Announcement("\(failed) failed").post()
        }
    }

    private func card(_ geometry: OrchestrationGeometry, now: Date) -> some View {
        ZStack(alignment: .topLeading) {
            header(now: now)
            if isExpanded {
                edges(geometry).transition(.opacity)
                if geometry.arrangement == .lanes { laneLabels(geometry, now: now).transition(.opacity) }
            }
            OrchestrationLayout(geometry: geometry) {
                ForEach(steps) { step in stepView(step, arrangement: geometry.arrangement, now: now) }
            }
            .id(reduceMotion ? geometry.arrangement : .flow)
            .transition(.opacity)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: geometry.height, alignment: .top)
        .background(ChatVisualStyle.quieterFill, in: .rect(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(ChatVisualStyle.hairline) }
        .clipShape(.rect(cornerRadius: 18, style: .continuous))
        .animation(reduceMotion ? nil : .linear(duration: 1), value: now)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.45, bounce: 0.18), value: geometry.arrangement)
        .animation(.snappy, value: steps.map(\.status))
        .contextMenu {
            if !timeline.isEmpty { Button("Copy Timeline", systemImage: "doc.on.doc", action: copyTimeline) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Orchestration")
    }

    // MARK: Header

    private func header(now: Date) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                if isExpanded {
                    Image(systemName: OrchestrationButton.systemImage).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                Text(verbatim: steps.headline).fontWeight(.medium).lineLimit(1).contentTransition(.opacity)
            }
            .padding(.leading, isExpanded ? 0 : CGFloat(steps.count) * 13 + 8)
            Spacer(minLength: 4)
            Text(metrics(now: now))
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                .contentTransition(.numericText()).lineLimit(1).fixedSize()
            if isExpanded {
                Picker("Layout", selection: $choice) {
                    Text("Flow").tag(OrchestrationGeometry.Choice.flow)
                    Text("Lanes").tag(OrchestrationGeometry.Choice.lanes)
                }
                .labelsHidden().pickerStyle(.segmented).controlSize(.small).fixedSize()
            }
            FritzIconButton(isExpanded ? "Collapse" : "Expand") { isExpanded.toggle() } icon: {
                Image(systemName: "chevron.down").rotationEffect(.degrees(isExpanded ? 0 : -90)).frame(width: 12, height: 12)
            }
            .controlSize(.small)
        }
        .font(.callout)
        .padding(.leading, 16).padding(.trailing, 10)
        .frame(height: OrchestrationGeometry.headerHeight)
    }

    private func metrics(now: Date) -> String {
        let elapsed = turn.elapsed ?? steps.first?.start.map { max(0, now.timeIntervalSince($0)) }
        var parts = elapsed.map { ["\(max(1, Int($0.rounded())))s"] } ?? []
        if let elapsed, elapsed >= 60 { parts = [OrchestrationStepView.short(elapsed)] }
        if width >= 600, let usage {
            if usage.usage.knownTokens > 0 {
                parts.append("\(usage.usage.knownTokens.formatted(.number.notation(.compactName))) tokens")
            }
            if let cost = usage.costUSD, cost > 0 {
                parts.append(cost.formatted(.currency(code: "USD").precision(.fractionLength(cost < 0.01 ? 4 : 2))))
            }
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Steps

    private func stepView(_ step: ChatOrchestration.Step, arrangement: OrchestrationGeometry.Arrangement, now: Date) -> some View {
        let dependencies = steps.filter { step.kind == .task && $0.kind == .task && step.needs.contains($0.id) }.map(\.title)
        return OrchestrationStepView(step: step, arrangement: arrangement, now: now, isSelected: focused == step.id,
                              animates: animates)
            .modifier(OrchestrationStepInteraction(
                step: step, dependencies: dependencies, waiting: steps.waitingReason(for: step), now: now, isEnabled: isExpanded,
                isPinned: Binding { pinned == step.id } set: { pinned = $0 ? step.id : nil },
                move: move, activityDetails: activityDetails))
            .focused($focused, equals: step.id)
    }

    private func move(_ offset: Int) {
        guard let index = steps.firstIndex(where: { $0.id == focused }) else { return }
        focused = steps[min(max(index + offset, 0), steps.count - 1)].id
    }

    private func laneLabels(_ geometry: OrchestrationGeometry, now: Date) -> some View {
        ForEach(Array(zip(steps, geometry.frames)), id: \.0.id) { step, frame in
            HStack(spacing: 4) {
                OrchestrationSymbol(status: step.status, animates: animates)
                Text(verbatim: step.title).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(step.isPending ? .secondary : .primary)
            }
            .frame(width: OrchestrationGeometry.laneLabelWidth, height: frame.height, alignment: .leading)
            .offset(x: 14, y: frame.minY)
            if step.isPending {
                Text(step.status.label).foregroundStyle(.secondary)
                    .frame(width: frame.minX - 6, height: frame.height, alignment: .trailing)
                    .offset(y: frame.minY)
            } else if let duration = step.duration(at: now) {
                Text(OrchestrationStepView.short(duration)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                    .frame(height: frame.height)
                    .offset(x: frame.maxX + 6, y: frame.minY)
            }
        }
        .font(.caption)
        .accessibilityHidden(true)
    }

    private func edges(_ geometry: OrchestrationGeometry) -> some View {
        let frames = Dictionary(uniqueKeysWithValues: zip(steps.map(\.id), geometry.frames))
        let isLanes = geometry.arrangement == .lanes
        let route: OrchestrationEdge.Route = isLanes ? .elbow : geometry.arrangement == .list ? .margin : .flow
        return ForEach(steps) { step in
            let sources = isLanes ? [steps.trigger(of: step)].compactMap { $0 } : steps.filter { step.needs.contains($0.id) }
            ForEach(sources) { source in
                if let from = frames[source.id], let to = frames[step.id] {
                    OrchestrationEdgeView(edge: OrchestrationEdge(from: from, to: to, route: route),
                                          source: source.status, target: step.status, animates: animates)
                }
            }
        }
        .id(route)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func copyTimeline() {
        guard let first = timeline.first else { return }
        let text = timeline.map { line in
            String(format: "+%.2fs ", line.event.date.timeIntervalSince(first.event.date)) + "\(line.subject) · \(line.event.label)"
        }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Places each step at its computed frame.
private struct OrchestrationLayout: Layout {
    let geometry: OrchestrationGeometry

    func sizeThatFits(proposal: ProposedViewSize, subviews _: Subviews, cache _: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? geometry.frames.map(\.maxX).max() ?? 0, height: geometry.height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        for (subview, frame) in zip(subviews, geometry.frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }
}
```

- [ ] **Step 5: Regenerate the Xcode project and run the build**

Run `mise exec -- xcodegen generate --spec app/project.yml`, then the build. Expected: `Build complete!`

- [ ] **Step 6: Commit**

```sh
git add app
git commit -m "feat(chat): draw a live orchestration monitor" -m "Co-Authored-By: Claude Code <noreply@anthropic.com>"
```

---

### Task 6: Use it in live and saved replies

**Files:**
- Create: `app/Sources/Fritz/Views/ChatOrchestrationReply.swift`
- Modify: `app/Sources/Fritz/Views/ChatMessageRow.swift`, `app/Sources/Fritz/Views/ChatView.swift`, `app/Sources/Fritz/Views/ChatCompletedWorkDisclosure.swift`
- Delete: `app/Sources/Fritz/Views/ChatOrchestrationView.swift`
- Test: `app/Tests/FritzTests/OrchestrationTests.swift`

**Interfaces:**
- Consumes: `OrchestrationMonitor` (Task 5), `ChatMessage.orchestration` (Task 2), `orchestrationTurn(isActive:modelName:)` (Task 1).
- Produces: `ChatOrchestrationReply(message:isActive:liveActivities:modelName:repository:)`.

`ChatOrchestrationReply` stays at the same position in `ChatMessageRow` before and after the response ends. That keeps its state, so the monitor does not collapse or jump when the answer finishes. Replies saved before this change have no summary. They keep “Worked for…”, with the monitor inside.

- [ ] **Step 1: Add the reply view**

`app/Sources/Fritz/Views/ChatOrchestrationReply.swift`:

```swift
import SwiftUI

/// A reply's run while it is live and after it is saved. Both states share one
/// view, so finishing a response leaves the monitor exactly as the user had it.
struct ChatOrchestrationReply: View {
    let message: ChatMessage
    let isActive: Bool
    let liveActivities: [ChatToolActivity]
    let modelName: String?
    let repository: ChatRepository
    @State private var activities: [ChatToolActivity] = []
    @State private var isExpanded: Bool
    @State private var error: String?

    init(message: ChatMessage, isActive: Bool, liveActivities: [ChatToolActivity], modelName: String?,
         repository: ChatRepository) {
        self.message = message
        self.isActive = isActive
        self.liveActivities = liveActivities
        self.modelName = modelName
        self.repository = repository
        _isExpanded = State(initialValue: isActive)
    }

    var body: some View {
        let turn = message.orchestrationTurn(isActive: isActive, modelName: modelName)
        let work = ChatOrchestration(activities: activities, isActive: isActive, wasStopped: message.wasStoppedByUser)
        let steps = work.steps(in: turn)
        VStack(alignment: .leading, spacing: 10) {
            OrchestrationMonitor(steps: steps.isEmpty ? message.orchestration?.placeholders ?? [] : steps,
                                 turn: turn, usage: message.usageSummary, timeline: work.timeline,
                                 isExpanded: Binding { isExpanded && !steps.isEmpty } set: { isExpanded = $0 }) { id in
                if let tool = activities.first(where: { $0.id == id }) {
                    ChatStoredToolDetails(activity: tool, isActive: isActive, entryID: message.id, repository: repository)
                }
            }
            if let error {
                HStack {
                    Text(error).foregroundStyle(.secondary)
                    Button("Retry") { Task { await load() } }
                }
            }
            if isExpanded, !work.other.isEmpty {
                ChatActivityRow(activities: work.other, maximumActivityCount: isActive ? 6 : nil, turn: turn,
                                entryID: message.id, repository: repository)
            }
        }
        // The store clears live activity when the response ends. Keep the last set.
        .onChange(of: liveActivities, initial: true) { _, live in
            if isActive, !live.isEmpty { activities = live }
        }
        .task(id: isExpanded) {
            if isExpanded, !isActive, activities.isEmpty { await load() }
        }
    }

    private func load() async {
        error = nil
        do { activities = try await repository.tools(message.id) }
        catch { self.error = "Could not load this run. \(error.localizedDescription)" }
    }
}
```

- [ ] **Step 2: Show it in the transcript**

`app/Sources/Fritz/Views/ChatMessageRow.swift`:

```diff
@@ -9,4 +9,5 @@
     let activity: ChatTurnActivity?
     let activeTools: [ChatToolActivity]
+    let modelName: String?
     let repository: ChatRepository
     let openBody: () -> Void
@@ -31,8 +32,12 @@
                 if !message.content.isEmpty { ChatUserMessage(content: message.content) }
             } else {
-                if isActive {
-                    if let activity { ChatTurnStatus(activity: activity) }
+                if isActive, let activity { ChatTurnStatus(activity: activity) }
+                if message.orchestration != nil || activeTools.contains(where: { $0.workerEvent?.plan != nil }) {
+                    ChatOrchestrationReply(message: message, isActive: isActive, liveActivities: activeTools,
+                                           modelName: modelName, repository: repository)
+                } else if isActive {
                     if !activeTools.isEmpty {
-                        ChatActivityRow(activities: activeTools, entryID: message.id, repository: repository)
+                        ChatActivityRow(activities: activeTools, turn: message.orchestrationTurn(isActive: true),
+                                        entryID: message.id, repository: repository)
                     }
                 } else if wasStopped || message.elapsedTime != nil || message.toolCount > 0 {
@@ -83,14 +88,13 @@
     let activities: [ChatToolActivity]
     let maximumActivityCount: Int?
-    let isActive: Bool
-    let wasStopped: Bool
+    let turn: ChatOrchestration.Turn
     let entryID: UUID
     let repository: ChatRepository
+    @State private var isExpanded = true

     init(
         activities: [ChatToolActivity],
         maximumActivityCount: Int? = 6,
-        isActive: Bool = true,
-        wasStopped: Bool = false,
+        turn: ChatOrchestration.Turn,
         entryID: UUID,
         repository: ChatRepository
@@ -98,6 +102,5 @@
         self.activities = activities
         self.maximumActivityCount = maximumActivityCount
-        self.isActive = isActive
-        self.wasStopped = wasStopped
+        self.turn = turn
         self.entryID = entryID
         self.repository = repository
@@ -105,8 +108,10 @@

     var body: some View {
-        let work = ChatOrchestration(activities: activities, isActive: isActive, wasStopped: wasStopped)
+        let work = ChatOrchestration(activities: activities, isActive: turn.isActive, wasStopped: turn.wasStopped)
         if !work.workers.isEmpty {
-            ChatOrchestrationView(work: work) { tool in
-                ChatStoredToolDetails(activity: tool, isActive: isActive, entryID: entryID, repository: repository)
+            OrchestrationMonitor(steps: work.steps(in: turn), turn: turn, timeline: work.timeline, isExpanded: $isExpanded) { id in
+                if let tool = activities.first(where: { $0.id == id }) {
+                    ChatStoredToolDetails(activity: tool, isActive: turn.isActive, entryID: entryID, repository: repository)
+                }
             }
         }
@@ -119,10 +124,10 @@
                 FritzUI.ChatActivity(id: $0.id,
                     title: $0.progressTitle,
-                    status: $0.status(isActive: isActive).presentation,
+                    status: $0.status(isActive: turn.isActive).presentation,
                     hasDetails: true, systemImage: $0.systemImage)
             }, maximumActivityCount: maximumActivityCount, showsHeading: false
         ) { item in
             if let tool = activities.first(where: { $0.id == item.id }) {
-                ChatStoredToolDetails(activity: tool, isActive: isActive, entryID: entryID, repository: repository)
+                ChatStoredToolDetails(activity: tool, isActive: turn.isActive, entryID: entryID, repository: repository)
             }
         }
@@ -178,5 +183,5 @@
 }

-private struct ChatStoredToolDetails: View {
+struct ChatStoredToolDetails: View {
     let activity: ChatToolActivity
     let isActive: Bool
```

`app/Sources/Fritz/Views/ChatView.swift`:

```diff
@@ -301,4 +301,5 @@
                     activity: isActive ? store.activity : nil,
                     activeTools: isActive ? store.activeTools : [],
+                    modelName: isActive ? store.selectedModel?.displayName : nil,
                     repository: store.repository,
                     openBody: { bodyEntry = message },
```

`app/Sources/Fritz/Views/ChatCompletedWorkDisclosure.swift`:

```diff
@@ -8,5 +8,5 @@
     var body: some View {
         FritzUI.ChatCompletedWorkDisclosure(summary: message.workSummary, hasActivities: message.toolCount > 0) {
-            StoredChatActivities(id: message.id, wasStopped: message.wasStoppedByUser, repository: repository)
+            StoredChatActivities(message: message, repository: repository)
         }
     }
@@ -14,6 +14,5 @@

 private struct StoredChatActivities: View {
-    let id: UUID
-    let wasStopped: Bool
+    let message: ChatMessage
     let repository: ChatRepository
     @State private var activities: [ChatToolActivity]?
@@ -24,5 +23,6 @@
             if let activities {
                 ChatActivityRow(activities: activities, maximumActivityCount: nil,
-                                isActive: false, wasStopped: wasStopped, entryID: id, repository: repository)
+                                turn: message.orchestrationTurn(isActive: false), entryID: message.id,
+                                repository: repository)
             } else if let error {
                 Text(error).foregroundStyle(.secondary)
@@ -30,5 +30,5 @@
         }
         .task {
-            do { activities = try await repository.tools(id) }
+            do { activities = try await repository.tools(message.id) }
             catch { self.error = error.localizedDescription }
         }
```

- [ ] **Step 3: Delete the old view and its layout test**

`testEveryPlanFitsItsWidthWithoutOverlap` replaces the old test.

```sh
git rm app/Sources/Fritz/Views/ChatOrchestrationView.swift
```

In `app/Tests/FritzTests/OrchestrationTests.swift`, delete `testMonitorLaysOutExpandedPlanAtNarrowAndRegularWidths` and the `import SwiftUI` line, which only that test used.

- [ ] **Step 4: Regenerate the Xcode project and run the build**

Run `mise exec -- xcodegen generate --spec app/project.yml`, then the build. Expected: `Build complete!`. `grep -rn ChatOrchestrationView app` prints nothing.

- [ ] **Step 5: Commit**

```sh
git add app
git commit -m "feat(chat): show the monitor in live and saved replies" -m "Co-Authored-By: Claude Code <noreply@anthropic.com>"
```

---

### Task 7: Add a worker plan to watch, document it and verify the app

**Files:**
- Modify: `tests/coding_provider.py`, `docs/chat.md`, `docs/protocol.md`, `docs/decision-models.md`, `docs/agents/ui-verification.md`, `docs/agents/runtime-verification.md`

**Interfaces:**
- Produces: the mock model `workers-monitor` and the `--worker-delay SECONDS` option.

- [ ] **Step 1: Add the mock plan**

`tests/coding_provider.py`:

```diff
@@ -9,4 +9,5 @@
     # Both independent workers must reach the provider before either receives an answer.
     parallel_workers = threading.Barrier(2, timeout=8)
+    worker_delay = 0

     def worker_reply(self, model, payload, history, results):
@@ -38,4 +39,19 @@
                 return None, json.loads(results[0]["content"])["reminders"][0]["title"]
             return None, " / ".join(reports[key]["report"].strip() for key in ("events", "deadlines"))
+        if model == "workers-monitor":
+            if "run_workers" in tools:
+                if n:
+                    return None, "Monitor check complete."
+                second = "Skip the read" if "without evidence" in prompt else "Read notes"
+                return ("run_workers", {"tasks": [
+                    {"id": "notes", "task": "Read notes", "source": "folder", "depends_on": []},
+                    {"id": "checklist", "task": second, "source": "folder", "depends_on": []},
+                    {"id": "review", "task": "Review", "source": "none", "depends_on": []},
+                    {"id": "conflicts", "task": "Compare", "source": "none", "depends_on": ["notes", "checklist"]},
+                ]}), ""
+            time.sleep(self.worker_delay)
+            if tools and not n and json.loads(prompt)["assignment"] == "Read notes":
+                return ("read_file", {"path": "hello.txt"}), ""
+            return None, "Done."
         if "run_workers" in tools:
             task = {"id": "notes", "task": "Read notes", "source": "folder", "depends_on": []}
@@ -133,5 +149,5 @@
             self.send_header("Content-Type", "application/json")
             self.end_headers()
-            self.wfile.write(json.dumps({"data": [{"id": name, "name": name} for name in ["coding-test", "cancel-command", "fritz-test", "live-browser", "read-only-tab", "calendar-test", "decision-test"]]}).encode())
+            self.wfile.write(json.dumps({"data": [{"id": name, "name": name} for name in ["coding-test", "cancel-command", "fritz-test", "live-browser", "read-only-tab", "calendar-test", "decision-test", "workers-monitor"]]}).encode())
         else:
             super().do_GET()
@@ -403,5 +419,9 @@

 if __name__ == "__main__":
+    import argparse
     from http.server import ThreadingHTTPServer
+    parser = argparse.ArgumentParser()
+    parser.add_argument("--worker-delay", type=float, default=0, help="seconds before each workers-monitor worker reply")
+    CodingProvider.worker_delay = parser.parse_args().worker_delay
     server = ThreadingHTTPServer(("127.0.0.1", 0), CodingProvider)
     print(server.server_address[1], flush=True)
```

- [ ] **Step 2: Update the documentation**

`docs/chat.md`:

```diff
@@ -315,12 +315,19 @@
 ### Monitor a plan

-When Fritz accepts a worker plan, **Orchestration** appears in the reply.
-Expand or collapse it while chat runs. It lists tasks in plan order, including
-queued tasks, their sources and dependencies. If automatic routing is on,
-you can follow model selection. Each running worker shows its model and role.
-Read activity appears under the worker that requested it.
-Open **Timeline** for elapsed time, reported tokens and known costs per call.
-These records stay with the reply in the transcript, including after interruption.
-Earlier replies can show activity without a timeline.
+When Fritz accepts a worker plan, a live diagram appears in the reply. It
+shows **Plan**, **Route** when automatic routing is on, each task and
+**Answer**. The header names what is running and the elapsed time.
+
+- **Flow** connects each task to the tasks it needs. In a narrow window it
+  becomes a list.
+- **Lanes** shows when each step ran and for how long, with reads marked
+  inside. A line enters each bar from the step that let it start.
+- Collapse the monitor to one line with a dot per step.
+
+Fritz remembers your choice of Flow or Lanes. Hover over a step for its model,
+role, the reason it was chosen, reads, tokens and cost. Click to keep the
+details open and to see activity. With the keyboard, use the arrow keys to move
+between steps and Space to open details. Right-click the monitor and choose
+**Copy Timeline** for a text record of every event.

 A worker assigned a source must read it successfully. Fritz can make one
@@ -328,12 +335,13 @@
 **Partial** means some reads failed. **Insufficient evidence** means none
 succeeded. These checks establish that a read succeeded, without verifying
-the interpretation of the result. Incomplete work leaves dependent tasks **Blocked**. If routing fails,
-workers show **Not started**. Choose the info button for activity details.
+the interpretation of the result. A task whose dependencies did not complete is
+**Not started**, and so is every task when routing fails.
 **Stop** in the composer cancels the chat and all its workers. Changes to
 worker settings apply to the next message.

-After the turn, expand the reply’s work summary to review the plan, including
-after reopening the chat. The monitor records status and model information.
-Assignments, read contents and worker reports stay out of the activity log.
+The monitor stays as you left it when the answer finishes. After you reopen the
+chat it starts collapsed; expand it to review the run. It records status and
+model information. Assignments, read contents and worker reports stay out of
+the activity log. Earlier replies can show steps without times.

 ## Attachments
```

`docs/protocol.md`:

```diff
@@ -600,5 +600,8 @@
 Routing and worker usage carry `executionCallId`, matching the activity's
 `toolCallId`. The app journals typed starts, finishes and per-call model
-usage in `projects.sqlite` under `execution_events` version 1. A start or end
+usage in `projects.sqlite` under `execution_events` version 1. Version 2 adds
+the time the response started, saved once with the call that carries the plan.
+The finished reply’s metadata keeps the kind and state of each step so a
+reopened chat can draw the collapsed monitor without reading events. A start or end
 commits with its activity. Each event has a timestamp and call ID within the
 assistant entry. Deleting the entry cascades to its events. The monitor joins
```

`docs/decision-models.md`:

```diff
@@ -144,6 +144,6 @@
 support and estimated input size. A task with no eligible specialist uses the
 default directly. An ineligible default stops the plan. Custom endpoints with
-unknown capabilities can still fail during execution. Expand the monitor
-to see why Fritz selected each worker.
+unknown capabilities can still fail during execution. Hover over a
+task in the monitor to see why Fritz selected its model.

 New projects use a 75% threshold for both Fast and complex tasks. Both the
```

`docs/agents/runtime-verification.md`:

````diff
@@ -395,4 +395,18 @@
 same explicit override for its bundled CLI; this avoids reading shared weights.

+### Worker plan
+
+To watch a plan run, start the tool provider with a delay before each worker reply:
+
+```sh
+python3 tests/coding_provider.py --worker-delay 3
+```
+
+Add it as above with `--model workers-monitor`. Create a project with
+Orchestration on and a temporary folder that contains `hello.txt`. Any message
+runs four tasks: three that can start at once, where two read the folder, and one
+that needs both reads. Include “without evidence” in the message to leave one task
+with **Insufficient evidence** and its dependent task **Not started**.
+
 For a large workspace smoke test, launch the staged app against a disposable
 profile once to create its schema and quit it. Seed the profile with
````

`docs/agents/ui-verification.md`:

```diff
@@ -179,11 +179,20 @@
   the project preview still offers orchestration until its own toggle is off.
   Confirm OpenUI renders by default and that a saved opt-out survives restart.
-- **Orchestration monitor:** In a disposable chat use a mock worker plan
-  with parallel workers, serial reads and a dependent task. In both appearances at narrow
-  and normal widths, verify routing, queue order, roles, models, read details
-  and blocked tasks. Collapse and expand with the keyboard. Stop during a read,
-  reopen the reply’s work summary and check no worker appears to be running.
-  Check routing failure and an ordinary reply without a plan. Verify no
-  assignment, read contents or report appears in activity details.
+- **Orchestration monitor:** Follow the [worker plan steps](runtime-verification.md#worker-plan)
+  in a disposable profile. In both appearances, resize from the minimum window to
+  full width and check that Flow becomes compact and then a list without
+  clipping. Switch between Flow, Lanes and collapsed during a run and after it.
+  Check that steps move between arrangements with their text attached, bars
+  grow while running, and the reply below never jumps when the answer finishes.
+  Hover, click, use the arrow keys, Space and Escape on steps, and confirm Escape
+  closes details without stopping the reply. Check roles, reasons, reads, tokens
+  and a **Not started** task that names its dependency. Stop during a read, reopen
+  the chat and check the run starts collapsed with nothing running. Check routing
+  failure, a reply saved by an earlier version, and an ordinary reply, which shows
+  no monitor. With Reduce Motion, changes crossfade and nothing rotates or pulses.
+  With VoiceOver, each step reads as one element and only failures and the end of
+  the run are announced. Scroll a running monitor off screen and check in Activity
+  Monitor that Fritz’s CPU use drops. Verify no assignment, read contents or report
+  appears in details or the copied timeline.
 - **Local model status:** Check the upper-right toolbar at minimum and normal
   widths. Verify the chat extends to the bottom inset with no status bar or View
```

- [ ] **Step 3: Commit, push and run the full checks**

```sh
git add tests docs
git commit -m "docs(chat): describe the orchestration monitor and its checks" -m "Co-Authored-By: Claude Code <noreply@anthropic.com>"
```

```sh
git push && mise test
```

Expected: Swift, UI snapshot, Rust and runtime checks pass.

- [ ] **Step 4: Verify the staged app**

This opens Fritz and takes focus, so ask the user first or use the Mac mini. Run `mise build`, then follow “Worker plan” in `docs/agents/runtime-verification.md` and “Orchestration monitor” in `docs/agents/ui-verification.md`. Send one plain message and one containing “without evidence”. Also check:

- The response usage button still previews on hover, pins on click and closes with Escape (Task 4).
- The collapse chevron is legible in light appearance. The prototype could not confirm this, because offscreen capture does not draw glass.
- macOS 15 as well as macOS 26 or later.

Quit with `mise dev-quit`. Record what was and was not checked.

- [ ] **Step 5: Review and open the pull request**

Run the `swiftui-pro` skill on the diff and fix what it finds. Update the spec's status line to say the monitor is built. Then:

```sh
git diff --check origin/main
gh pr create --title "feat(chat): show orchestration as a live diagram" --body-file "$TMPDIR/monitor-pr.md"
```

The body gives the user-visible change, screenshots of Flow, Lanes and collapsed, the checks that ran and anything not verified. End it with `🤖 Generated with [Claude Code](https://claude.com/claude-code)`.

## How this plan was checked

- Every task was applied in order on `origin/main` at `a58aab66`. The app and tests compiled after each, and the expected failures in Tasks 1 to 3 were seen.
- The step, geometry and state tests passed in a separate command-line harness that compiles these same source files.
- Flow, compact Flow, list, Lanes, collapsed and the details popover were rendered in light and dark. A layout change was captured partway through.
- **Not run:** the app's test suite, including `testReplySavesPlanStartAndSummaryOnlyWhenItRanAPlan`, and the staged app. Hover, keyboard, VoiceOver, Reduce Motion and energy use are unverified until Task 7.
