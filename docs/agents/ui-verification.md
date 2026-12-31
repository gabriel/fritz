# Native UI verification

Fritz and [Hancho](https://github.com/gabriel/hancho) use the same chat,
project and Local Models views in `FritzChatUI` from
[Swift Component Catalog](https://github.com/gabriel/swift-component-catalog). Keep host-specific actions in
the host. Exercise the local-only presentation when changing those views.
Hancho owns its app tests and screenshots in its repository.

Check the project list in the catalog’s **Projects & History** example and
the sample workspace. Fritz embeds the same `ChatProjectsSidebar` in an
AppKit split. The [workspace tests](../../app/Tests/FritzTests/WorkspaceTests.swift)
cover native window resizing, sidebar collapse and browser expansion. Review the
`fritz-header-*.png` and `fritz-composer-*.png` captures in the
`component-catalog-previews` CI artifact for the actual Fritz window at
540, 792 and 960 points. Check that the project
sidebar extends behind the traffic lights, the Projects heading clears the
toolbar and the project controls are distinct from chat navigation. Check
the shared window label, remove button, model picker and send control at
each width.

Use `mise build` for incremental Debug builds of the complete staged app during
UI development and verification. Use the mock-provider setup in
[runtime verification](runtime-verification.md). Inspect the actual native
surface affected by the change; process launch and compilation do not verify
layout, focus, command routing, or state restoration.

Trace shared style/layout components to their consuming views. Check the
relevant light/dark, empty, populated, loading, and error states. For changes to
the following surfaces, include these behaviors:

- **First launch and New Project** — Check in-window onboarding at the default and
  minimum window sizes in both appearances. With no projects, verify that launch
  shows Get Started and suggests First Project. Cancel, reopen the window and confirm onboarding
  stays closed until the next launch. Verify the composer is absent, New Chat,
  Previous Chats and Context are disabled, and the New Project button opens setup.
  Create a project and relaunch into chat.
  Open New Project from the toolbar, File menu and ⇧⌘N. Each should start with
  name and optional folder in the main window. Verify Continue checks the name
  before showing model and orchestration controls. Go Back and check that all
  choices survive another Continue. Confirm Project Settings stays a single sheet.
  Verify Cancel, Escape and Quit, including with a draft in the current chat.
  With orchestration off, check provider recommendations, manual IDs, local
  downloads, cancellation, errors, retry and creation without a model.
  Pick different models for two projects on a mock provider. Verify new chats
  use each chosen model after relaunch and the app default is unchanged.
  Toggle orchestration on and off. Verify Default Model and Plan Model keep
  an explicit selection. Check that Models starts collapsed. Switch providers
  before and after setup, expand Models and edit Plan, Worker, Fast and Decision
  in that order. Collapse, expand again and verify the choices persist.
  Create a project without a Decision Model and check that planning works.
  Create another with all four roles and verify that Create Project enables
  routing without a second action. Neither should enable the separate
  chat decision tool. With OpenAI, verify GPT-6.3 Astra for Plan, GPT-6.2 Sol
  for Worker, GPT-6 Luna through Decisions for routing and chat Luna for Fast.
  Change Worker and Fast. In New Project and Project Settings, verify that
  **How orchestration works** opens the Orchestration section on getfritz.app
  without changing the draft. Save and verify the
  choices after relaunch.
  Verify Astra / Sol / Luna appears when collapsed, with full model names
  in the pickers. Check Opus / Sonnet for Anthropic and OpenRouter
  and Carbon / Helium / Flash for Gemini. Check duplicate connection names,
  missing models and keyboard disclosure. Verify there is no Optimization
  picker in setup or Advanced. Verify that Advanced shows Instructions
  and worker access only. Check decision setup and cancellation. Verify the
  role choices survive opening and closing Advanced.
  In setup, Project Settings and the composer, apply OpenAI, Anthropic,
  Google and OpenRouter from Preset. Check the roles above before and after
  provider setup. Try two connections for one provider and verify Plan, Worker
  and Fast stay on the selected connection. Cancel setup from the composer
  and check the draft is unchanged. Switch from Local to a provider preset
  and check the Decision choice and local-only source restrictions. Choose
  Custom and confirm the roles stay editable, including Provider in setup
  and Project Settings. Save, reopen and check Custom even when the roles
  match a preset. Change Fast alone and verify the preset reads Custom.
  In setup, Project Settings and the composer, apply Muse Glimmer, Qwen4,
  Local, Local with Routing and Remote Plan + Local Workers. Check that
  each named preset is disabled until that model is installed. Check missing downloads and
  connections, a shared or separate Fast model, switching remote providers,
  Cancel and Save. Verify local-only source restrictions survive each preset.
  Reopen the project and compare the saved roles. With a remote planner,
  check that complex assignments stay local and protected sources remain blocked.
  With no local router, verify the mixed preset runs a fixed local worker.
- **Window and toolbar:** traffic lights, drag regions, resize/minimum width,
  and Settings opening with Command-comma. Verify one chat detail and a collapsible sidebar.
  Widen the sidebar, then narrow the window to its minimum and expand it again.
  Check that the project folder icon and the full Send button stay visible with a long
  model name. At the narrow width, hide and show the sidebar from the toolbar
  and with ⌃⌘S. Repeat after relaunch. Verify that opening another window or
  sheet stops the shortcut and browser commands from acting on the workspace.
  Close the workspace and reopen it using ⌘1, the Dock and Show Fritz in the
  menu bar. Check for a single window with the saved frame, divider, draft
  and one working toolbar. Repeat with the workspace minimized.
  Start a new chat with ⌘N, switch models, then reopen the first chat from
  Previous Chats. Check each draft and transcript after relaunch. Verify title
  search, archive, restore, delete cancellation and confirmed deletion. Check
  that a mock history lookup excludes archived and deleted messages.
  Confirm New Chat, Previous Chats, Context and Browser are grouped on the left,
  the selected project name is centered and the checklist is immediately left
  of Model Status on the right. Open and dismiss Tasks and Artifacts with the
  button and Escape. In both appearances check an empty chat, then send an
  attachment and a request with a worker plan, checkboxes and a fenced code
  block in the reply. Check live and stopped states, jumps from each section,
  Older and Newer beyond 20 turns, a new chat, project switching and relaunch.
  Verify a failed tool produces no artifact. Check
  a long project name, rename the project and verify the title follows the
  selection even with the sidebar collapsed. Check that the name appears without
  a directory too. Hover for the attached folder path and check that there is no
  removable folder above the composer. Open Chat Context with the brain button.
  Confirm the composer no longer shows a separate info button.
  Check the resizable Settings sidebar and keyboard selection in both
  appearances. Reopen Context and confirm a single window follows the selected
  chat. Edit Draft in each window and check both copies, including tab mentions.
  Scroll through long history, tool arguments and results in Conversation.
  Check that temporary changes reach the model, preserve the saved transcript
  and clear on chat switch. Check invalid tool JSON and Restore Original History.
- **Projects** — Create a project with the suggested name-based folder,
  one with a chosen test folder and one without a folder. In Get Started and
  New Project, choose two folders in succession and verify the name follows
  each selection. Type a custom name, change folders and check that the name
  stays put. Select Directory → Use Folder Name and verify the saved name and
  folder. Changing folders in Project Settings should keep the project name.
  Verify Continue accepts an existing default directory and Create Project
  preserves its contents. Cancel after Continue with a missing default folder
  and verify no directory was created. Check duplicate names, folders assigned
  to another project, missing chosen folders and files at the suggested path.
  Each error should appear over the first step without moving the controls.
  Dismiss the error, correct the choice and retry. Check Cancel, Escape and
  Quit. Check that each
  project has one selectable row without thread titles or a disclosure arrow.
  Check that the sidebar lists only projects and has no rows after cancelling
  first-project setup. Switch between projects with keyboard and mouse. Use New Chat,
  resume an older chat, switch projects and relaunch. Verify each project restores
  its current chat, draft and model. Check that Previous Chats and Archived show
  only the selected project’s history. Archive and restore from the toolbar.
  Restore a fixture with Global Chat active and verify that Fritz opens the
  first sidebar project with its saved draft and model. Check that Global Chat
  history stays separate. With no saved projects, verify setup opens instead.
  Confirm clicking empty sidebar space or Command-clicking the selected row
  keeps the current project selected. Verify history tools are scoped to that
  project and activity omits message text.
  Pick different models in two projects, reopen older conversations, and verify
  New Chat remembers each explicit model choice. Check the compact Astra / Sol /
  Luna label, hover details, planning alone and shared roles. Click the names
  or Choose Models with no Plan selected. Check that Orchestration Models
  shows Plan, Worker, Fast and Decision in order, without a disclosure or
  project details. Try search, recents, Thinking and Speed under Plan. Change
  all four roles and cancel. Check the chat draft, models
  and worker access are unchanged. Save edits to an older chat's Worker only
  and verify New Chat uses the previous project default. Verify Save enables
  routing with available models, including for a former fixed-worker project.
  Check the notice for projects with a separate complex-task model. Test unavailable decisions,
  retry, provider setup and local downloads. Switch off Orchestration and
  verify the composer opens the single-model list directly.
  In both appearances, check that the action buttons in New Project, Project
  Settings, Orchestration Models and Advanced use Liquid Glass on macOS 26
  and later. Check that Cancel matches Advanced and only the primary action
  is tinted when Save appears alongside setup. Verify Retry and
  disabled buttons.
  Check Project Settings for the active and an inactive project. Verify both show
  the saved choices and no instructions field. In New Project and Project Settings,
  check that a single Directory menu shows the current path. Choose a long
  path, verify the full path on hover and cancel a second folder selection.
  Select No Directory directly from the menu and verify the path clears. Check
  that no folder description appears below the row. Switch to Default Directory,
  rename the draft and reselect the earlier path before saving. Turn off
  Orchestration and verify Models and Advanced disappear and the
  Default Model remains. Verify a saved model change applies only to that
  project’s current and new chats. Check that Context and the mock request
  offer file reads, edits, creation and Trash in the project folder with no
  command tool. Switch to a temporary folder and verify only reads remain.
  Compare turning off Context → Filesystem to removing
  the project folder, and reopen a chat with a missing folder. Customize routing
  in one project, switch projects and inspect mock requests. Verify that Cancel
  discards edits. Upgrade projects with inherited and explicit settings and
  confirm both retain their prior choices. Check scoped
  history reads by ID and search. On a legacy fixture with multiple data profiles,
  check that Open Legacy Data restores separate drafts, memories and providers.
- **Memory and context:** In Context, change and restore system, compaction and
  OpenUI prompts. Change a tool description, the web date template and the
  attached folder guidance. Check the file stays unchanged, default templates
  remain available, and preview matches the mock request. In both System Instructions
  and Filesystem, check a read of a nested `AGENTS.md` in a folder without root
  guidance. Check two different subfolders, a repeat read and a failed read.
  Expand Last Read and compare it to the tool output. Verify worker reads show
  only the path, Open targets the correct file, and changing folders clears the list.
  Compare the estimate
  while varying only the draft. Verify tool schemas and toggle groups with and without a tab
  mention, a connected app and a read-only test folder. Verify enabled apps
  appear automatically, and a saved group opt-out persists until re-enabled. Remove the folder and
  confirm it stays detached on chat switch. Disable memory sharing, check the
  next request, then re-enable it. Open Manage with no saved entries.
  Check the compact sheet and Liquid Glass controls in both appearances. Hover
  over the info icon beside Done to read the sharing notice. Add a synthetic fact with Return, then another with Add. Check
  sheet resizing, search, and the empty state after deleting the last entry.
  Confirm /remember prefills the field for review, check /memories, and compare
  Chat Context with a mock request after compaction. Verify /forget
  requires confirmation and that deletion removes the entry from the next memory snapshot.
  In a compacted chat, check the **Search Chat History** group, confirm a lookup
  finds original sent text outside the summary, and check the activity icon
  without exposing the query or result. Edit the summary temporarily and check
  that only current-chat search disappears. Disable the group and check both
  history tools disappear.
  Enable Automatically Save Memories in a disposable profile with a mock
  decision provider. Check that a new fact appears once with the Automatic label
  in an open list, that editing clears the label, and that deletion survives
  relaunch. Check an unavailable decision model, a cancelled chat and disabling
  generation during a judgment. Verify an explicit “don’t remember this” at
  the end of a message skips the judgment and the next eligible message still
  works. Verify a fresh profile still defaults to off.
  In both New Project and Project Settings, select Advanced. Click the title,
  empty space and trailing chevron of Instructions. Check that Space toggles
  the focused row and that selecting expanded text keeps the row open.
  Check the same behavior for imported skill Instructions and tool Parameters
  in Chat Context. Confirm new projects have no per-source switches. On a
  project with saved local-only sources, remove restrictions, cancel and check
  that they remain. Repeat and save to verify removal persists.
  In Context → Skills verify only
  ordinary skills are listed. Pause Skills and reopen Fritz. Check
  the project preview still offers orchestration until its own toggle is off.
  Confirm OpenUI renders by default and that a saved opt-out survives restart.
- **Orchestration monitor:** Follow the [worker plan steps](runtime-verification.md#worker-plan)
  in a disposable profile. In both appearances, resize from the minimum window to
  full width and check that Flow becomes compact and then a list without
  clipping. Switch between Flow, Lanes and collapsed during a run and after it.
  Check that steps move between arrangements with their text attached, bars
  grow while running, and the reply below never jumps when the answer finishes.
  Hover, click, use the arrow keys, Space and Escape on steps, and confirm Escape
  closes details, including a hover preview, without stopping the reply. Pin one
  step, hover over another and check the first stays open. Tab to a step and check
  the arrow keys move to the next one, not back to the composer. Check roles, reasons,
  reads, tokens and a **Not started** task that names its dependency. Stop during
  a worker, reopen the chat and check the run starts collapsed with nothing
  running. Check routing
  failure, a reply saved by an earlier version, and an ordinary reply, which shows
  no monitor. With Reduce Motion, changes crossfade and nothing rotates or pulses.
  With VoiceOver, each step reads as one element and only failures and the end of
  the run are announced. In Activity Monitor, a running plan should use under 10% CPU
  on screen and about the same as an ordinary reply when scrolled away. A repeating
  SwiftUI animation redraws the whole window and takes around 50%. Verify no assignment, read contents or report
  appears in details or the copied timeline.
- **Local model status:** Check the upper-right toolbar at minimum and normal
  widths. Verify the chat extends to the bottom inset with no status bar or View
  toggle. Check the available memory percentage with no model loaded and during remote chat.
  Open Model Status with no local model running and again with a loaded model.
  Compare the toolbar percentage, help and VoiceOver value with the free or
  cached share of installed RAM. Choose **Details** and verify the
  pageable memory estimate, swap and the pressure explanation. With a
  loaded model, check weights, conversation cache and working space. Verify
  **Overview** returns to the compact summary.
  Review the idle button and popover in `model-status-*.png` and the running
  model in `sessions-*.png` in the light and dark catalog previews.
  Verify Local Models and Remote Models are available in both cases. In a project,
  verify Orchestration opens that project’s settings. Check keyboard navigation
  and confirm each action dismisses the popover before opening its destination.
  Load a local model without sending a message. Check its short name and separator
  before the percentage, and its full name and free or cached RAM in the popover.
  Check the green indicator for a loaded or running model and the orange clock
  during startup and shutdown.
  Open the popover and verify live phases and model weight estimates. Check
  the toolbar’s Context tooltip and Overview for matching token usage. Switch chat models and check that resident models remain listed.
  Click each model's status to open its Model Status sheet. Check live startup
  progress as a whole percentage, Local API details, and the installed
  file action. In Edit Models, start the Local API and check that its status row
  shows a linear bar, the weight-loading percentage when available, and
  “Preparing context…” before Running. Check that stopping or failing clears
  the progress bar. Stop a model from the sheet and start it again while the sheet stays
  open. Verify Stop cancels chats using that model,
  including an active turn. Check Escape and Command-Q with the sheet open.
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
- **Computer Use** — With a tool-capable mock model, check the window button
  beside the paperclip and the permission instructions before access. On
  macOS 27.3 or later, check that **Open Privacy Settings** leads to **System
  & App Protection Override** and that the instructions name the staged app.
  Check the recovery path for an app outside a limited grant.
  On a machine with existing access, share a disposable test window. Verify
  Refresh, empty and loading states, window selection and the model disclosure.
  Review a proposed field replacement, decline a press, remove the window
  while approval is pending and confirm no action follows. Check that a model
  switch clears the selection and the next message has no window tools. Disable
  Computer Use in Context and verify the picker disappears.
- **Browser:** Run the same flow in the staged default and
  `BROWSER_ENGINE=chromium` apps. Toggle the right panel with the toolbar and
  Command-2. Check that the window grows and shrinks on the right, preserving
  the sidebar, transcript position, draft and composer width. Resize while open,
  then hide and reopen. Repeat against the screen edge and in full screen,
  where the browser can overlap the chat. Check the menu bar Show Browser
  command with the main window closed. Close with the browser visible,
  reopen and hide it. Check that the new window gives back only the width it gained.
  Visit an HTTP or
  HTTPS test page, follow a link, and exercise back, forward, reload, and stop.
  During a slow load, verify the progress overlay stays inside the address field
  without shifting the page and clears after completion, Stop, or an error.
  Click the picture-in-picture preview to reveal a live tab, including when the
  panel is already open. Verify closing the Web Research window leaves the turn running and the preview visible.
  Close the last tab and confirm a centered New Tab button on the native
  selected-tab background with no tab strip or +, including after hiding and
  reopening the panel. Check focused tab shortcuts, history and session persistence.
  Quit with several tabs open, then relaunch and open the browser. Verify the tab order and
  selection, and use a local HTTP fixture to confirm each page loads only when
  first shown. Close a tab and repeat the restart to verify it stays closed. Check a refused
  connection, light and dark appearance, resize, and app quit with pages open.
  For Chromium, verify nested signatures and confirm that its helpers exit with
  the app. Check that a fresh Chromium launch can browse without a Keychain
  prompt. Check that signed Debug rebuilds reuse the Keychain service, account and
  browser profile identifier within one checkout. Other checkouts and ad hoc
  Chromium rebuilds should have distinct values. The default bundle should
  contain no CEF framework or helpers.
- **Composer and chat:** model search/filter/recent choices, Return to send,
  Shift-Return for a newline, Escape to stop, Markdown rendering, scrolling,
  and error feedback. Empty chat should show the composer without a placeholder.
  Type a mention in the middle of a draft and select with Tab and with
  the mouse. Check undo, marked text, scrolling beyond 20 lines, and highlights
  after switching focus to the browser address field and back. Check Escape
  with a hover preview visible while another window has keyboard focus.
  Use the paperclip, cancel the picker, then attach
  a photo, PDF and text file. Check removal, attachment-only sending, filename
  display in the transcript, and attachment drafts after relaunching. Verify that a
  text-only model leaves unsupported photos in the draft.
  Relaunch with a saved Markdown transcript taller than the viewport. Before
  scrolling, drag to select part of a visible response paragraph and copy it
  with Command-C. Repeat for a user message and a code block.
  Resize the window while reading history and at the bottom in both appearances.
  Verify messages remain visible, the latest message stays above the composer
  when following, and scrolling reaches both ends without blank overscroll.
- **Model storage:** native pop-up path control aligned at the trailing edge in General Settings; download setup
  shows the destination and Change Folder opens General directly at Model Storage,
  shared persisted default across windows/relaunch, chooser cancellation, empty storage,
  Move Models/Keep Existing/Cancel with existing files, actual installed folder display,
  progress cancellation/retry, conflict and active-use errors, and Quit during a move.
- **Connected Apps** — Open Settings → Connected Apps and check that Calendar
  appears in the Apple group. Check a new connection, an empty
  calendar list, selecting multiple calendars, restoring the selection and
  disconnecting. Deny Contacts and check that the row explains how to restore
  access without moving the switches or the Google section. Change another
  switch, restore access in System Settings, then return and retry. Check long
  errors, hover help and VoiceOver at minimum width in both appearances.
  Confirm that Connect Google sits below the group, starts disabled and enables
  when you select a service. Check cancellation, account access errors and
  Disconnect Google.
- **Communications** — Check WhatsApp, Telegram and Slack as separate sidebar
  selections, including restoring the previously selected service. In Slack,
  verify masked input, empty fields, invalid IDs and denied access. Check that
  errors fit beside Connection and that the guide and actions stay in place.
  With a test workspace, verify the exact destination in the approval, decline
  a send, disconnect and confirm that a pending approval cannot send.
  Check that Telegram and WhatsApp connection, pairing,
  refresh and test actions appear outside filled rows. Verify Liquid Glass
  on macOS 26 and later and native buttons on earlier versions.
- **Remote speech and language tools** — Search Remote Models for “TTS”,
  “translation” and a voice name in both appearances. Check capability filters,
  column sorting, and that filtering to LLMs or Decision Models hides these tools.
  Open setup from the toolbar, double-click and context menu. With fixtures only,
  check loading and cancellation, Refresh Voices beside the sheet actions,
  pause and relaunch, key
  replacement during approval and removal confirmation. Confirm that a paused
  provider disappears from the chat tool schema and that tool providers never
  appear in the chat picker. Check Quit during setup.
- **Settings:** exactly one app-menu Settings item and Command-comma reopening the
  selected page. Navigate the Chat, Integrations, Communications and Advanced sidebar groups by
  keyboard and confirm the visible controls or empty state track the selection.
  OpenUI appears under Advanced. Check the shared title-free
  unified toolbar, native traffic lights, a
  persistent sidebar without a toggle, and a detail background that fills its
  column in light/dark appearance. Verify that pane names appear in the sidebar
  and each detail starts with its controls or status. Check the row spacing
  and borderless group fills. Hover over the info icons in Connected Apps,
  WhatsApp, Memory, Harness, Tools and Service. Verify that the explanations
  appear without moving controls, that VoiceOver reads them, and that errors
  and setup links stay visible without hovering.
  Check each pane for standalone actions outside
  filled rows, including Retry in Downloads and Tools. Check Liquid Glass on
  macOS 26 and the native fallback on older systems. Verify the prompt editors,
  sharing controls and Debug test toasts. In General, check appearance,
  update channel, and CLI install feedback. Open Licenses from Maintenance.
  Verify the sheet scrolls through the local
  model licenses and Ollama link and closes with Done. In Memory, verify inline
  entry in both empty and populated states. Check blank and oversized input,
  search, double-click editing, Cancel, and deletion from the context menu.
  Check that Memory Actions beside search targets the selected memory and
  disables when the selection is filtered out or an edit is in progress. Confirm
  an unfinished addition survives editing another memory. In long Settings
  pages, check that overlay and always-visible scrollbars stay on the right
  edge of the detail column.
  Verify there is no Orchestration page in Settings or standalone window in
  the Window menu. A saved selection of the former page should open General.
  In New Project, verify Enable Orchestration starts on. Check that
  Advanced sits outside the grouped rows and no recommendation badge appears.
  Toggle Orchestration before and after connecting a chat provider. Verify
  the provider data and cost notice when routing is ready. Turn orchestration
  off, save and relaunch. Check that planning and delegation stay off.
  Change Plan and verify only the selected project changes.
  Configure a routing Decision Model with the chat decision tool off and
  confirm that cancelling setup preserves both choices. Turn orchestration
  back on, save and check that routing resumes with the saved models and
  source restrictions. Verify the decision tool is
  unaffected. In Settings → Tools, check that Enable Decision Tool starts off in a new profile.
  Confirm the picker appears when enabled and retains the selection after toggling.
  Verify Chat Context reflects the switch and omits the tool and its instructions
  when disabled. Check that the form and its pickers have no model window shortcuts.
  Check Automatic and setup guidance with no ready models. With only Laya
  installed, verify that the other local downloads and remote decision providers
  remain searchable and filterable. Cancel each setup and check the previous
  choice, then complete setup and verify selection after relaunch. Check distinct
  connections for one remote model and feedback when a selected model is removed.
  Open both catalogs from Model Status and check the Decision Models filter.
  In Local Models, start an installed
  decision model while a local chat model is running. Verify both statuses, reject
  a second decision start, and verify that Stop and Quit release the decision worker.
  Check Model Status during a local judgment. A resident decision model should
  appear once and return to Loaded. A temporary model should disappear after
  completion or cancellation. A remote judgment should add no local row.
- **Model windows and picker:** New Local Model/New Remote Model commands and
  toolbar routes open the separate lists, including unconfigured catalog choices.
  Local Models and Remote Models use visible native window titles, toolbar search
  and actions, and standard table appearance without duplicate content headings
  or custom footers. Check Hugging Face import in Local Models and connection
  management in Remote Models, including API services such as Ollama. Model
  licenses are under Settings → General → Licenses, with no license links in setup/download sheets.
  For standalone setup sheets, check the leading-aligned grid, Saving to,
  Change Folder, Close and the current download action.
  Select a local model or click its disclosure triangle. Check that the SwiftUI
  setup controls expand inline and respond to clicks. Verify long names, wrapped
  errors, linear progress, memory warnings, and navigation to Model Storage in
  Settings. Check Command-Q with setup open.
  Resize the expanded row. Check that source, memory, chat checks, reasoning
  and capabilities share lines when they fit. Verify long labels wrap without
  clipping or overlapping hardware results or the download controls.
  With fresh preferences, Local Models selects Local, List and Score.
  Check highest scores first and missing scores last in both directions.
  Compare Qwen4 IQ3_XXS with the same catalog release on the website.
  Check the score attribution and separate throughput on other builds.
  Qwen3.8 27B can show throughput for the exact file with a dash for Score.
  Choose For This Mac
  and check that eligible picks represent distinct families, other results
  include untested and larger models, and standalone Ollama listings are hidden.
  In Families, collapse a group during a transfer and verify the selection clears
  and the transfer continues. Reopen the group and check the details stay
  closed. Collapse it again. Focus the closed group with Show Only, check
  search and shuffle stay in that family, then return to All Families and
  verify the group is still closed. Relaunch and use Expand All Families.
  Switch between List and Families with a selection. Verify the same results,
  one expanded row, and no change of chat or download. Check that shuffle stays
  within search and filters, opens a different row when possible and scrolls
  it into view. Use Up and Down to skip section headings and setup controls.
  Check that Left, Escape and the disclosure triangle collapse the selected
  model and leave section headings open. Control-click a model to show or
  collapse its details and use the host's actions.
  Use a controlled transfer. Verify the full progress, stop and retry actions,
  then collapse or select a different model and check the live one-line bar.
  Check that successful download waits for Use Model, and that hiding a row
  clears its selection without stopping its transfer.
  Clear Local, quit and relaunch, and verify both sources appear. Check
  searching by family and model name. Click each sortable column header twice
  and verify the sort direction changes. Restore For This Mac from the menu.
  Check that Score and Popularity stay visible at minimum width. Click
  Popularity and verify that the largest all-time download count comes first.
  Hover for the repository and date. Check that sibling variants share a
  count and that missing counts sort last in both directions.
  Verify that Version is available in the sort menu and has no separate
  column. Check numeric ordering for Score, Version, Size, Active, Download,
  Est. RAM and Context, including mixed units and unavailable values. Compare Quant
  and Variant independently for IQ1_M and IQ3_XXS. Check that the Context sort uses the first
  displayed value when Automatic and maximum differ. Check each model type filter, clearing it
  by clicking again, and combining it with a source filter and search.
  Quit and relaunch with a different column sort and active source, model type,
  and table-menu filters. Reopen Local Models and verify that the sort direction,
  active filters, and matching rows are restored.
  Resize the window and check the leading source filters, trailing model type
  filters, their compact type picker, and separator above the list.
  Check that Runnable fits at minimum width and explains memory and Metal
  on hover. Toggle it from the filter row and from Filter Models and verify
  both controls and the displayed rows track the same selection. Quit and
  relaunch with Runnable selected, then switch to Ollama and verify it clears
  and is disabled.
  At the Local Models window's minimum width, verify the model columns fit
  without horizontal scrolling. Check column alignment with scroll bars
  set to Always and Automatically, including after a resize. Check that Model
  shows the name and type, Download shows the rounded file size, and Est. RAM shows approximate weight
  and KV cache memory where available. Check whole and half GiB totals, the
  `≅` prefix when 8-bit is selected, and a weights-only estimate when cache data
  is unavailable. Check the reference context and cache modes in the estimate's help.
  Select an Ollama Library row and verify its description and capabilities
  appear inline. Open Ollama Details. Search for TinyLlama and PPLX Decider Flash
  and check that each appears through its Fritz row, with Ollama Details in
  its context menu. Search for Qwen 3.6 and check that the Ollama 35B reference
  remains alongside the Fritz 27B variant. Check that Install in Ollama appears for
  a missing variant, and that an installed variant shows its status on reopen.
  Verify that Local includes Fritz builds sourced from Ollama and hides
  standalone Ollama Library listings and the Ollama Capability menu item.
  Search for Qwen 4 under Local and expand the model. Check the
  download size and memory recommendation.
  Search for M2 Pro. Check that the IQ3_XXS result shows the tested Mac and
  lowest available memory. Its expanded row should distinguish the tested
  window and results for each app and cache from the live context. Check
  that the IQ1_M row and a custom GGUF have no borrowed results.
  Switch to Ollama and verify that both Ollama row types appear and that
  capability filtering narrows the results.
  Clear the source and verify that previous source changes cleared inapplicable
  filters. In Local Models, Control-click the table to open Filter Models.
  Check that Clear Filters appears first with active filters, resets them, and disappears.
  In Remote Models, check that the toolbar has no sort, filter or Show Models
  button. Control-click a provider and choose Show Models. Check the inline
  search by name and ID, clearing, no matches, recent grouping, scrolling and
  Escape. Check that missing metadata is omitted and release sorting appears
  only for providers with dated models. Check Show Models in the provider editor.
  Verify that Ollama appears before and after setup and follows the same
  filters as other providers. Combine model type,
  two capability capsules and search. Verify that each matching model has both
  capabilities and the capsules wrap at minimum width. Deselect each independently
  and verify Clear resets the filters without changing the query.
  At minimum width, check that all four headers fit. Click each twice to check
  both sort directions. Verify Latest Model Release uses the newest known date
  among the matching models even when an older model appears first in the
  summary. Undated providers should sort last in both directions. Confirm the
  selected provider and recent-first model summaries survive sorting.
  Check compact Context values, exact token counts in help, and the selected
  cache mode alongside the count. Check that automatic mode has no idle badge
  and shows Standard or 8-bit during chat. The live window takes precedence
  over a saved estimate. Check that a Less context chat model appears in
  Runnable if the minimum automatic window fits with standard or 8-bit cache.
  Check that Low memory models stay out of Runnable and that neither warning
  qualifies for picks. Return to the window after freeing memory and verify
  that the budget refreshes.
  Before the first Automatic load, check that Context shows the model maximum
  and help explains startup fitting. Afterward, check that Context uses the
  latest measured Automatic fit for the active KV mode. It shows
  one count when Automatic equals the model maximum and Automatic/maximum
  when the counts differ. Check the mode in Model Status after a resize,
  first-text time and rate after a reply, and the saved setting after an
  automatic switch to 8-bit. Use a simulated pressure event to check draft
  recovery, preservation of newer drafts and retention of partial text.
  Start a model download, close the sheet, and check progress in Local Models.
  Reopen the sheet during the transfer and use Stop Download. Verify that
  downloading again resumes the saved bytes and closing the sheet leaves the
  chat selection alone.
  Local Models has no Provider column or provider picker in local setup/edit.
  Remote Models shows providers with recent models first in comma-separated,
  tail-truncated summaries; setup/edit/remove acts on the selected provider.
  Check that Remote Models offers Import in the toolbar and Export Provider
  only on saved rows. Open export from a row and from the editor with unsaved
  changes. Verify both show only the saved connection, default to keyless cURL,
  and copy the preview after switching to JSON or Plain Text. Use a synthetic
  key to check opt-in, key removal and reopening. Check that missing keys show
  an error without leaving an old preview available to copy.
  Paste each format into Import with both Command-V and the Paste button.
  Verify the detected format changes when replacing text, malformed input can
  be corrected, and no provider is saved until Import is confirmed.
  In New Remote Model, switch between OpenAI and Amazon Bedrock. Verify a
  standard OpenAI connection appears under both LLMs and Decision Models.
  Select GPT-6 Luna for routing without re-entering a key or changing chat.
  Check installed and removed local routers with the Decision Tool off.
  Verify an existing standalone OpenAI Decisions connection still opens for editing.
  Expand and collapse Advanced. Verify the form fits without scrolling, including
  the last field, and that the sheet shrinks again. Check that long errors can
  still scroll while the action buttons remain visible.
  In the single-model list and Plan picker, Local and Remote filters precede
  providers and filter without opening setup. In the chat picker,
  verify that Local shows Fritz-managed models and Ollama remains a separate
  provider filter. Select an installed model before loading it. Verify it appears
  first in Recent with a checkmark and does not repeat in Installed. Load it,
  then choose a remote model. Verify the selection stays first and the loaded
  model appears second in Recent. Stop it and check that the remaining rows
  follow saved order. With scroll bars set to Always, verify the picker scrolls
  to the last model without a visible scroll bar. In mixed Recent
  results, check that installed Fritz models
  show the drive icon alone and Ollama models show the provider name once.
  With Orchestration off, verify the chip, cloud and branching arrow beside search match
  the actions in Model Status. Each should dismiss the picker and open Local Models, Remote Models
  or Project Settings. In both appearances, open Advanced and check
  keyboard access to Include Local Chats and any saved restrictions.
  Confirm that the routing Decision Model can differ from the Chat Decision
  Model in Settings → Tools. Verify that selecting a worker model
  does not change the chat model and that setup sheets belong to their window.
  Repeat the Decision setup, cancellation and catalog checks in that window.
  When provider chips overflow, verify the ellipsis menu only lists provider
  filters and that selecting and clearing a filter keeps the picker open.
  Verify ready selections, remote
  credential setup, local download confirmation, cancellation/draft retention,
  native setup/edit/download/import/export titles, forms, pickers, disclosure
  controls and buttons in light/dark appearance,
  successful setup selecting the chosen model, and decision-model exclusion from
  chat. Open setup from Local Models and choose Use Model. Verify the
  composer’s model selection updates and survives a relaunch. Check blank/populated lists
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
and checks that the other window is unchanged. The mention field uses its own
AppKit editor, so this test needs no unlocked foreground session.
A scoped event monitor excludes
unrelated desktop keyboard input, and a common-mode watchdog bounds the modal
session. The fixture restores the prior activation policy on teardown.
Keep the environment and behavior assertions when changing keyboard handling.

## Standalone actions

Use `FritzButton` for standalone actions, `FritzIconButton` for circular icon
actions and `FritzIconMenu` for menus beside them. Set `isPrimary: true` for
the emphasized button. Use `FritzFormActions` in a section footer to keep actions
outside filled rows. Set keyboard shortcuts, roles and disabled states
independently. The component package’s `Sources/FritzChatUI/FritzButton.swift` owns
Liquid Glass and the native fallback. Keep system dialogs, toolbar commands,
menu items and full-row disclosures native.

Review uses with `rg '\bFritz(Button|IconButton|IconMenu)\s*[({]' app/Sources/Fritz`
and repeat in the component package’s `Sources` directory.
In both appearances, check the primary tint, disabled states, keyboard
activation, and the accessible names and help of icon controls. In chat,
check Attach, local model controls, Send and Stop at minimum width, Jump
after scrolling up, and both actions on an approval request. In the shared
Models header, verify Import and Export opens a menu and Export requires a
selection.

## Shared UI snapshots

The Mac mini runs the component package tests from SwiftPM’s pinned checkout
with separate build storage. The `component-catalog-previews` CI artifact contains
light and dark renders of each example and the sample windows. The gallery
uses fixed-size, nonactivating panels. ScreenCaptureKit captures each panel
by window ID and test process ID, excluding the desktop and other windows.
Review these alongside the app’s reference comparisons. They show native
composition, including the toolbar and glass. Check keyboard routing and
interactive states separately.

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

In Codex, use PR CI or `mise test` for shared UI changes. Keep
interactive checks and snapshot recording off the local desktop unless
explicitly requested. Report any manual checks that remain unverified.
For local comparison, run `mise check-ui-snapshots-local`. CI enables
comparison mode in the full root Swift test suite after compiling it, and
uploads mismatches from `dist/snapshot-failures`. Ordinary
`mise test-local` skips the visual suite so CLI/unit tests work without a GUI session.
A missing reference fails comparison without creating a new baseline. The
comparison command rejects recording mode.

For a deliberate new or changed reference, first run comparisons and inspect the
failure, then record only the affected tests:

```sh
FRITZ_SNAPSHOT_MODE=record swift test --filter SharedControlSnapshots/testModelPickerPopulated
mise check-ui-snapshots-local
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
and stored message text. It does not read browser profiles or
Keychain items, or use the clipboard. Model provider setup and catalog download
also retain their hosted-view snapshots. System file panels, native confirmation
menus, keyboard routing, and actual window interaction require separate native
workflow checks.

`mise check-ui-snapshots-local` compares both packages. To record reviewed app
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
both color schemes. On macOS 26, capturing Liquid Glass with `cacheDisplay`
can leave the entire sheet transparent. Both FritzUI snapshot hosts request
the native opaque controls used by dialogs with Reduce Transparency enabled.
Verify glass, tint and focus in the staged app. Never accept blank baselines. App-specific loading/error, streaming,
keyboard routing, and persistence
still require the native workflow checks above. Hosted form fixtures cover form content. Use the attached-sheet fixtures for
actual sheet sizing, and check shortcuts and modal shutdown in the staged app. Snapshot comparisons
complement `mise test`; they do not replace those interaction checks.

If a task introduces snapshot tests, compare the affected suites before updating
references. Inspect actual, expected, and diff images. Record only intentional
changes, review them, then rerun with recording disabled. Do not loosen tolerances
or blindly regenerate baselines to make failures pass. Report the observed
workflow, test results, and any rendering/environment limitations.
