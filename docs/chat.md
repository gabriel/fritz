# Using chat

[Back to README](../README.md)

Fritz restores the last chat you opened in the main window. Each chat keeps its
own transcript, model settings, draft and attachments. Use the paperclip to
share individual files. Use the sidebar to switch projects.

## Tasks and artifacts

Click the checklist to the left of **Model Status** to show or hide the current
chat’s **Tasks and Artifacts**. Select an item to jump to its message. Use
**Older** and **Newer** to browse earlier and later groups of requests.

- **Tasks** shows each request and the status of its reply, along with worker
  tasks and Markdown checkboxes from completed replies. **Answered** means
  Fritz finished replying. Checkboxes reflect the text of that reply.
- **Artifacts** lists sent attachments, fenced code and OpenUI blocks, and
  successful actions that produced files, audio, published sites, drafts or reminders.

Fritz builds the list locally from saved message previews and activity records.
Only checkboxes and complete blocks in the first 5 KiB of each reply appear.
Switching projects or reopening an earlier chat shows that chat’s own list.

## Previous chats

Choose **New Chat** (⌘N) to start with an empty transcript. Chats in a project
use the model you picked in **New Project**. Choosing a new chat or Plan model in the composer
saves it as the default for future chats in that project. Reopening an older
chat restores its own selection and leaves the project default alone. If a
saved model becomes unavailable, select another in the composer.

Open **Previous Chats** in the toolbar to search and resume earlier conversations
in the selected project. Resuming a conversation makes it the project’s current
chat. Finish or stop a response before switching.

- **Archive** moves a chat to **Archived** and excludes it from agent lookups.
  **Restore** returns it to Previous Chats.
- **Delete** asks for confirmation, then removes the saved chat, including its
  draft and attachments. Saved memories and text already quoted elsewhere remain.

Ask a model with tool support a question like “What ferry did we pick in our trip
chat?” Fritz can search message previews and read earlier messages in the same
project on demand. Starting a new chat keeps earlier transcripts out of the
initial conversation context.

In a long chat, you can also ask “Check our earlier messages here for the ferry
number.” Fritz can look for a literal phrase in the original sent text, even
after compaction. The selected model receives short matching excerpts, newest
first, and can request more. For a single message over 1 MB, only its preview
is searchable. Drafts, attachment contents and tool records stay out of the
search. Temporary edits in **Context → Conversation** or to the summary
disable this lookup until you restore the original history or switch chats.

Turn off **Context → Tool Definitions → Search Chat History** to disable
both lookups. This leaves the current conversation and saved memory settings
unchanged. A remote chat model can receive matches when search is enabled.

## Projects

Chat requires a project. When you launch Fritz without any projects, **Get Started**
opens in the main window. Keep the suggested name **First Project** or enter
another. If you cancel, choose **New Project** to reopen setup.

Choose **File → New Project** (⇧⌘N) or the folder-plus button in the toolbar
to open the same guided setup for another project.
The **Directory** menu shows the current path. **Default Directory** follows
the name you type. For example, “Spring Trip” uses `~/Documents/Fritz/Spring-Trip`.
Fritz keeps the contents of an existing folder and creates a missing default
folder when you save. Each folder can belong to one project.
Select **No Directory** to work without a folder.

To start from an existing folder, select **Directory → Choose Directory…**.
Fritz fills in **Name** with the folder’s name, replacing **First Project** on
first launch. The suggestion follows your folder selection until you enter a
custom name. Choose **Directory → Use Folder Name** to switch back.

Click **Continue** to check the name and directory before choosing a provider
and **Plan Model**. New projects
start with Orchestration enabled when the built-in skill is available.
Review the models before clicking **Create Project**. Fritz can delegate
tasks to the selected providers, which may charge for additional requests.
Turn off **Enable Orchestration** to choose a **Default Model**.
Use **Back** to change the name or folder without losing your model choices.
If you already have a project, **Cancel** returns to its current chat.
Changes apply only to this project. If there is no default model, **Create Without Model** lets you connect
one later in the composer. Provider connections are shared across projects.

Each sidebar row opens one current chat. Use **Toggle Sidebar** (⌃⌘S) to
hide or show the project list. The toolbar shows the selected project’s
name in the center and **Model Status** on the right. Fritz remembers where you
left off in each project across launches. If an older version last opened Global
Chat, Fritz opens the first sidebar project instead. Earlier Global Chat data
stays on disk and is unavailable in the project interface.
Use **New Chat** (⌘N) in the main window to start fresh. The previous conversation
stays in **Previous Chats** for that project.

Click the ellipsis beside a project for **Project Settings**. The sheet shows
the project’s saved choices together. Changing the model updates its current
chat and future chats. Earlier chats keep their models. You can edit a project
without switching to it.

Renaming a project leaves its folder in place. A saved [folder](folder-actions.md) gives
each chat read and write access when opened, including moving regular files to
the Trash. Its path, instructions and requested
files can reach the model. Hover over the project name in the toolbar to see
the attached folder’s path. Turn off **Context → Filesystem** to end access until
you reopen the chat. To detach it permanently, choose **No Directory** under
**Project Settings → Directory** and save.
If a folder goes missing you can still read the transcript and edit the project.

With Orchestration enabled, choose a [preset](decision-models.md#worker-routing)
or expand **Models** to change the Plan, Worker,
Fast and Decision models. Changes stay in the draft until you save the project.
**Advanced** includes routing for local chats and any saved source restrictions. Turning
Orchestration off hides those controls and shows **Default Model**.
Projects that previously used app defaults keep those choices in their own
settings after upgrading.

Plan follows each chat’s model. The composer shows short names in
Plan, Worker and Fast order, for example **Astra / Sol / Luna**. Shared names
appear once. Hover for full role and model names. The chat decision tool, providers,
memories, browser and connected apps are shared across projects.

On upgrades with more than one saved profile, **File → Open Legacy Data**
reopens Fritz with the chosen profile. Earlier workspaces stay separate so
their histories, credentials and private data never merge automatically.

Turn on **Show Fritz in Menu Bar** in **Settings → General** to show the Fritz raven
in the macOS menu bar. Click the raven to open Fritz or
jump to the browser, model windows, and Settings while Fritz is running.

## Reading replies

Chat shows tool activity as it happens and a “Worked for…” summary above each completed answer. Expand the summary to
review all tool calls, then click a call to inspect its arguments and result.
When you stop a response, the transcript shows just “Stopped after…” with the elapsed
time. Fritz retains the saved partial text and tool records. Unexpected interruptions
still show the saved text and tool activity. If no duration was recorded, Fritz shows
“Response interrupted.” If a response fails, Fritz saves the partial reply and
shows the reason when you reopen the chat. A tool without a recorded result may
have taken effect. Review the activity before retrying.

Chats open on their latest messages. Scroll up to load earlier pages,
or use **Load Older Messages**. **Jump** returns to the latest response.
Use **Read Full Message** to open the paged text of an unusually large message.

## Model selection and keyboard shortcuts

With Orchestration on, click the model names or **Choose Models…** in the
composer to open **Orchestration Models**. The four roles are already expanded.

- **Plan Model** opens the chat model list, including Thinking and Speed when supported.
  The picker starts with the open chat’s model, even in an older conversation.
- **Worker Model**, **Fast Model** and **Decision Model** use the project’s
  [routing settings](decision-models.md#worker-routing).

**Save** applies your edits. Changing only worker or routing choices leaves the
chat model and the project’s default chat model alone. **Cancel** discards the role edits.

With Orchestration off, the composer opens the chat model list directly.
The list includes model search, provider filtering, recent selections, and
reasoning/speed options for recognized OpenAI models. The selected model appears
first under **Recent**, even before you send a message. If another local chat
model is loaded, it appears second until you stop it. You can scroll through
the rest of the list or select a provider to see its full catalog.

The single-model picker shows friendly model names, the reasoning level, and any
nonstandard speed (Fast or Flex) beside the model name. The first chat defaults to Medium
reasoning and Standard speed. None reasoning is offered only for models with confirmed
support.

Reasoning and speed choices come from the [catalog](https://github.com/gabriel/model-catalog)
revision bundled by Swift and Rust. The catalog declares lifecycle status and supported
defaults per model. Deprecated models remain selectable but are omitted from
recommendations; retired models are unavailable for chat. Unknown model IDs remain
selectable without extra controls until their capabilities are reviewed and added.

Beside the model search field, the chip icon opens **Local Models** and the cloud
icon opens **Remote Models**. With Orchestration off, the branching arrow opens
[**Project Settings**](#projects) for Orchestration. Click the memory percentage
at the top right for the same shortcuts in **Model Status**.
Use the **Local** and **Remote** filters to narrow the list.
Provider filters fill up to two rows, with OpenAI, Anthropic, Google, Ollama, and
OpenRouter first. The ellipsis shows additional providers. The selected model’s
provider appears first in the model sections. Search includes all configured
providers. Recent shows up to five available models, including the current
selection. Completing setup for a downloaded Fritz chat model adds it to Recent
before you send a message. Fritz remembers the last eight distinct selections
and setups, and can fill remaining slots with previously set up local models.

Return sends, Shift-Return inserts a newline, and Escape stops generation.
Use ⌘1 for chat, ⌘2 for the browser and ⌘, for Settings. Open Local Models and
Remote Models from **Model Status** or the **Models** menu.

## Activity and usage

Hover over the info button beside **Copy** on a displayed response to see
total tokens, cached input tokens, and USD cost. Click the button to keep the popover
open. When all calls report cost, Fritz uses it. Otherwise, standard-tier calls use
prices in the shared model catalog, accounting for cache and context tiers. Missing
usage or pricing is shown as unavailable. Earlier summaries remain attached to their
responses after another request or a model change.

## Chat instructions

Edit “You are Fritz, a helpful assistant.” in **Context → System Instructions** or
**Settings → Harness → Default Chat Instructions**. Changes apply to the next
message in each chat without project instructions. Choose **Restore Default**, then **Save**
to bring back the original prompt.

## Skills

A skill gives Fritz reusable instructions for a task. On Mac, open
**Context → Skills**, expand **Instructions** to review a skill and turn it on.
The following skills are disabled by default and use only the tools you allow.

- **Browser Use** (`browser-use`) can research public pages or work with a
  [tab you share with @](browser.md#share-a-tab-with-chat). Try “/browser-use
  Which delivery option is selected?” with the tab mentioned in the same message.
- **Computer Use** (`computer-use`) guides Fritz through a [shared Mac window](#computer-use),
  [connected apps](connected-apps.md) and [attached folders](folder-actions.md).
  Try “/computer-use Find the meeting invitation in Mail, check my calendar and draft a reply.”
- **Morning Briefing** (`morning-briefing`) summarizes your day. Select your
  [calendars and reminders](connected-apps.md) first, then try “/morning-briefing”.

When you upgrade, Fritz adds Browser Use and Computer Use once, keeping any
existing skills with those names. If your list is full, make space and restart
Fritz. Removing a skill keeps it out of the list on later launches.

The selected chat model sees the names and descriptions of enabled skills for
this chat. It can request instructions with `load_skill` when you name a
skill or the task matches. A slash name is a hint to the model. Check the
reply’s activity to see which skills it actually loaded. Remote models
receive the same enabled catalog and any instructions they load. Changes
apply from the next message. Turning off **Skills** pauses the skills listed in
Context while preserving individual selections.

### Computer Use

1. On Mac, choose a chat model with tool support. Click **Computer Use** next
   to the paperclip, then **Open Privacy Settings** if prompted. In macOS 27.3
   or later, click **+** under **System & App Protection Override**, choose
   Fritz, then [choose only the app you want Fritz to control](https://support.apple.com/en-us/149699).
   On macOS 27.0–27.2, look for **Device Control & Data Access**. On earlier
   versions, use **Accessibility**. Return to Fritz and refresh.
2. Choose the app and window, then click **Share Window**. Check the window
   name above the composer and send a request, such as “Which checkboxes are
   selected?” or “Change the title to Trip notes.”
3. Review each proposed press or text replacement. An edit replaces the entire
   field. A press can have consequences such as sending a message. Choose
   **Decline** to block changes for the rest of this message.

The selected model can read accessible text, field values and controls from
that window. With a remote provider, the data goes to that provider. Answers
can quote window contents and become part of chat history. Only share a window
whose contents you are willing to send. Fritz skips recognized password managers
and secure fields. Controls with the same name and action are read-only.
Computer Use does not take screenshots, type keystrokes or
move the pointer. Some apps expose little accessible content.

Remove the window before sending to cancel sharing, or stop the response to
end access. Share again for a later message or after changing models. Turn off
**Context → Tool Definitions → Computer Use** to hide the picker. The optional
skill and the `/computer-use` hint never grant window access.

### Orchestration skill

**Enable Orchestration** in **New Project** or **Project Settings** controls
planning, routing and read-only delegation together. Expand **Models** to
review the [four roles](decision-models.md#worker-routing). Simple requests
can go straight to the Plan Model. For more involved work, Fritz can send
task excerpts to the Decision Model and assignments, reports and data from
enabled sources to worker providers. Extra requests may cost more.

**Create Project** or **Save** enables delegation when the selected models
are available and permitted. Otherwise, the Plan Model can still work alone.
Select [How orchestration works](https://getfritz.app/architecture/#orchestration)
to learn how Fritz divides tasks among models.

Turning orchestration off stops planning with the built-in skill and disables
delegation. Fritz keeps the role selections and privacy settings for when you
turn it back on. The chat decision tool is independent.

Review the built-in **Instructions** in **Advanced**. The skill grants no access
to sources and works independently of **Context → Skills**. If you previously imported a
skill named `orchestration`, Fritz keeps it. Remove that copy before enabling
the built-in skill.

With [Calendar and Reminders](connected-apps.md) enabled, try
“/orchestration Check tomorrow’s calendar and reminders separately. Compare
the results for conflicts and give me one plan with links to the events.”

The chat model can request one plan of up to four read-only tasks. It can
ask a worker to compare earlier reports and should flag missing evidence
when a check fails. Expand activity to see which skills and workers ran.
For a plan without delegation, ask “/orchestration Show me how you would
split this task. Don’t run any workers.”

### Import a skill

Save a UTF-8 file named `SKILL.md`. For example, put this in
`skills/meeting-prep/SKILL.md`.

```markdown
---
name: meeting-prep
description: Prepare questions for a meeting from an agenda or notes.
---
Summarize the goal in one sentence. List open decisions and three questions
to ask. Identify missing context and avoid guessing who owns each decision.
```

Choose **Import Skills…** and select the file, its folder, or a collection
such as `skills` with one folder per skill. Fritz checks the selected folder
first, then its immediate visible subfolders if it has no `SKILL.md`.
Review the imported copies before turning them on. To update one, remove
its saved copy and import again. Removing a copy leaves the source file
and previous conversations intact.

- Context holds up to 32 skills in addition to the orchestration skill. Each file can be up to 32 KiB.
- Use a unique name of 1–64 lowercase ASCII letters or digits with optional
  single hyphens between words. Include a description up to 1 KiB and a
  nonempty Markdown body. Use simple single-line header values or indented
  description lines after `description: >-`. Fritz reads only these two fields.
- Import only trusted instructions. Keep secrets out of both the header and
  body. A skill grants no access to folders or apps. Scripts, companion files,
  and external runtimes are outside the skill format Fritz supports. Skills can
  request workers only when the project allows delegation through Orchestration.

## Worker agents

To delegate tasks, turn on **Enable Orchestration**, review **Models** and
save the project. If a selected worker model becomes unavailable, ordinary
chat remains available. Review the roles and save again after setup.

With a chat model that supports tools, try asking
“Use one worker to check tomorrow’s calendar and another to review my reminders.
Give me one plan for the day.” [Connect those sources](connected-apps.md) first.

The chat model decides when to delegate. It can plan up to four tasks for a
message and give each worker a separate assignment. Two independent requests
can run at once when the planner and workers are all remote. With a local
planner or worker, tasks run one at a time. Workers can use the results of earlier tasks, and Fritz skips a task if
one of its dependencies fails. The original chat combines the findings.

- The Plan Model follows the chat selection and can also perform complex
  tasks as an isolated worker. Switching chats leaves the approved
  Worker, Fast and Decision models unchanged.
- **Muse Glimmer**, **Qwen4**, **Local** and **Local with Routing** use the
  same local model for Plan and Worker. **Remote Plan + Local Workers** sends the conversation and
  reports to a remote planner. Its workers and any routing stay on this Mac.
  The remote planner also writes the answer. In a local chat, remote workers
  or automatic routing require **Advanced → Include Local Chats**.
- Workers can use supported sources available to chat by default. Projects
  with existing local-only restrictions keep them until you choose **Advanced →
  Remove Local-Only Restrictions** and save. Protected tasks require a Fritz local chat and
  matching default worker, plus a local router if routing is enabled. Reports
  passed through other workers retain the restriction. Web workers cannot
  receive them. This applies to declared worker sources and dependencies only.
  Ordinary chat tools, text you supply, and later messages have separate access
  controls. Use a local chat and review enabled tools before sharing private data.
- Additional calls can
  increase cost and response time. A remote provider receives assignments,
  dependency reports and results from tools used by workers.
- A worker gets one enabled read-only source or none. Available sources include
  web search, selected calendars, reminders, Mail, previous chats and the
  attached folder. Workers receive no automatic copy of the conversation or
  memories. The chat model can include relevant details in an assignment.
- Workers cannot write files, run commands, send messages, delegate again or
  approve actions. The usual approvals still apply in the main chat.

### Monitor a plan

When Fritz accepts a worker plan, a live diagram appears in the reply. It
shows **Plan**, **Route** when automatic routing is on, each task and
**Answer**. The header names what is running and the elapsed time.

- **Flow** connects each task to the tasks it needs. In a narrow window it
  becomes a list.
- **Lanes** shows when each step ran and for how long, with reads marked
  inside. A line enters each bar from the step that let it start.
- Collapse the monitor to one line with a dot per step.

Fritz remembers your choice of Flow or Lanes. Hover over a step for its model,
role, the reason it was chosen, reads, tokens and cost. Click to keep the
details open and to see activity. With the keyboard, use the arrow keys to move
between steps and Space to open details. Right-click the monitor and choose
**Copy Timeline** for a text record of every event. On a reopened run, expand it
first.

A worker assigned a source must read it successfully. Fritz can make one
corrective attempt per plan for a missing read within the original limits.
**Partial** means some reads failed. **Insufficient evidence** means none
succeeded. These checks establish that a read succeeded, without verifying
the interpretation of the result. A task whose dependencies did not complete is
**Not started**, and so is every task when routing fails.
**Stop** in the composer cancels the chat and all its workers. Changes to
worker settings apply to the next message.

The monitor stays as you left it when the answer finishes. After you reopen the
chat it starts collapsed; expand it to review the run. It records status and
model information. Assignments, read contents and worker reports stay out of
the activity log. Earlier replies can show steps without times.

## Attachments

Use the composer’s paperclip button to attach up to eight files. You can send files with a
message or on their own. Remove a file with its × button before sending.

Fritz uses selectable text from PDFs and recognizes text in scanned pages on
your Mac. It also reads UTF-8 and UTF-16 text files, including source code.
Photos are resized for models that accept image input. Built-in Fritz chat
models accept text. If you try to send photos to a text-only model, Fritz keeps
the draft. Removing all photos or selecting a compatible model clears the
warning.

Fritz saves attachments with the draft and conversation. Sending with a remote
model shares extracted text and processed photos with the provider.

## Personal memory

Saved memories stay available even after Fritz summarizes older messages.

- **Save** a fact with **Remember…** on a message, or type
  `Remember that I prefer tea` or `/remember I prefer tea`. Review it before saving.
- **Manage** memories with **Context → Memories → Manage Memories**, `/memories`, or
  **Settings → Memory**. Type a memory above the list and press Return or choose
  **Add**. Double-click a memory to edit it in the same field, then choose
  **Save** or **Cancel**. Each entry’s menu also offers **Edit** and **Delete**.
- **Remove** an entry with `/forget tea`. Confirm a single match or choose among several.

Fritz can store up to 24 memories, with a limit of 1 KB each and 4 KB total.
Hover over the memory count to see the exact byte count.

These commands open local controls without sending the command to the model.
FritzClaw stores memories on your Mac. By default, the app includes the
current entries in each chat turn sent to the selected model, including
remote providers. Turn off **Memories** in Context to omit the saved list.
Automatic saving is a separate preference. Edits and deletions change the list
for subsequent turns. Earlier messages, summaries and search results can
still contain the same information.

### Automatic memories

Turn on **Settings → Memory → Automatically Save Memories**. This is off by
default. After a successful chat reply, Fritz can save one
sentence from your latest message as a lasting fact or preference. It never
scans past chats for memories.

Fritz skips the entire message for automatic saving when it recognizes English
phrases such as “don’t remember this,” “do not save this to memory,” or “off
the record.” This check happens before sending candidates to the decision
model. It can miss other wording. The message still goes to the chat model
and remains in the transcript. For a reliable opt-out, leave **Automatically
Save Memories** off. Use `/forget` to remove a fact you already saved.

Fritz uses the [decision model](decision-models.md) selected in **Settings → Tools**
even when **Enable Decision Tool** is off. The picker is available whenever
automatic memories or the Decision Tool is enabled.
The decision model receives short excerpts of your message and the current
saved memories so it can skip similar or conflicting facts. **Automatic** can
choose a remote decision provider even when you chat locally. Select an
installed local decision model to keep this step on your Mac. Attachment
contents, assistant replies and tool results stay out of this judgment.

Review entries marked **Automatic** in Memories. Double-click to edit one or
use its menu to delete it. Saving an edit removes the Automatic label. Turning
the setting off stops generation and keeps existing entries. Fritz filters
repeated text directly, but the model can miss paraphrases or misjudge which
facts are useful. An unavailable model or failed judgment leaves the chat
reply intact and shows an error in Memories.

## Context and browsing

Click **Context** (the brain) between **Previous Chats** and **Browser**.
The resizable Chat Context window follows the selected chat. Pick a section
in its sidebar. **Overview** shows the full system prompt and estimates the
next input before provider formatting or further compaction. The estimate
includes the system prompt, tools and history. It excludes the draft and its
attachments. The last turn’s usage appears separately.

### Shared prompts and tools

Choose **Save** in an editor to apply the prompt to future messages across
chats. **Cancel** discards that edit. **Restore Default** followed
by **Save** resets just that section.

- **System Instructions** includes the introduction used after tool rules.
  **Compaction** controls automatic summaries and their instructions.
  **Memories** and **OpenUI** each have their own instructions and switch.
- **Tool Definitions** lets you enable groups, edit active tool descriptions
  and inspect their argument schemas. Asking questions, searching chat
  history and web research start enabled. Browser tools need a live tab mention.
  Calendar, connected apps and channels follow their connection settings.
  If you disabled a group in an earlier version, choose **Enable** for that
  group here to resume using it. The decision tool requires separate setup.
- The other **Tools** pages contain the instructions for each capability.
  Desktop Tools covers questions, chat search, web research and connected
  apps. Web Search and Calendar expand `{date}` when sending. Filesystem
  expands `{folder}`, `{access}` and `{maxTurns}` for the attached folder.
  Editing instructions or descriptions cannot enable tools or grant access.

### This chat

- **Filesystem** shows the [project directory](folder-actions.md) with read
  and write access. Choosing a different folder temporarily gives chat
  read-only access to that folder for this visit. Both
  **System Instructions** and **Filesystem** show the folder’s root
  [`AGENTS.md`](folder-actions.md#folder-instructions). Expand **Folder Instructions**
  to read it. You can edit the copy sent to the model or clear it to omit it
  for this chat. The file stays unchanged. Removing or replacing the folder
  clears this edit.
- Both panes show each nested `AGENTS.md` separately after a successful file
  read, labeled by its path relative to the attached folder. **Last Read** shows
  the latest excerpt returned to chat, which can be part of a file. Worker reads
  show the path only. **Open** opens the on-disk file in your default Markdown
  app, including for the root file. Editing the file leaves earlier tool results
  unchanged. The list resets when you clear or switch chats or change folders.
- In **Conversation**, edit earlier messages, tool arguments and results.
  Edit an existing summary under **Compaction**. These changes affect the
  context sent while the chat is open. **Restore Original History** clears
  them. Switching chats clears temporary changes and restores the next chat’s project folder. Fritz
  keeps the original transcript. New replies can reflect the edited context.
- **Draft** edits the same message as the composer. You can remove attachments
  or edit the text extracted from a file or PDF. Only the draft copy changes.
  The expanded preview includes references and attachments.

Switching models can change which summary applies. In **Settings → Harness**,
chat uses the selected model’s limits by default. Automatic compaction asks
the selected model to retain decisions, corrections, exact details and open
questions while keeping recent turns intact. If older messages are too large
to summarize or the request fails, Fritz uses excerpts from the beginning and
recent exchanges in that history. Either method can lose details. The original
messages remain in the chat. You can set a context budget, reserve room for the
reply and choose how much recent history to keep.
See [local context and memory](local-models.md#context-and-memory) for how Fritz
sizes the window on your Mac.

Open **Settings → Tools** to see available tools. A web search opens a preview
above the composer. Click it to follow the search in a window. You can also type
`@` to [share an open tab](browser.md#share-a-tab-with-chat) with the model.
See [connected apps](connected-apps.md) for calendars, reminders and messaging.

## Interactive responses

OpenUI is enabled by default unless you previously turned it off. Ask for a chart,
comparison table, or simple form. Use **Settings → OpenUI → Prompt to Include**
to edit the instructions Fritz sends with new chat turns, or restore the built-in prompt.
The selected model can generate [OpenUI Lang](https://www.openui.com/docs/openui-lang)
alongside Markdown. Fritz uses [Swift OpenUI](https://github.com/rel-me/swift-openui)
to render cards, metrics, tables, charts, disclosures, buttons, and forms as
native controls. On macOS 26 and later, generated buttons use Liquid Glass. Saved
responses render as interactive controls whenever OpenUI is enabled. With OpenUI
off, Fritz shows the original Markdown and OpenUI source. **Copy response**
copies the full saved source, including text beyond the transcript preview.

A follow-up button or form submission adds text to the current chat draft. You
can edit it before you send. Form field edits are kept while the form is on
screen. Generated links open only when clicked. Fritz supports the component
and action signatures listed in the [Swift OpenUI component prompt](https://github.com/rel-me/swift-openui/blob/0.1.0/Sources/OpenUI/OpenUILibrary.swift).
