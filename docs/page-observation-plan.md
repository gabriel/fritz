# Shared Rust page observations and Fritz Inbox watches

Proposed design, December 5, 2026. Deliver a reusable Rust library for reading an already-rendered page, then use it to ship a recurring Inbox request. The first example is “Tell me when this section changes.” The second is “Tell me when this jacket is back in stock in blue, size medium.”

## Ownership

| Component | Responsibility |
| --- | --- |
| Shared Rust crate | Define the observation format, preserve accessibility evidence and its source, find a target in context, render bounded Markdown and excerpts, and compare equivalent observations. All operations can run locally against recorded data. |
| REL | Own its browser, sessions, capture, accessibility integration, agent tools, screenshots, and live interaction handles. Its adapter supplies neutral observations and uses the crate to produce the text agents read. Keep the adapter and browser implementation in REL. |
| Fritz WebKit adapter | Load the approved page, capture scoped content and control state with public WebKit APIs, report coverage, and dispose of the page. |
| Fritz Inbox | Turn the request into a confirmed rule, schedule checks, interpret evidence against the rule, and own persistence, approvals, actions, and history. |

ZeroClaw provides a precedent for durable schedules, scoped tools, run history, and delivery. For Fritz, compile the request into a rule at setup so ordinary reads and comparisons can run without a model call on every check. [ZeroClaw scheduling](https://docs.zeroclaw.com/master/en/reference/cli.html) · [ZeroClaw browser and reading tools](https://docs.zeroclaw.com/master/en/tools/overview.html)

## Rust API and Swift integration

Start with a source-distributed Cargo library in its own repository, provisionally named `page-observation`. Both apps pin the same reviewed revision during the pilot. Tag a compatible release once both adapters pass the shared examples. Keep the Rust API usable directly from other Rust code.

| Proposed operation | Input and result |
| --- | --- |
| Validate an observation | Decode a versioned snapshot, check bounds and parent references, and return typed data or a structured error. |
| Read a page | Render an overview or query-focused excerpts with headings, links, structural context, and coverage limits. |
| Resolve a target | Given a saved description of a region and its identifying facts, return one contextual match and its evidence, or report missing, ambiguous, or incomplete evidence. |
| Compare a region | Compare normalized content for the same resolved target and return the relevant before-and-after excerpts. Preserve meaningful changes to text, numbers, and state. |

For Swift consumers, ship a thin companion static library with a C header and module map. Pass bounded UTF-8 JSON buffers and explicit lengths across the boundary. Rust owns each result buffer until the Swift wrapper copies and releases it through the matching Rust function. Map malformed input, unsupported schema versions, and capture limits to distinct results. Package the library for each supported app build architecture and verify it through both apps’ staged builds. A Rust caller uses typed functions directly. This design adds no service process or network endpoint.

## Observation and accessibility contract

Each capture records the final URL, capture time, observation ID, and coverage, including skipped frames, truncation, and unresolved dynamic content. Each content block or control has a snapshot-local ID, parent or region context, and the facts actually observed. Useful fields include heading, text, link destination, role, name, selected, checked, and disabled. Missing state means unknown. Sources distinguish visible text, native HTML state, author-supplied ARIA, and browser-computed accessibility properties.

Keep conflicting evidence attached to its source. Match related facts inside one product, form, or section. Repeated “In stock” labels in neighboring cards must retain their own context. Readers may sample or truncate an overview for a model, but comparisons use the complete scoped evidence for the target. Exclude secrets and editable field contents from watch snapshots. A watch stores a durable target description and re-resolves it after navigation. Live browser handles expire with their observation.

An adapter can enrich a particular unresolved control when its browser exposes more accessibility information. A DOM-derived label carries its actual provenance even when it resembles a computed accessible name. Implement the supported naming and state rules explicitly and exercise labels, labelled-by relationships, native controls, and ARIA widgets. [Accessible name computation](https://www.w3.org/TR/accname/)

## REL adoption

1. Establish representative reader outputs inside REL. Include a long document, repeated labels in separate regions, and a control whose useful name comes from accessibility information.
2. Add the REL-owned conversion into the neutral schema. Compare Rust-generated Markdown, ordering, links, context, and truncation with existing reader behavior before switching callers.
3. Route the existing reading surface through the crate. Verify that scoped control references and actions still resolve in the owning session. Put only independently authored neutral fixtures in the shared repository. Keep REL-specific integration verification in REL.

## Fritz WebKit capture

Start with a public page in a dedicated read-only watch workflow using a nonpersistent website data store. Capture the approved main-frame origin using a fixed script in an isolated content world. On a redirect outside the approved origin, stop and surface the destination for review. Use a bounded wait for the target and a coherent observation after navigation. Support cancellation during load, wait, and shutdown. A page can execute its ordinary scripts while loading. The watch has no tool to click, fill, or submit.

Extend the read-only extraction to retain disabled controls and enclosing product or form context. Fritz’s chat inspection currently filters disabled controls when listing available actions. Preserve that behavior for chat. For watch evidence, a disabled Medium option is informative. A disabled purchase button alone cannot establish which variant is unavailable. For inaccessible frames, delayed targets beyond the deadline, or ambiguous variants, return a reason the watch can display. Start with HTML and ARIA evidence, and qualify additional native accessibility capture separately against missed cases. [Fritz browser implementation](../app/Sources/Fritz/Browser/BrowserPage.swift) · [WebKit content worlds](https://developer.apple.com/documentation/webkit/wkcontentworld) · [Nonpersistent storage](https://developer.apple.com/documentation/webkit/wkwebsitedatastore/nonpersistent())

## Inbox lifecycle

1. **Create and preview.** From New Request, accept a URL or a referenced Fritz tab. Preview the actual page, matched section or variant, observed condition, cadence, action, and stop rule. Ask for clarification if two products match. For a restock request that already matches, report current availability during setup.
2. **Persist.** Add a watch record linked to the source request and optional project/thread. Save the confirmed origin, target, condition, cadence, action, rule revision, next due time, last verified baseline, and run status. Store a bounded evidence excerpt with each delivered result. Keep active watches accessible without increasing the Inbox attention count on every poll. Existing approvals have turn-specific recovery semantics. [Inbox persistence](../app/Sources/Fritz/Stores/AppDatabase.swift)
3. **Run.** While Fritz is running, claim one due check per watch, including when its windows are closed. Coalesce missed checks into one read on wake or relaunch. Pause, stop, or edit invalidates an in-flight run’s right to deliver under the old rule. Changing the target or condition starts a fresh baseline.
4. **Evaluate.** The first complete section read establishes its baseline. Later complete reads can produce a diff. Stock rules use explicit variant evidence and distinguish met, unmet, and unknown. Unknown preserves the previous verified state. Back off transient failures and surface persistent access or matching failures for review.
5. **Deliver.** Commit the verified observation, transition identity, and linked Inbox item in one database transaction. Re-running a check after restart must not duplicate the item. A one-shot watch completes on delivery. A recurring restock watch rearms after a verified unavailable state. For reminders or outbound messages, initiate a fresh approval through Fritz’s integration flow. An uncertain external outcome goes to review before any retry.

## Delivery sequence and acceptance

| Increment | Demonstration required |
| --- | --- |
| Rust crate and REL reader | The same neutral observations produce contextual Markdown and target evidence through native Rust and the Swift bridge. Existing REL reader behavior and session-scoped interactions pass their checks. |
| WebKit adapter and section watch | Preview a section, close the original tab, and receive one Inbox diff when its text changes. Changing a banner outside the section produces no result. An incomplete capture preserves the previous baseline. |
| Stock watch | On the same synthetic product page in both engines, changing another size produces no alert. Blue/medium moving from unavailable to available produces one alert with attributable evidence. Conflicting evidence or a missing picker yields unknown. |
| Recovery and actions | Exercise restart before and after committing a result, sleep and wake, cancellation during capture, and pausing during a run. Verify deduplication, approval routing, and normal app shutdown. |

The pilot assumes public pages, checks while Fritz is running, and Inbox delivery. Signed-in watches, checks while the app is quit, and visual or model-based interpretation are later decisions. The initial release criterion is a user-visible transition supported by evidence from the exact target, with a recoverable outcome whenever the page stops providing that evidence.
