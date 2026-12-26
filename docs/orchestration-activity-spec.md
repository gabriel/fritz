# Orchestration monitor and Activity window

**Design spec for Fritz on Mac, 23 December 2026. Not built yet.**
[Interactive mockup](mockups/orchestration.html) ·
[Monitor implementation plan](orchestration-monitor-plan.md) ·
[Current monitor](chat.md#monitor-a-plan) ·
[Worker protocol](protocol.md#worker-orchestration)

Fritz can split a request into as many as four tasks, choose a model for each
and combine the results. Today that appears as a text list inside the reply.
This spec replaces the list with a live diagram, lets the user cancel one task
without losing the rest, and adds a window for current and past runs.

A user should be able to tell within a few seconds what is running, what is
waiting and why, and what they can stop.

## Scope

**Included**

- A live monitor in the reply with Flow, Lanes and collapsed layouts
- Canceling one task
- Archiving and restoring runs, tasks and artifacts
- A separate Activity window

**Not included**

- The Archive manager, and archiving projects. See [Later](#later-the-archive-manager).
- Canceling a single read. Cancel its task instead.
- Pausing, resuming or retrying tasks
- Running several responses at once. Fritz keeps one response at a time.
- iPhone

## The monitor

![Flow layout with one task running and its details open](mockups/orchestration-flow.png)

### Steps

Every layout shows the same steps in the same order:

1. **Plan**: the Plan Model deciding what to delegate. For a Fritz local model
   this includes loading it.
2. **Route**: the Decision Model choosing models. Omitted when workers use a fixed model.
3. **Tasks**: one to four, in plan order
4. **Answer**: the Plan Model combining the results

Simple requests that never start a plan keep the ordinary chat status and show
no monitor.

### Layouts

| Layout | Question it answers | Presentation |
| --- | --- | --- |
| Collapsed | Is it still working, and on what? | One line: a dot per step, the current activity, elapsed time |
| Flow (default) | What depends on what? | Steps left to right, connected by dependencies |
| Lanes | Where did the time go? | One bar per step on a shared time axis, with reads marked inside |

Flow places each task in the column after its last dependency. It picks the
first arrangement that fits the available width:

1. Full-size Plan, Route and Answer beside the task columns
2. Plan, Route and Answer reduced to their symbols, when task columns would be
   narrower than 132 points
3. A vertical list with dependency curves in the left margin

The third arrangement covers narrow windows and long dependency chains. No
layout scrolls horizontally.

![Lanes layout after a run finishes](mockups/orchestration-lanes.png)

In Lanes, a connector enters each bar from whatever it was waiting for: its
last dependency to finish or, if it was only waiting for capacity, the task
whose finish freed the slot. This makes serial local work and parallel remote
work easy to tell apart.

Fritz remembers the Flow or Lanes choice across chats.

### What is visible

| Always | On hover, click or Space | Never |
| --- | --- | --- |
| Task ID, source symbol, short model name, state, elapsed time | Full model name, role and why it was chosen, dependencies, reads with durations, tokens, cost, corrective attempt | Assignments, source contents, reports, estimated progress |
| One dot per read made | Existing activity details | Reads that might happen |

The header shows the current activity, such as “Running ferry-times” or
“Writing answer”, then elapsed time, tokens and cost for the whole response.
Omit unknown values. Below 600 points, show only elapsed time.

Hover opens a preview and a click pins it, matching the response usage button
in [ChatResponseUsageFooter](https://github.com/gabriel/swift-component-catalog/blob/158e877df31f8d50d167c5e26de9aed986bac487/Sources/FritzUI/ChatResponseUsageFooter.swift).
The context menu includes **Copy Timeline**, which replaces the current text
timeline as a diagnostic.

### States

| State | Symbol | Notes |
| --- | --- | --- |
| Queued | Clock | Details say “Needs events” or “Waiting for a slot” |
| Running | Circling arrows | The only state with color fill and motion |
| Canceling | Circling arrows | Until the runtime confirms |
| Completed | Checkmark | |
| Partial | Half-filled circle | Warning color |
| Insufficient evidence | Question mark | Warning color |
| Failed | Triangle | Warning color |
| Canceled | Crossed circle | Name struck through |
| Not started | Minus | Names the dependency that did not complete. Replaces “Blocked”. |
| Stopped, Interrupted | Stop | The whole response ended |

Color marks only what is live or needs attention. Every state also has a symbol
and text.

### After the run

The monitor stays as the user left it when the answer finishes, so the text
they are reading never jumps. When a chat is reopened, the run starts
collapsed. Its line replaces “Worked for 19s” with the step dots, “2 of 4
completed · 1 canceled” and the elapsed time. Expanding it loads the rest.

## Canceling

| Target | Action | Result |
| --- | --- | --- |
| Queued task | Cancel | It never starts. |
| Running task | Cancel | Its model work stops. Independent tasks continue. |
| Plan, Route or Answer | None | Use Stop. |
| Whole response | Stop | Unchanged. Same as ⌘. and the composer. |

- The Cancel button appears on hover and keyboard focus and in the context
  menu. Hovering over the button or focusing it highlights every task that
  would not start as a result. Its accessibility label names them too: “Cancel
  ferry-times. conflicts will not start.” There is no confirmation dialog.
- Tasks that depend on a canceled task become **Not started**.
- The Plan Model still answers, even if every task was canceled. It must say
  what is missing. It must not repeat a canceled task or read the same source
  itself to work around the cancellation.
- If the task finishes first, show its real outcome.
- Data already sent to a provider cannot be recalled. Tokens already used still
  count.

### Runtime contract

The app sends `chat.cancelTask` with `requestId` and `taskId`. The agent
forwards one line over the harness’s private stdin:

```json
{"type":"cancel_task","taskId":"ferry-times"}
```

The request returns an empty result once forwarded and an error if there is no
matching chat. The harness ignores unknown or finished tasks. Confirmation is
the task’s ordinary `tool_end` with `workerOutcome: "cancelled"`. A task that
was still queued gets a `tool_start` with `blocked: true` first, so every task
has a pair. The app gives a recorded outcome precedence over `blocked`.

`TaskResult` gains `Cancelled`. It does not count as completed, so the existing
scheduler blocks dependents without new logic. The coordinator receives
`{"status":"cancelled"}` for that task. Update the worker guidance and the
[orchestration skill](../app/Sources/Fritz/Skills/orchestration/SKILL.md).

The current runtime has three behaviors that this change must account for:

1. **A control line can stop the whole turn.** In
   [chat.rs](../src/entrypoints/chat.rs), `read_control` treats any input as
   Stop when a chat has no host tools. A fixed-model plan that reads only the
   folder is such a chat. Parse control lines in every case. An empty line and
   end of input still mean Stop.
2. **A late read reply fails the turn.** Dropping a task mid-read clears its
   relay slot, and the reply is then rejected as unsolicited. Keep the slot as
   retired until its reply arrives or its timeout passes, discard the reply,
   and make the next read wait for the slot. The canceled task updates
   immediately. Close its open `worker_read` activity as canceled.
3. **The agent waits on host tools before reading more input.** Both turn loops
   in [harness_client.rs](../src/harness_client.rs) and
   [local_session.rs](../src/harness_client/local_session.rs) must forward a
   cancellation while a host tool call is pending.

A cancellation can also arrive during routing. Record it, let the routing
request finish, and skip the canceled tasks.

For a Fritz local model, cancellation stops generation and leaves the model
loaded. The next task starts only after the canceled inference has released the
engine. Used rounds and tool calls are not returned to the turn’s budget.

## Archiving

Cancel ends work. Archive removes something settled from view. Restore puts it
back and never runs it again.

| Item | Where | Effect of archiving |
| --- | --- | --- |
| Run | Activity window | Hides the run and its tasks from Activity and from Tasks and Artifacts |
| Task | Monitor and Tasks and Artifacts | Hides the task. Counts and totals still include it. |
| Artifact | Monitor, Tasks and Artifacts, Activity window | Hides the entry |

- Archive appears only after the response has finished.
- The transcript never changes, and neither does what models can look up.
  Archive the chat to exclude it from lookups.
- Archiving an artifact never deletes a file, unpublishes a site or removes a
  reminder.
- Undo is available beside the change and through ⌘Z.
- Every archived item can be restored without Undo. The monitor and Tasks and
  Artifacts show “1 archived”, which reveals the items in place with Restore.
  The Activity window has an Archived view. This keeps items recoverable before
  the Archive manager exists.
- Checkboxes from a reply cannot be archived on their own. They follow their run.

### Artifacts

Keep the definition from
[Tasks and Artifacts](chat.md#tasks-and-artifacts). Fritz derives artifacts
from saved messages and activity, so no separate artifact store is needed.
Every artifact in that popover can be archived.

The monitor and the Activity window show only what Fritz produced through a
successful action: files, audio, published sites, drafts and reminders. Sent
attachments and code blocks stay in the popover. Names and locations come from
the action’s saved arguments and result.

| Artifact | Open action |
| --- | --- |
| File or audio | Show in Finder. Disabled with “File not found” if it moved. |
| Published site | Open in the browser |
| Draft or reminder | Show in Chat |

### Storage

Archive state applies to items identified the way
[ChatWork](../app/Sources/Fritz/Stores/ChatWork.swift) already does, by message
and key:

```sql
CREATE TABLE archived_items (
    entry_id TEXT NOT NULL REFERENCES entries(id) ON DELETE CASCADE,
    key TEXT NOT NULL,
    archived_at INTEGER NOT NULL,
    PRIMARY KEY(entry_id, key)
) WITHOUT ROWID;
```

| Item | Entry | Key |
| --- | --- | --- |
| Run | User message | `request` |
| Task | Reply | `worker/<task ID>` |
| Artifact from an action | Reply | `tool/<call ID>` |
| Attachment | User message | `attachment/<index>` |
| Code or OpenUI block | Reply | `block/<index>` |

These keys become stored data. Changing how they are formed requires a
migration. Deleting a chat deletes its archive records.

## Activity window

![Activity window with current, earlier and artifact sections](mockups/orchestration-activity.png)

Activity is its own window, opened from **Window → Activity**, ⌘3, or
**Open Activity** in Tasks and Artifacts. That popover stays the quick view of
one chat. Activity covers all projects.

| Section | Contents | Actions |
| --- | --- | --- |
| Now | The current response, with or without a plan | Stop. Expand to cancel a task. |
| Earlier | Finished runs that used a plan, newest first | Expand, Show in Chat, Archive |
| Artifacts | What Fritz produced, newest first | Open, Show in Chat, Archive |

- Each run shows a miniature Lanes chart, the start of the request, the
  project, the outcome, elapsed time and tokens. Omit empty sections.
- Expanding a run shows the same monitor in place, so past runs can be reviewed
  without leaving the current chat.
- **Show in Chat** switches project and chat, then scrolls to the message using
  the existing jump from Tasks and Artifacts. It is disabled during a response
  because Fritz does not switch chats then.
- Search matches request text and project names. A native segmented control
  switches between Activity and Archived.
- Runs and artifacts from archived chats are hidden until the chat is restored.
- Model downloads and loading stay in Local Models.

The window uses `fritzWindowStyle()` and `fritzWindowBackground()`, one rounded
inset surface and the unified toolbar without a title. It does not open at
launch and never prevents Fritz from quitting. Keep its content in a view that
does not depend on the window, so it can move into a panel later.

## Recorded data

[ExecutionEvent](../app/Sources/Fritz/Stores/ChatOrchestration.swift) already
records routing, task and read timing, models, reasons, tokens and cost. Three
additions complete the design:

1. **Plan start.** When a plan’s first event arrives, also record the time the
   response started. Plan ends at that first event. Answer runs from the last
   task’s finish to the end of the response. Ordinary chats write nothing new.
2. **Canceled outcome** for tasks and reads.
3. **A compact summary** in the saved reply metadata: the state of each step in
   order. It draws the collapsed line without loading events. Replies without
   one keep “Worked for…”.

Write the plan start as `execution_events` version 2 and read versions 1 and 2.
Write a canceled finish as version 3, because the first monitor release reads
version 2 and would fail to decode the new outcome. Older runs show Plan and Answer without times. The journal still excludes
prompts, assignments, source contents and reports.

## SwiftUI structure

| Unit | Responsibility |
| --- | --- |
| `ChatOrchestration` | Extended with steps, timing and dependency depth. A pure value built from events. |
| `OrchestrationGeometry` | Pure function from steps, width and layout to frames |
| `OrchestrationMonitor` | Header, layout choice, steps, connections, archived count. Used in replies and in Activity. |
| `OrchestrationStepView` | One step in any layout |
| `OrchestrationEdge` | Animatable `Shape` between two steps |
| `OrchestrationDetails` | The hover and pinned popover |
| `ActivityView` | The window’s content |

[ChatOrchestrationView](../app/Sources/Fritz/Views/ChatOrchestrationView.swift)
is replaced, not kept alongside. Cancel, archive and open are passed in as
actions, so the monitor has no dependency on `ChatStore`.

### Motion

- **Changing layout.** One custom `Layout` places each step at the frame that
  `OrchestrationGeometry` returns. Each step keeps its identity, so nodes become
  bars and then dots in one spring animation. Connections use the same frames
  and move with them.
- **Changing state.** Symbols use `contentTransition(.symbolEffect(.replace))`.
  Times and totals use `contentTransition(.numericText())`.
- **Live work.** A rotating highlight outlines the running step and a pulse
  travels along the connection feeding it. Core Animation draws both, only while
  a step is running and the monitor is on screen. Anything SwiftUI animates
  continuously redraws the whole window, which took over half a processor core
  for as long as a plan ran. For the same reason symbols do not spin, and the
  clock and the bars in Lanes update once a second, with a short animation in
  Lanes only.
- **Reduce Motion.** Layout and state changes crossfade. The highlight and
  pulse become static.

Use Liquid Glass for controls through Fritz’s existing button styles. Steps and
rows use solid fills so text stays legible. Everything must work on macOS 15,
with native glass on macOS 26 and later.

### Accessibility

- Steps are focusable in plan order. Arrow keys move between them, Space pins
  details, Delete cancels a task that has not finished, and Escape closes
  details before it affects anything else.
- VoiceOver reads each step as one element: “conflicts, queued, Analysis,
  Astra, needs ferry-times”. Cancel, Archive and Show Details are accessibility
  actions.
- Announce when the run finishes and when a task fails. Do not announce every
  change.

## Errors

| Situation | Behavior |
| --- | --- |
| Routing fails | Route shows Failed and every task shows Not started |
| Cancel cannot be delivered | The task returns to its actual state and a toast gives the reason |
| The response ends while canceling | The task shows Stopped or Interrupted |
| Archive or restore fails to save | The item stays where it was, with an error toast |
| A run fails to load in Activity | The error and Retry appear in that row |
| Events are missing or invalid | Keep the ordinary activity list, as today |

## Delivery

One pull request per step, each useful alone:

1. **Monitor.** Layouts, details, motion, Plan start, compact summary.
2. **Cancel a task.** Protocol, scheduler, relay, both turn loops, controls.
3. **Archive.** Storage, Undo and in-place restore for tasks and artifacts in
   the monitor and in Tasks and Artifacts.
4. **Activity window.** Queries, search, Archived view, Show in Chat. Run
   archiving ships here because this is where runs are listed.

Each step updates [chat.md](chat.md), [protocol.md](protocol.md) where the
protocol changes, and [UI verification](agents/ui-verification.md).

## Verification

Run tests on the Mac mini with synthetic data and the mock provider. The mock
provider needs a worker plan with controllable delays.

- **Geometry:** all plans of one to four tasks, including a four-step chain,
  fit widths from 300 to 720 points without overlap or clipping.
- **Projection:** a run replays to the same steps after relaunch. Older runs,
  invalid plans and missing usage still display.
- **Cancel, remote and local:** queued, running, mid-read and during routing.
  Cancel with no host tools. Cancel every task. Completion winning the race.
  Independent tasks still complete and the turn never fails from a late reply.
- **Local model:** the model stays loaded after a cancel and the next task
  starts cleanly.
- **Archive:** state survives relaunch, deleting a chat removes its records,
  the transcript and history lookups are unchanged, and no file is touched.
- **Activity:** paging and search stay responsive with 100,000 messages. Show
  in Chat works across projects. Archived chats stay hidden.
- **Appearance:** light, dark, narrow, Reduce Motion, Reduce Transparency,
  keyboard only and VoiceOver, on macOS 15 and macOS 26 or later.
- **Energy:** no animation work when nothing is running or the monitor is off
  screen.

## Later: the Archive manager

A future window will recover archived projects, chats, runs, tasks and
artifacts in one place. This design prepares for it:

- Each item stores its own archive state and date. Archiving a parent hides its
  contents without marking them, so restoring the parent brings back exactly
  what was visible before.
- Activity’s Archived view is a subset the manager can replace.
- Chats already store an archived flag but no date. Projects need both. Add
  them with the manager.
- Permanent deletion belongs in the manager, separate from archiving.
