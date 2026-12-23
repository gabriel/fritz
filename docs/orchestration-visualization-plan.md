# Orchestration in chat

**Design proposal for Fritz on Mac** · [Current monitor](chat.md#monitor-a-plan) · [Worker protocol](protocol.md#worker-orchestration)

Keep the answer in the foreground. While Fritz works, show what is running, what is waiting and what the user can stop. Afterward, leave one line that explains how much of the request succeeded. Keep the evidence a click away.

## One reply, three levels of detail

Fritz already accepts up to four tasks per turn. A short list can show every branch at once. Keep plan order stable so the pointer, keyboard focus and the user's eye stay on the same task as events arrive. Show dependencies where they explain a wait. Show overlap on a shared time axis only on request.

**Example** · “Check tomorrow’s calendar, reminders and weather. Flag conflicts.”

```text
⌄ Orchestration     2 running · 1 waiting · 1 done      12s   Timeline
  ✓ Calendar        Fast · Luna               Done       3s    ⓘ
  ◌ Reminders       Fast · Luna               Reading    7s    ⓘ   ×
  ◌ Weather · Web   Worker · Sol              Running    4s    ⓘ   ×
  ◷ Conflicts       Analysis         Waiting on Reminders      ⓘ   ×
```

1. **At a glance** — Use the existing work disclosure above the reply. Expand once when a plan arrives. Respect manual collapse. Update the summary in place. While routing, show “Choosing models” with the Decision model when known. Skip this phase for fixed assignments. When the parent resumes, show its actual activity, such as “Writing answer” once text starts. Direct replies keep the usual chat status. Never invent planning stages, progress percentages or time remaining.
2. **Task details** — Use the task ID in readable form with its source, suppressing repetition. Show the assigned role and short model name only when known. Use the active read to label “Reading” or “Searching”. Distinguish “Queued” for capacity from “Waiting on Reminders” for prerequisites. Hover gives the full ID, provider, model and timing. The visible info button opens the same data plus routing reason, dependencies, read outcomes, corrective attempt, reported tokens and estimated cost. Omit unavailable values. Keep errors and blocking causes visible without hover.
3. **Timeline** opens an anchored view with aligned horizontal spans for routing, tasks and nested reads. Leave unknown timing blank. Show queue time only when both endpoints are known. This makes parallel remote work and serialized local execution easy to distinguish. Selecting a span reveals timestamped events and per-call usage. Offer the same sequence as accessible text. Use the existing typed journal. Never log assignments, prompts, source contents or worker reports. Keep ordinary tool details under their existing permissions.

Use a single small spinner per active row, symbols plus text for every outcome and aligned, tabular times. At narrow widths move the model and elapsed time into Info before wrapping the status. Allow longer causes to wrap. Use native disclosures, menus and Liquid Glass controls with system fallbacks. Give each control a specific accessible name, such as “Cancel Reminders”. Preserve keyboard access, focus return, Reduce Motion and Reduce Transparency. Escape dismisses a focused popover first. Preserve chat's existing Stop shortcut.

### When attention shifts back to the answer

- Clean finish → **Worked for 19s · 4 of 4 complete**. Collapse in place without moving the reading position or dismissing an open detail view.
- Mixed finish → **2 of 4 complete · 1 canceled · 1 blocked**. Keep a short cause visible, such as “Conflicts skipped because Reminders was canceled.” The answer should identify what it could not verify.
- Routing failure → **Routing failed · No tasks started**. Distinguish partial results, insufficient evidence, failure, interruption and user stops. A completed read alone does not establish a correct answer.
- Reopening the chat shows the same summary. Expand once to see the original rows. Load the timeline on demand. Older entries keep whatever detail was recorded. No empty monitor or duplicate work headings.

## Stop the right thing

| Target | Action and consequence |
| --- | --- |
| Queued or waiting task | **Cancel Task** removes it from scheduling, including during routing. |
| Running task | **Cancel Task** stops its model work and owned reads. Independent tasks and the parent continue. |
| Dependent chain | Before committing, name the affected tasks. “Cancel Reminders? Conflicts will be blocked. Weather will continue.” Offer **Keep Running** and **Cancel Task**. Skip confirmation when no other task is affected. |
| Active read or tool | Offer **Cancel Read** or **Cancel Action** when the runtime can isolate it. Otherwise name the real scope, **Cancel Task** or **Stop Response**. Pending approvals retain **Decline**. |
| Routing, parent model or whole turn | The composer’s **Stop** stops the response and all outstanding work. Preserve completed results. A request already sent or a change already made may still have an effect. |

Show **Canceling…** until acknowledged. Disable duplicate actions. If completion won the race, show its actual outcome. On rejection, show the reason and keep valid controls available. Canceled reads must not trigger an automatic retry. Retain partial evidence only when valid. Mark downstream tasks **Blocked** with their cause. If all workers are canceled, the parent can summarize the gap. Stop ends the entire turn.

### Runtime prerequisite

Today Stop cancels the turn. Add scoped cancellation over the existing private pipes, keyed by turn, task and, for reads, call ID. The scheduler owns a single terminal result per target. Handle queued tasks without a start event, in-flight reads, late events and local inference without unloading a shared resident model or disturbing another request. Record explicit outcomes for replay and the coordinator. Expose each control only once its scope works end to end.

## Archive without changing the record

**Cancel** ends work. **Archive** clears an item from its usual view. **Restore** returns it to its original location and never runs it again. Keep archive separate from permanent deletion.

| Item | Entry point | What comes back |
| --- | --- | --- |
| Project | Sidebar context menu | Sidebar position, settings, folder reference, current chat and drafts |
| Chat | Previous Chats or the current chat menu | The original conversation, preferences, attachments and draft |
| Task | Completed turn → task menu | The row in its original plan, with status and timeline |
| Artifact | Saved output → menu | The same saved output and link to its source reply |

Allow archiving after work settles, including failed, canceled and interrupted tasks. While active, offer the appropriate stop action first. Keep routing, reads and temporary status events with their owner. An archived task folds into “1 archived” in the expanded plan. Preserve historical counts, dependency explanations and timing. Never rewrite a reply to hide prior activity.

### What counts as an artifact

Fritz has no saved chat artifact store today. Start with **Save as Artifact** on a completed reply. Save a named snapshot, such as “Tomorrow’s brief”. Show a compact document row below the answer with Open and a menu. Store the saved content separately from execution metadata. Exclude input attachments, incidental tool output and private worker reports. Archiving never moves files on disk or unpublishes a site. Existing text quoted in chat stays visible.

### Archive Manager

Use **Window → Archive Manager** even when no projects remain. Keep Previous Chats → Archived as a shortcut to the same records, filtered to that project. Use a standard Fritz window with toolbar search, a type filter (All, Projects, Chats, Tasks, Artifacts), and a native list showing name, original location, archive date and **Restore**. Sort newest first. Search titles and locations across projects. Preview on selection. Offer Undo immediately after archiving.

- Store each item's own archive state. An archived parent hides its descendants from active navigation, agent lookups and pickers without overwriting their individual flags. Show inherited items under the parent and in filtered search with “In archived project …”.
- Restoring a parent leaves independently archived children archived. Restoring a child under archived parents previews the required ancestors and the scope of what becomes visible. Restore them together only after confirmation.
- Save pending edits before changing selection. Choose the next eligible chat or project, then the existing new-chat or empty workspace flow. Preserve the current selection on restore when possible. Never switch away from a running turn. Leave state intact on a failed save or restore and offer Retry.
- Preserve earlier archived chats, even where the archive date is unknown. Keep delete separate and make any permanent loss of dependent records explicit in its confirmation. Archive recovery covers archived items only.

## Delivery and design checks

1. **Read-only monitor** — Refine [ChatOrchestrationView](../app/Sources/Fritz/Views/ChatOrchestrationView.swift) and the [activity projection](../app/Sources/Fritz/Stores/ChatOrchestration.swift). Share live and historical rendering. Persist a compact summary with the entry to avoid fetching every event at chat open.
2. **Scoped control** — Extend the protocol, scheduler, host relay and journal together. Verify remote overlap, serialized local work, routing failure, cancellation races, approval boundaries, quit and replay before enabling the actions.
3. **Archive and recovery** — Extend [ChatRepository](../app/Sources/Fritz/Stores/ChatRepository.swift) with indexed archive metadata and transactional navigation changes. Key tasks by assistant entry and task ID. Migrate chat flags in place. Connect the manager to projects, chats and tasks, then add saved artifacts with stable IDs and source links.
4. **Mac mini verification** — Use synthetic data and mock providers. Check light, dark, narrow, keyboard and VoiceOver flows, empty and error states, missing usage, interruption and relaunch. Verify that archived records stay out of agent lookups. Update chat and protocol documentation as each capability ships.

### Review exercise

Within five seconds, can someone point out what is running and why Conflicts is waiting? Can they cancel Reminders without stopping Weather, find the model and cost for Weather, then restore an archived brief without sending another request? If any answer requires opening a raw log, simplify the interaction.
