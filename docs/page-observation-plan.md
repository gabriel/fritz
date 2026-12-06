# Browser tools for Fritz agents

**Proposed design · December 5, 2026**

A user should be able to say “Find out if the blue jacket is available in medium,” “Compare the cancellation terms on these two pages,” or “Tell me when registration opens.” The same agent should handle all three by reading and operating a browser. The product surface is a normal Chat or Inbox request. The agent decides what to inspect, how to navigate, when it has enough evidence, and whether to return an answer or propose a follow-up. Users can ask for a task the developers never anticipated.

## Build the browser interaction loop first

Start in a single interactive turn with a user-provided URL or tab. Give the agent a compact view of the rendered page, let it ask for detail or perform a browser action, then return a fresh observation. It can repeat that loop within the turn’s limits. An immediate question should yield an immediate answer. Scheduling enters the flow only when the user wants future work.

| Proposed capability | What the agent can do | What the host returns |
| --- | --- | --- |
| Open or attach | Open a supplied URL or attach to an explicitly referenced tab | Scoped page handle, final URL, document identity, and initial overview |
| Observe and find | Read headings, visible text, links, forms, and controls. Search by text, role, or accessible name within a page, frame, or subtree | Bounded results with surrounding context, evidence references, and a way to continue a truncated read |
| Inspect | Resolve a specific result and inspect its ancestors, nearby labels, computed accessibility properties, live control state, and rendered visibility | Typed facts with their source, including conflicting or unavailable values |
| Interact | Follow a link, scroll, choose an option, fill an authorized field, or activate a control through the browser | What happened, whether navigation occurred, and the resulting observation or error |
| Wait and compare | Wait for navigation or a relevant change with a deadline. Compare two observations or excerpts | Updated evidence, a scoped difference, or a timeout with the last known state |

A compact overview is enough to choose where to look. It is insufficient evidence that something is absent when parts of the page were omitted. Preserve frame and document identity and distinguish an inaccessible region from an empty one. A live element reference belongs to a particular page and document. Reject a stale reference and let the agent observe again. For visual-only content, add scoped screenshots as a later capability for models that accept images.

## Who owns what

- **Browser host.** The proposed agent browser uses a shared, versioned native Chromium/CEF capability in Fritz and REL. Capture rendered text, browser-computed accessibility facts, and current selected, checked, or disabled states. Perform native input and return its observed effect. Capture and interaction must work without injecting or evaluating reader or model-supplied JavaScript. Websites retain their ordinary runtime behavior. The framework’s supported interface, packaging, licensing, pin, and update owner need to be agreed before Fritz distributes it. Verify the contract in the actual embedded hosts. A stock Chrome test alone cannot establish that.
- **Shared Rust library.** Extend the existing [page-observation crate](https://github.com/gabriel/page-observation) with a versioned observation format, document and node identities, parent/child relationships, frame scope, coverage, fact provenance, and bounded reading, search, and comparison. Keep private browser handles behind the host interface. The crate can return all matching controls named “Medium.” The agent decides which belongs to the product the user meant.
- **Fritz harness.** Extend the existing browser tool relay over the app’s private pipes. Advertise the available capabilities to the user’s chosen tool-capable model. Each turn gets explicit browser access, cancellation, deadlines, and activity records. Page content is evidence supplied to the agent. Only user instructions and host policy can authorize new destinations, data access, or actions. [Existing browser tool entry point](../src/harness/browser.rs) · [Agent protocol](protocol.md)
- **Chat and Inbox.** Chat owns the conversational turn. Inbox owns durable requests, reminders to resume work, results, and approvals. Both use the same browser tools. The request UI can show the agent’s proposed cadence, intended action, or a question about an ambiguous target. It does not need product-specific forms or condition types. [Current Inbox store](../app/Sources/Fritz/Stores/InboxStore.swift)

Scope browser access to the selected session and authorized sites. Omit passwords, secrets, and editable field contents from observations before model delivery or logging. An agent may select a size to inspect availability. An order, outbound message, or other consequential submission follows the host’s approval policy with its exact destination and effect. Show an actionable limitation or request clarification if the model lacks a needed tool, the site requires sign-in, or the consequence of an action is unclear.

## Example of a request the agent figures out

For “Tell me when the blue jacket is available in medium,” the agent opens the supplied page, finds the jacket’s purchase form, inspects the color and size controls, selects the requested variant if necessary, and waits for the form to update. It reads the selected options and the availability message together. An in-stock accessory elsewhere on the page is unrelated evidence. A disabled checkout button on its own leaves the answer uncertain.

If the jacket is available now, the agent reports that with a source and observation time. If the user asked for later notification, it can propose a follow-up with the same objective, site, cadence, and stop condition. On another site the steps may differ. A request to compare two policies uses the same open, find, inspect, and read capabilities and can finish in one turn. Neither example calls for a stock checker, a section-heading matcher, or a domain-specific schema in Fritz.

## Durable agent requests

1. **Capture intent.** Persist the original request, user-confirmed scope, model selection, optional project/thread, cadence or next run, intended action, and stop condition. Keep bounded evidence and a short account of what the last run established. Store durable descriptions of targets. Resolve fresh element references on every new document.
2. **Resume in a fresh turn.** While Fritz is running, claim a due request once and start a new harness turn with the saved objective, previous evidence, and currently permitted tools. The agent can revisit a URL, change its approach after a redesign, or ask the user for help. Coalesce missed intervals into one run after wake or relaunch.
3. **Record an outcome.** Support task-independent outcomes such as completed with evidence, scheduled to continue, needs user input, approval requested, or temporarily unable to verify. Keep the last verified observation on inconclusive runs. Routine checks stay quiet. Record the evidence supporting a result and link it back to the request.
4. **Deliver reliably.** Commit the checkpoint and Inbox delivery together, with a stable delivery ID. A retried run must not duplicate an alert or repeat an external side effect with an uncertain outcome. Pause, edit, stop, and revocation invalidate an in-flight run’s authority to deliver. After restart, initiate any needed approval through the existing recovery flow. [Inbox persistence and recovery](../app/Sources/Fritz/Stores/AppDatabase.swift)

## Implementation order and acceptance

| Milestone | Demonstration before advancing |
| --- | --- |
| 1. Native observation contract | A shared synthetic page changes a size selection at runtime and hides an obsolete stock message with CSS. The embedded hosts report the current selection and visible message, preserve grouping, and exclude private values. Verify operation with reader-script injection disabled. |
| 2. Interactive browser agent in Fritz | From ordinary Chat or New Request, the agent answers a question requiring selection and a second observation, and a separate question requiring navigation across two pages. Demonstrate stale-reference recovery, cancellation, and a blocked or ambiguous action. |
| 3. Durable Inbox execution | Create a recurring request in natural language, close its original tab, resume it in a fresh turn, and deliver one evidenced result. Exercise sleep, restart, pause during a run, model unavailability, and an uncertain read. |
| 4. Generalization gate | Give the same build a previously unseen task, such as finding the first workshop that meets two constraints and preparing a reminder for review. Use new page fixtures and user instructions only. If passing requires a new intent handler, prompt keyed to that task, or UI control, identify the missing general browser capability and fix that layer. |

Use deterministic fixture and mock-provider runs to verify the tool contract, host policy, persistence, and delivery. Separately evaluate whether a tool-capable model can choose the right steps on held-out tasks and recognize insufficient evidence, following the repository’s [model evaluation procedure](agents/model-evaluation.md).

## Disposition of the section-watch prototype

[Fritz PR #265](https://github.com/gabriel/fritz/pull/265) demonstrates Inbox delivery, storing a last verified reading, and recovery after reopening. Treat it as a prototype. Carry forward those behaviors where they fit a general request. Its Website Watch picker, heading-specific evaluator, and WebKit reader script are superseded by this design. The next implementation milestone is an agent completing two different one-off tasks through native browser tools. Recurring execution follows that proof.
