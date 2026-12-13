# Native UI verification

Use `mise build` for incremental Debug builds of the complete staged app during
UI development and verification. Use the mock-provider setup in
[runtime verification](runtime-verification.md). Inspect the actual native
surface affected by the change; process launch and compilation do not verify
layout, focus, command routing, or state restoration.

Trace shared style/layout components to their consuming views. Check the
relevant light/dark, empty, populated, loading, and error states. For changes to
the following surfaces, include these behaviors:

- **Window and toolbar:** traffic lights, drag regions, resize/minimum width,
  the native left sidebar toggle in the toolbar and View menu, selection when hiding
  and showing the sidebar in Chat and Inbox, + menu, New Project default folder creation,
  custom folder selection/cancel, and Settings
  opening with Command-comma. The toolbar CPU and cloud buttons open Local Models and Remote Models directly, without a dropdown.
  Enter and exit fullscreen in light and dark appearance; the toolbar background
  should match the workspace surround in both modes. Preserve the sidebar's rounded
  outline through the titlebar around the traffic lights; it must not stop below
  a flat toolbar strip.
  Compare the toolbar with the exposed padding around the rounded detail corner:
  the color must remain continuous in fullscreen as well as in a normal window.
- **Inbox:** Check that the list sits directly on the workspace background in
  light and dark appearance. Verify the empty messages and select a populated
  row with the mouse and keyboard. Check the subdued separators and date
  capsules. Only the selected row should expand. Check capped previews and local triage actions.
  Open Debug Inbox Item from a hovered or selected row. Verify the JSON includes
  the complete long comment, matching GitHub and Linear references and local triage
  state. Dismiss the sheet and check that selection is preserved.
  Repeat selection in GitHub and Linear. Hover an unselected row and open
  Message Fritz. Check the draft refers to that row and preserves existing chats.
  Check one-shot workflow setup, cancellation and account-specific event matching.
  Open a pending approval and review its full content before resolving it.
  In New Request, open the shared model picker, search configured chat models,
  select a default, and reopen the sheet to verify that selection persists.
  Verify that the picker opens Local and Remote Models when no model is configured.
- **Local model status bar:** Check the bottom of the main window while a local
  model starts, runs, and stops. Verify memory updates, idle and remote-only chats,
  the View menu toggle, and preference restoration after relaunch. The resident
  model should remain visible when switching chats and projects.
  With fresh settings, verify that the bar is visible and shows free and total
  memory at the trailing edge, for example `5.3G / 32G (free)`. A positive
  estimate adds `18G weights`, using the sum of catalog weight sizes across
  loaded model instances. Zero and unavailable estimates are hidden. The bar
  should keep the same height when model status appears or disappears, leaving
  the composer in place.
  Check that showing the bar leaves the composer and sidebar above it at the
  minimum window size and with the browser inspector open.
  Start a local model without sending a message. Verify the bar shows it as
  Loaded and shows its weight estimate once ready. Check that the estimate
  clears when the model stops.
  Click each model's status to open its Model Status sheet. Check live startup
  progress as a whole percentage, Local API details, and the installed
  file action. In Edit Models, start the Local API and check that its status row
  shows a linear bar, the weight-loading percentage when available, and
  “Preparing context…” before Running. Check that stopping or failing clears
  the progress bar. Stop a model from the sheet and start it again while the sheet stays
  open. Verify Stop cancels chats using that model,
  including in another thread. Check Escape and Command-Q with the sheet open.
  In the composer, check that an installed, stopped local model has a play
  button to the left of the picker. Use the cancel icon to cancel startup or
  stop a running model, and verify it is disabled while stopping. Confirm that
  Send works with a draft while the model is stopped or loading. Verify the
  message sends once after load and a follow-up reuses the loaded model. Stop
  during startup and verify the draft stays in the composer. Stop a response and
  verify the next turn reuses the loaded model. Select another model and verify
  the allocation remains. Start that model and check that the old allocation
  is released before the new one loads. Check
  reuse between chat and the Local API in both directions. The worker and
  weight estimate should stay the same when using the same model. Try Start
  and Send with a different model. Check that Cancel keeps the existing
  worker and draft, and that confirming releases the previous worker.
- **Browser:** Run the same flow in the staged default and
  `BROWSER_ENGINE=chromium` apps. Open Browser with Command-2, visit an HTTP or
  HTTPS test page, follow a link, and exercise back, forward, reload, and stop.
  During a slow load, verify the progress overlay stays inside the address field
  without shifting the page and clears after completion, Stop, or an error.
  Verify opening and reopening splits the workspace evenly after excluding the
  left sidebar, including after dragging the divider or resizing the window.
  Check the browser’s 320-point minimum while resizing.
  Close the last tab and confirm a centered New Tab button on the native
  selected-tab background with no tab strip or +, including after hiding and
  reopening the sidebar. Open a new tab with New Tab, switch back
  to a populated tab, and check focus and
  shortcuts with chat and the browser sidebar focused. Hide and reopen the sidebar,
  confirming tabs, page history, and the selected conversation survive. Quit with
  several tabs open, then relaunch and open the sidebar. Verify the tab order and
  selection, and use a local HTTP fixture to confirm each page loads only when
  first shown. Close a tab and repeat the restart to verify it stays closed. Check a refused
  connection, light and dark appearance, resize, and app quit with pages open.
  For Chromium, verify nested signatures and confirm that its helpers exit with
  the app. Check that a fresh Chromium launch can browse without a Keychain
  prompt. Check that rebuilds have distinct Keychain service/account values
  and browser profile identifiers in their Info.plist. The default bundle should
  contain no CEF framework or helpers.
- **Projects and threads:** blank sidebar and detail surfaces when no project or
  thread exists, with creation available from the toolbar and menu. Check stable
  selection, rename, New Thread/Command-N, independent transcripts and drafts,
  model settings, and launch restoration. Main chat has no tab strip. Check that
  the native right inspector opens without tabs, resizes using its divider, hides
  from the toolbar toggle, and can be hidden and reopened without changing the selected conversation. Check the panel toggle
  at minimum window width. New Chat and the panel toggle use native toolbar
  placement and styling when the inspector opens and resizes; there is no bottom panel or
  chat-tab keyboard commands.
- **Composer and chat:** model search/filter/recent choices, Return to send,
  Shift-Return for a newline, Escape to stop, Markdown rendering, scrolling,
  error feedback, and switching threads while a response streams. A new thread
  shows only the composer, without an empty conversation message.
  Use the paperclip to open the project folder, cancel the picker, then attach
  a photo, PDF and text file. Check removal, attachment-only sending, filename
  display in the transcript, and independent attachment drafts after switching
  chats and relaunching. Verify an unreadable file leaves the valid attachments
  in place and that a text-only Fritz model leaves photos in the draft.
  On macOS 26, verify that the chat header's Inferno variable Gaussian blur
  (up to 24 points at 30% opacity) affects only
  transcript content beneath it, with a gradual transition from the window top
  through 48 points below the chat heading. Text farther down stays sharp.
  Scroll text across the bottom of the heading and across message boundaries
  within the fade to check for a visible cutoff.
  The header has no horizontal divider or bar background.
  Verify that actual scrolling content extends behind the toolbar to the top
  window edge, without reflection or repetition, while foreground controls stay sharp.
  Empty space must stay clear, with no material tint. Check the top of history,
  empty chats, thread switching, and inspector reflow in light and dark appearance.
  The blur copy disables text selection so Inferno can render it as a SwiftUI
  layer; verify text and code selection still work in the original transcript.
  Relaunch with a saved Markdown transcript taller than the viewport. Before
  scrolling, drag to select part of a visible response paragraph and copy it
  with Command-C. Repeat for a user message and a code block.
  Check paragraphs and code blocks for shader placeholders while scrolling.
  Blur must spread past the text column's left and right edges without a hard
  cutoff, while message wrapping and alignment stay unchanged.
  Reduced Transparency fades the overlapping content without the blurred copy.
  With a long Markdown transcript, resize between minimum and wide window sizes
  and open/close the inspector, both at the bottom and while reading history.
  Check that the native scrollbar thumb sits flush with the right edge of the
  chat pane, with the inspector both open and closed, while the messages and
  composer retain their insets. Check both overlay and always-visible scrollbars.
  Verify messages remain visible, the latest message stays above the composer
  when following, and scrolling reaches both ends without blank overscroll.
- **Model storage:** native pop-up path control aligned at the trailing edge in General Settings; download setup
  shows the destination and Change opens General directly at Model Storage,
  shared persisted default across windows/relaunch, chooser cancellation, empty storage,
  Move Models/Keep Existing/Cancel with existing files, actual installed folder display,
  progress cancellation/retry, conflict and active-use errors, and Quit during a move.
- **Settings:** exactly one app-menu Settings item and Command-comma reopening the
  selected page. Navigate the Chat, Integrations, and Advanced sidebar groups by
  keyboard and confirm the visible controls or empty state track the selection.
  OpenUI is the final sidebar item. Check the shared title-free
  unified toolbar, native traffic lights, a
  persistent sidebar without a toggle, and a detail background that fills its
  column in light/dark appearance. Verify that pane names appear in the sidebar
  and each detail starts with its controls or status. Check the row spacing
  and borderless group fills. General appearance,
  update channel, and CLI install feedback. Click the label, blank space, and
  chevron in General’s Licenses row. Verify the sheet scrolls through the local
  model licenses and Ollama link and closes with Done. In Memory, verify the
  native list and toolbar in empty and populated states, and exercise adding,
  editing by double-click, and deleting a selected memory. In long Settings
  pages, check that overlay and always-visible scrollbars stay on the right
  edge of the detail column.
  In Decision, verify the unboxed catalog links and their diagonal arrows.
  Check Automatic, setup guidance when empty, local and remote
  choices, persistence after relaunch, and
  feedback when a selected model is removed. Open both catalogs and check the
  Decision Models filter on first open and when each window is already open.
  In Local Models, start an installed
  decision model while a local chat model is running. Verify both statuses, reject
  a second decision start, and verify that Stop and Quit release the decision worker.
- **Model windows and picker:** New Local Model/New Remote Model commands and
  toolbar routes open the separate lists, including unconfigured catalog choices.
  Local Models and Remote Models use visible native window titles, toolbar search
  and actions, and standard Table appearance without duplicate content headings
  or custom footers. Local Models has no add/import/export controls; Remote Models
  owns these actions and includes API services such as Ollama. Model licenses are
  under Settings → General → Licenses, with no license links in setup/download sheets.
  A selected local model opens a content-sized native sheet with a leading-aligned
  details grid, consistent row spacing and outer margins. Model/download/memory
  records and Saving to sit inline beside Change; no grouped
  record card, redundant Not installed status, fixed-height empty area, or separate
  destination footer. Check long names, wrapped errors, linear progress, memory
  warnings, Settings navigation, Escape, and Command-Q after presentation updates.
  With fresh preferences, Local Models selects Local and sorts the flat table
  by release date, newest first. Verify standalone Ollama Library entries are
  hidden by default.
  Clear Local, quit and relaunch, and verify both sources appear. Check
  searching by family and model name and opening setup directly from a model
  row. Click each column header twice and verify the sort direction changes.
  Check numeric ordering for Download, Est. RAM, and Context, including mixed
  units and unavailable values. Check that the Context sort uses the first
  displayed value when Automatic and maximum differ. Check each model type filter, clearing it
  by clicking again, and combining it with a source filter and search.
  Quit and relaunch with a different column sort and active source, model type,
  and table-menu filters. Reopen Local Models and verify that the sort direction,
  active filters, and matching rows are restored.
  Resize the window and check the leading source filters, trailing model type
  filters, and separator above the table.
  Check that Runnable fits at minimum width and shows “Runnable on this Mac”
  on hover. Toggle it from the filter row and from Filter Models and verify
  both controls and the displayed rows track the same selection. Quit and
  relaunch with Runnable selected, then switch to Ollama and verify it clears
  and is disabled.
  At the Local Models window's minimum width, verify the model columns fit
  without horizontal scrolling. Check that Model shows the name and type,
  Download shows the rounded file size, and Est. RAM shows approximate weight
  and KV cache memory where available. Check whole and half GiB totals, the
  `≅` prefix when 8-bit is selected, and a weights-only estimate when cache data
  is unavailable. Check the reference context and cache modes in the estimate's help.
  Double-click an Ollama Library row to verify its description and capability
  list are available in Model Details. Search for TinyLlama and PPLX Decider Flash
  and check that each appears through its Fritz row, with Ollama Details in
  its context menu. Search for Qwen 3.6 and check that the Ollama 35B reference
  remains alongside the Fritz 27B variant. Check that Install in Ollama appears for
  a missing variant, and that an installed variant shows its status on reopen.
  Verify that Local includes Fritz builds sourced from Ollama and hides
  standalone Ollama Library listings and the Ollama Capability menu item.
  Search for Qwen 4 under Local and open its native setup sheet. Check the
  download size and memory recommendation.
  Switch to Ollama and verify that both Ollama row types appear and that
  capability filtering narrows the results.
  Clear the source and verify that previous source changes cleared inapplicable
  filters. In Remote Models, toggle Show Ollama and check both
  catalog and configured provider rows. In Local Models, open Filter Models by
  Control-clicking the table. In both filter menus, check that Clear appears
  first while filters are active, resets them, and disappears afterward. In
  Remote Models, check that the toolbar indicator resets.
  Check compact Context values, exact token counts in help, and the selected
  cache mode or 8-bit recommendation alongside the count.
  Check the Context column uses the latest measured Automatic fit for the
  selected KV cache setting. It shows one count when Automatic equals the model
  maximum and Automatic/maximum when the counts differ.
  Start a model download, close the sheet, and check progress in Local Models.
  Reopen the sheet during the transfer and use Stop Download. Verify that
  downloading again resumes the saved bytes and closing the sheet leaves the
  chat selection alone.
  Local Models has no Provider column or provider picker in local setup/edit.
  Remote Models shows providers with recent models first in comma-separated,
  tail-truncated summaries; setup/edit/remove acts on the selected provider.
  The composer always offers Choose Model; Local and Remote filters precede
  providers and filter without opening setup. In the chat and Inbox pickers,
  verify that Local shows Fritz-managed models and Ollama remains a separate
  provider filter. In mixed Recent results, check that installed Fritz models
  show the drive icon alone and Ollama models show the provider name once.
  When provider chips overflow,
  verify the ellipsis menu opens with Local Models and Remote Models first.
  Check that both shortcuts open their list windows and that an overflow
  provider can be selected and cleared while the picker stays open.
  Verify ready selections, remote
  credential setup, local download confirmation, cancellation/draft retention,
  native setup/edit/download/import/export titles, forms, pickers, disclosure
  controls and buttons in light/dark appearance,
  successful setup selecting the chosen model, and decision-model exclusion from
  chat. With two conversations, open setup from Local Models and choose Use
  Model. Verify the original conversation’s picker and saved selection update
  while the other conversation keeps its selection. Check blank/populated lists
  and model process controls (manual startup, weight load/unload, installed path
  and Finder reveal, PID, address, HTTP 503 while unloaded, errors, and quit
  cleanup), an empty Local API listener at app launch, Service status, and
  reopening a previously selected page (including General when a saved page no
  longer exists). Omit settings pages that have no controls or status to show.
- **Providers:** combined LLM and decision provider list, add/edit/cancel, field
  labels, discovery and refresh, default/manual model choices, validation, and
  connection errors.

Check keyboard focus and command targets when moving between chat, popovers,
and Providers. Exercise accessibility or reduced-motion/transparency settings
when the changed behavior depends on them. Capture before/after screenshots
when they help review a visual change, using synthetic text and no credentials.
With an app-owned sheet open (including model setup and folder choosers), verify that Command-Q,
the app-menu Quit item, and a system Quit request terminate the staged app
without first dismissing the sheet. Repeat while the sheet has keyboard focus
or cancellable work is in progress when those states are affected.

The native composer keyboard test runs with application activation prohibited
and an offscreen panel that cannot become key, while another window contains
matching text. It dispatches events to the real owning window and verifies mention
insertion, stable references, Return-to-send, Escape dismissal, and Shift-Return,
and checks that the other window is unchanged. The composer resolves its editor
through its own containing window, so this test needs no unlocked foreground session.
A scoped event monitor excludes
unrelated desktop keyboard input, and a common-mode watchdog bounds the modal
session. The fixture restores the prior activation policy on teardown.
Keep the environment and behavior assertions when changing keyboard handling.

## Shared UI snapshots

`tests/FritzUISnapshotTests` compares the public FritzUI controls using
[swift-snapshot-testing](https://github.com/pointfreeco/swift-snapshot-testing).
The dependency is test-only. The test harness settles native controls in an
offscreen AppKit window with
explicit appearance, sRGB color space, and a fixed 2× window backing scale. The
native window backdrop matches the hosted fixture background so translucent table
headers do not inherit the desktop appearance. It
captures a 2× bitmap and passes it directly through `assertSnapshot(of:as:)`. Comparing the
bitmap avoids resampling it at the attached display's backing scale. Fixtures set a
fixed size, English locale, light/dark color scheme, blue tint, and hidden scroll
indicators, with synthetic model/provider values and no network or credentials.
Model-download fixtures pass a fixed 32 GB Apple silicon hardware profile so
memory warnings and hardware summaries do not depend on the runner's Mac.
The fixture uses `scrollIndicators(.never)` before initial layout so SwiftUI
cannot reserve a legacy scrollbar gutter based on the user's preferences.
AppKit scroll views are also pinned to overlay scrollers.
Native table column widths are rounded up to whole points before capture to avoid
a half-point autosizing variation in header dividers across AppKit initialization contexts.

Run `mise check-ui-snapshots` before committing shared UI changes. CI enables
comparison mode in the full root Swift test suite after compiling it, and
uploads mismatches from `dist/snapshot-failures`. Ordinary
`mise test` skips the visual suite so CLI/unit tests work without a GUI session.
A missing reference fails comparison without creating a new baseline. The
comparison command rejects recording mode.

For a deliberate new or changed reference, first run comparisons and inspect the
failure, then record only the affected tests:

```sh
FRITZ_SNAPSHOT_MODE=record swift test --filter SharedControlSnapshots/testModelPickerPopulated
mise check-ui-snapshots
```

Use `FRITZ_SNAPSHOT_RECORD_PREFIX=models-download-` when recording that family
in the full suite's AppKit initialization context. Unmatched snapshots still
compare; comparison mode ignores this recording selector.

Recording intentionally reports test failures while writing references. Review
every new/changed PNG in `tests/FritzUISnapshotTests/__Snapshots__` before the
comparison run. Never use recording in CI or relax precision to accept a change.
Most references use macOS 27.2.1 (26B131), Xcode 26.6 (17F113), and
Swift 6.3.3 on Apple Silicon. The Models editor and remote model Advanced
disclosure references use Xcode 27.2 (27B52) and Swift 6.4.2 on the same
macOS build. CI requires the exact Xcode version and build recorded in
`mise.toml`. Use that toolchain to compare or record references.
The initial set used macOS 26.6.2 (25G83).
The macOS 27 refresh was reviewed against the unchanged application at 9c076a1:
image dimensions and fixture content stayed unchanged; native control tint,
disabled appearance, and glyph rendering changed. Native rendering depends on
the OS; compare on the current baseline and review intentional OS upgrades.

## Dialog snapshots

The root package and app package use the same Point-Free SnapshotTesting
image comparison and an offscreen fixture that attaches a real SwiftUI sheet
to an AppKit window. The fixture waits for stable pixels and captures the
sheet at the window's actual content size in light and dark mode. The model
download and browser dialogs change state while one sheet stays attached,
and the tests assert that the native window grows to fit new content.

The suite uses synthetic model transfers, browser profiles and account names,
project names, and stored message text. It does not read browser profiles or
Keychain items, or use the clipboard. Model provider setup and catalog download
also retain their hosted-view snapshots. System file panels, native confirmation
menus, keyboard routing, and actual window interaction require separate native
workflow checks.

`mise check-ui-snapshots` compares both packages. To record reviewed app
references for an intentional change, run the app suite through the build wrapper:

```sh
mise exec -- python3 scripts/build-cache.py zsh -c '
  FRITZ_SNAPSHOT_MODE=record swift test --package-path app \
    --scratch-path "$FRITZ_APP_SWIFT_BUILD" --cache-path "$FRITZ_SWIFT_CACHE" \
    --filter AppDialogSnapshots
'
```

Set `FRITZ_SNAPSHOT_RECORD_PREFIX` inside that command or narrow the test
filter to limit recording. Follow the same before-and-after review procedure
for both packages.

Coverage includes model search, empty/no-results, recents/selection, badges,
Bedrock and generic adapter separation, horizontal provider filters, provider
categories/search, and enabled/disabled content, primary, inline, link, panel,
and toolbar buttons in
both color schemes. Floating Liquid Glass styles produce incomplete transparent
readbacks with this renderer on macOS 26; verify those styles in the staged app
instead of committing blank baselines. App-specific loading/error, streaming,
keyboard routing, and persistence
still require the native workflow checks above. Hosted form fixtures cover form content. Use the attached-sheet fixtures for
actual sheet sizing, and check shortcuts and modal shutdown in the staged app. Snapshot comparisons
complement `mise test`; they do not replace those interaction checks.

If a task introduces snapshot tests, compare the affected suites before updating
references. Inspect actual, expected, and diff images. Record only intentional
changes, review them, then rerun with recording disabled. Do not loosen tolerances
or blindly regenerate baselines to make failures pass. Report the observed
workflow, test results, and any rendering/environment limitations.
