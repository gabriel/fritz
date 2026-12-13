# Fritz

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="design/branding/FritzLogoDark.svg">
  <img src="design/branding/FritzLogo.svg" alt="Fritz" width="360">
</picture>

A native macOS personal assistant with persistent conversations and a choice of local or remote models. Fritz keeps chat at the center of the window. Fritz includes chat, model management, and a basic browser; [the personal assistant plan](docs/personal-assistant-plan.md) sets out how Fritz will add personal context, useful actions, and opt-in follow-through.


In **Settings → Harness**, chat context uses the selected model's limits by
default. For local chat, Automatic sizes the window at startup using both Metal’s
allocation budget and estimated available system memory. It reserves at least
4 GiB or a quarter of Metal’s recommended working set, whichever is larger,
and keeps at least 1 GiB of estimated system memory available.
Inkling 2 Mini starts at up to 16,384 tokens in Automatic
mode. Fritz continues local chat through warning-level memory pressure and
swap growth. It stops local chat if macOS reports critical pressure. In **Local Models**, open
**Set Up Model** for an installed chat model and enable **8-bit Chat KV Cache** to use an 8-bit
attention cache on its next chat startup. The catalog's **Context** column shows the
selected cache mode and highlights models where 8-bit can help on this Mac.
Automatic compaction summarizes older
turns as the conversation fills the context window and keeps recent turns available
to the model. You can
set a context budget, reserve space for the reply, and choose how much recent
history compaction should keep. In Local Models, **Context** shows the
Automatic target and the model maximum, such as `16k/1M` for Inkling 2 Mini.

**Local Models** includes the Ollama Local library and its capability tags,
including Vision, Tools, and Thinking. Double-click an Ollama Library listing
to see its description, capabilities, and a link to its source page. Choose
**Install in Ollama** to download the displayed variant to Ollama on this Mac.
The details show when that variant is already installed. To use an Ollama-hosted
chat model, connect Ollama in **Remote Models**. The **Local** filter includes
compatible, checksum-pinned Ollama GGUF downloads for native text chat.

In **Local Models**, choose **Import from Hugging Face**, paste a public model
repository URL or `owner/model`, and choose a single-file GGUF chat model.
Fritz downloads it to Model Storage, verifies the publisher's checksum, and
adds it to Local Models and the chat picker. Closing the sheet leaves the
download running. Reopen it to check progress or stop the download.
After an Automatic chat starts, Fritz shows the last context that fit on this
Mac with that model's selected KV cache setting.

Use **View → Show Status Bar** or **Hide Status Bar** to control the display of
memory and local model status at the bottom of the main window. The bar is
visible by default. It shows **Free** system memory, estimated **Model** memory
for local model weights and KV caches, and **Total** physical memory in GiB.
Model reads zero when no local model is active. **Context** shows tokens used
out of the selected chat's context window. Hover for the full counts. An ≈ marks
an estimate.
Click a model in the status bar to open **Model Status**. The dialog shows live
startup progress, KV cache usage, and Local API process details. Use **Stop** to
cancel startup or stop the model and its active chats. **Open in Finder**
reveals the installed file.

The chat model picker lists local models already on disk under **Installed**.
Select one to use it in the current chat.

Send loads the selected local model before submitting your message. You can
also use the play button beside the model picker to load it ahead of time.
The loaded model stays available across chats and projects, even if you change
a chat’s model selection. Chat and the Local API can share that loaded model.
Starting a different local model asks you to confirm the switch.
New Chat selects the running local chat model when one is available.
Stopping a response keeps the model loaded. Stopping the model itself during
startup releases it and keeps your draft.

If a response fails after the turn starts, Fritz saves the partial reply and
shows the reason with it when you reopen the chat.

## Interactive chat responses on Mac

OpenUI is off by default. Turn on **Enable OpenUI** under **Settings → OpenUI**
to ask Fritz for a chart, comparison table, or simple form. Use **Prompt to Include**
to edit the instructions Fritz sends with new chat turns, or restore the built-in prompt.
The selected model can generate [OpenUI Lang](https://www.openui.com/docs/openui-lang)
alongside Markdown. Fritz uses [Swift OpenUI](https://github.com/gabriel/swift-openui)
to render cards, metrics, tables, charts, disclosures, buttons, and forms as
native controls. On macOS 26 and later, generated buttons use Liquid Glass. Saved
responses render as interactive controls whenever OpenUI is enabled. With OpenUI
off, Fritz shows the original Markdown and OpenUI source. **Copy response**
copies the full saved source, including text beyond the transcript preview.

A follow-up button or form submission adds text to the current chat draft. You
can edit it before you send. Form field edits are kept while the form is on
screen. Generated links open only when clicked. Fritz supports the component
and action signatures listed in the [Swift OpenUI component prompt](https://github.com/gabriel/swift-openui/blob/0.1.0/Sources/OpenUI/OpenUILibrary.swift).

## Install

Open the release DMG and drag Fritz onto the Applications shortcut. Eject the
disk image, then open Fritz from Applications.

If Fritz reports a newer state database schema, reopen the profile with the Fritz
build that last used it or a later compatible build. Keep the database files to
preserve your saved state. For local development, `mise dev-open` uses a Debug
profile specific to the checkout. When testing a local Release build, set
`FRITZ_DATA_DIR` to an isolated directory to protect your regular profile from
schema upgrades.

## Fritz for iPhone

The iPhone beta runs on iOS 18 or later. It supports OpenAI, OpenRouter, and
OpenAI-compatible HTTPS providers, with streamed chat, saved conversations and
drafts, and per-chat model selection. Chats and provider settings are stored
separately on each device. The Mac edition also includes local model downloads,
folder actions, decision models, and a browser.

In **Providers**, select a provider, enter its API key, and tap **Save**.
OpenAI-compatible connections also need an endpoint URL. From a chat, open the
model picker to load the provider’s catalog or enter a model ID. Fritz stores keys
in the iPhone Keychain and sends the conversation to the chosen provider when
you send a message.

See the [iPhone privacy policy](docs/ios-privacy.md) and
[iPhone build and TestFlight guide](docs/agents/ios-release.md).

### Use local Mac models on iPhone

1. On the Mac, download a chat model in **Local Models**. Open **Settings →
   Service → Remote Model Access**, click **Share Local Models**, and copy the
   access key.
2. Connect the Mac and iPhone to the same private VPN. With Tailscale connected
   on both devices, run `tailscale serve http://127.0.0.1:11436` on the Mac.
   Keep that terminal open and use the HTTPS URL it prints. Enable HTTPS for
   the tailnet if prompted. [Tailscale Serve setup](https://tailscale.com/docs/features/tailscale-serve)
3. In Fritz on iPhone, add a **Fritz on a Mac** provider. Enter the HTTPS tunnel
   URL and access key, then tap **Save**. Start a chat, select the connection in the
   model picker, and use **Load Models** to choose from the Mac’s installed models.

Fritz streams the response from the Mac while the Mac app is running. The
listener handles model discovery and text chat. Keep the VPN's access limited to
your intended devices. Fritz stores the access key on iPhone in Keychain.
**Stop Sharing** or quitting Fritz closes the listener and revokes the key.
When you finish, also stop the tunnel. If you start sharing again, replace
the access key in the iPhone provider.

## Get started on Mac

1. Create a conversation with **New Chat** or ⌘N. Click **Choose Model…** in the
   composer to select a model for that chat. **Local** and **Remote**
   filters come first; search and provider filters also include models that have
   not been configured yet.
2. Choose a model. A ready model is selected immediately. Otherwise its setup
   dialog opens: local models show the download size, memory recommendation,
   and destination before downloading; remote models request provider setup
   when needed. Fritz stores credentials in macOS Keychain. Successful setup
   selects that model in the conversation; cancellation preserves the draft.
3. Use **File → New Local Model** or **File → New Remote Model**, the toolbar's
   CPU (local) and cloud (remote) buttons, or the **Models** menu to open the
   separate lists. Local Models shows Fritz-managed models and Ollama Library
   listings without a matching Fritz variant in a single list. Search by model
   or family name. Choose **Ollama** for Library listings and builds sourced
   from Ollama. Choose **Local** for all Fritz-managed models, including builds
   sourced from Ollama. Use the model type
   buttons to show LLMs, decision models, embeddings, speech models, or OCR
   models. Select an active filter button again to clear it.
   **Use Model** in a local setup sheet selects the model in the open
   conversation’s composer. Configure API services such as Ollama in Remote
   Models, including when hosted on this Mac.
   Remote Models shows providers with a comma-separated model summary, recent
   selections first. Select a provider and choose **Show Models** to see
   individual release dates. In Remote Models, use **Sort Models** to order
   providers by their first model release in either direction. Local Models
   starts with the **Local** source filter selected and sorts by release date,
   newest first. Click any column header to sort and click again to reverse the
   order. Local Models remembers its sort and filters across app restarts.
   Rows with unavailable values appear last. For download size ranges, sorting
   uses the lower end of the range. Use **Runnable** to show models that meet
   this Mac’s recommended RAM and Metal requirements. Control-click the Local
   Models table and choose **Filter Models** to filter by download status,
   **Runnable on This Mac**, **Abliterated**, or Ollama capability. In Remote
   Models, filter by model type or use **Show Ollama** to toggle the Ollama provider. Choose
   **Clear** in either filter menu to reset active filters. **Download** shows file size.
   **Est. RAM / Needed** shows approximate weight memory and recommended system
   RAM. Actual memory also depends on the context and cache settings.
   **New Remote Model…** also supports custom endpoints and model
   IDs. Catalog presence alone does not establish account access or readiness.

Model management is outside Settings. Conversations retain their own
transcripts, drafts, selected models, and model settings across launches.
If you stop a reply while it is streaming, the conversation keeps the text
received so far.

Turn on **Show Fritz in Menu Bar** in **Settings → General** to show the Fritz raven
in the macOS menu bar. Click the raven to open Fritz, start a new chat, or
jump to the browser, model windows, and Settings while Fritz is running.

Chat supports OpenAI, Anthropic, Google Gemini, OpenRouter, Ollama, and
OpenAI-compatible services. Native local models run through llama.cpp with
Metal acceleration, without an Ollama installation or API key. Each chat turn
uses [FritzClaw](docs/fritzclaw.md) inside a bundled `fritz-harness` process.
Decision models provide separately invoked typed judgments. Open either catalog
from **Settings → Decision** to see decision models. For local text judgments,
download **PPLX Decider Flash v1.2 (Q8_0)** in **Local Models**.

The local download catalog includes Dolphin 3.0 (Llama 3.2 3B and Llama 3.1
8B), Hermes 3 Llama 3.1 8B, and Mistral Nemo 12B Instruct alongside Qwen and
the other bundled choices. The picker shows download sizes and recommended
memory. Model licenses are available
under **Settings → General → Licenses**. Downloads continue while Fritz is open
after you close the download sheet. Local Models shows progress, and reopening
the sheet shows transfer speed and estimated time remaining. Use **Stop Download**
in the sheet or the model’s context menu. Restart an interrupted download in the
same storage folder to resume it.

The **Abliterated** filter shows Huihui Qwen3 4B Instruct 2507 and Nueva Tech Qwen3
8B v2, two variants modified to reduce refusals. The same filter is available
in the [web catalog](https://fritz.rel.me/catalog).

**Settings → General → Model storage** selects the app-wide folder for future
native model downloads (initially `~/Models`). Download setup shows the current destination and a **Change…** button that
opens this preference. The folder picker is available only in Settings. If the previous folder contains downloaded models,
choose **Move Models**, **Keep Existing**, or **Cancel**. Keep Existing preserves
those models at their saved locations. Move Models copies and verifies only
Fritz-managed catalog files, then updates their locations and removes the originals;
unrelated files and models in other folders stay in place. Stop affected local
models and finish downloads before moving storage. A cancelled or interrupted copy
keeps the previous setting and originals; retrying reuses verified completed copies.
If original-file cleanup fails after publication, Fritz reports that copies remain.
The installed-model editor shows the actual file under **Installed at**, with actions to copy its path or show it in Finder.

For fewer refusals, [Dolphin's publisher](https://huggingface.co/dphn/Dolphin3.0-Llama3.1-8B)
describes its models as steerable, with alignment controlled by your system
prompt. [Hermes 3](https://huggingface.co/NousResearch/Hermes-3-Llama-3.1-8B)
is another instruction-following and roleplay option. These are publisher
descriptions, not a Fritz evaluation of refusal rates or model quality;
responses still depend on the model and prompt. The 3B Dolphin download is
about 2.02 GB with 8 GB RAM recommended; both 8B downloads are about 4.92 GB
with 16 GB recommended. Nemo is about 7.48 GB with 24 GB recommended.

Fritz lists projects and standalone chats in the sidebar. Attaching a
folder lets models with native tool support read and change files and run local
processes. **These actions run with your macOS user permissions; the folder is
not an OS sandbox.** Attach only folders you trust. This workflow is planned to
move toward narrower, permission-based personal sources. **Settings → Tools** lists the available tools. In **Settings → Decision**, choose
a model for chat’s decision tool or leave it on **Automatic**. Download decision
models in **Local Models** or add a connection in **Remote Models**. See [folder access and limits](docs/folder-actions.md).

## GitHub on Mac

Open **Settings → GitHub**, connect a GitHub.com personal access token, and select
one or more organizations or individual repositories. An organization selection
includes all repositories Fritz discovers for that organization. You can also
select personal repositories and repositories you collaborate on. Use
**Reload Repositories** after changing token access or organization membership.

Use a fine-grained token for a single resource owner, with access to the
repositories you want Fritz to see. Give it read access to **Pull requests**,
**Checks** and **Commit statuses**. For private access across several
owners with one token, use a classic token with `repo` and `read:org` if the
organizations allow it, and authorize SSO where required. Fritz stores the
token in its macOS Keychain. [GitHub token setup](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens)

Select **GitHub · your login** in the sidebar to find open pull requests and filter by repository,
authorship, assignment, review request, or failed checks. Fritz syncs while
the app is running, about every five minutes. Direct assignments and direct
review requests become Inbox items. Failed checks also create Inbox items for
PRs you authored or are assigned to. Marking an item as read preserves that
choice across syncs. A new assignment or failure can bring the PR back.

Select a PR to see its author, checks and review status. Use **Open on GitHub**
for the full discussion, logs and repository actions. To ask Fritz about a PR,
click the message icon, type a request and choose **Open in Chat**. Choosing
a project with the PR checked out adds the description, failed checks and
unresolved review excerpts to the editable draft. Fritz verifies the Git
origin and head commit before using that checkout.

## Linear on Mac

Open Settings → Integrations → Linear and choose **Connect Linear**. Sign in as the person whose Inbox you want to see. The bundled registration is private to the rel-me test workspace. Workspace administrators can register their own OAuth application with the redirect URI `fritz://linear/oauth/callback` and enter its public client ID in Linear settings. Fritz starts with read access and keeps rotating credentials in its Keychain namespace. To create issues, edit their title or description, and post comments, choose **Enable Writing** in Linear settings and approve the additional issue and comment scopes. Ask Fritz in Chat to create an issue in a team by key, update an issue by identifier, or post a comment. Review the exact issue or team and the proposed changes in Chat or Inbox before approving each write.

The Linear sidebar destination opens Issues, Projects, and Teams. Search and filter issues, select a row to see its summary, and use the message icon to ask Fritz about the record. Open linked issues and projects in Linear for full details. The shared Inbox includes the signed-in user’s grouped notifications. Read and snooze actions in Fritz are local. A new comment in the same notification group clears a local read while keeping an active snooze. The badge and last sync time reflect the last complete snapshot. Fritz checks Linear notifications about every five minutes while running. You can also choose **Refresh Linear** in Inbox.

Disconnect in Linear settings to remove the workspace’s cached data and credentials. Fritz attempts to revoke the authorization with Linear and reports if revocation could not be confirmed.

## Messages and workflows on Mac

In Inbox, GitHub or Linear, hover over a row or select it to reveal **Message Fritz**.
Type your request and choose **Open in Chat** to review the draft with the item
attached as context. You can choose the model and edit the message before sending.

To run a request automatically, choose a trigger under **Start** and select
**Create Workflow**. Fritz uses the default model from **Inbox → New Request**
and the folder access you select. Each workflow runs once in a separate chat.

- For a PR, choose **When checks fail** and select a project checked out at the
  PR head. For example, ask Fritz to fix the failing tests and run them locally.
  Choose folder access that allows the requested edits and commands. If the PR
  is already failing, the workflow watches for a failure on a new commit.
  Fritz rechecks the PR, CI status, origin and local commit before starting.
- For a Linear issue or project, choose **On the next Linear notification**.
  Fritz uses a new notification or grouped reply delivered to your Linear Inbox.

Fritz checks the connected accounts while the app is running. Changes that
come and go between syncs can be missed. You can stop a workflow or resume
a paused one in Inbox. Open the started chat from History to follow its progress.

## Inbox on Mac

To get an alert about a live page, open it in Fritz and choose **Inbox → New Request**.
Describe the condition (for example, “Notify me when pickup is available”), choose the
page under **Check a tab**, select a model and interval, and click **Start Checking**.
While Fritz is running, the model reads that tab’s current main document on each check.
The page updates as it normally would in the browser. Checks do not reload it.
The selected model receives the page observation and a short summary from the previous check.
Fritz saves the first match in Inbox and posts a macOS notification if allowed.
Use **Stop Checking** to end a request. An unavailable tab, missing WebKit Accessibility
permission, or model error pauses the check and shows the reason in Inbox.

Open **Inbox** above Projects to see Fritz requests, GitHub alerts and Linear
notifications together, newest first. Select a row to expand its summary and local actions in place. Use **All Sources** to filter any tab by source. PR title updates
keep the existing alert’s read and snooze choices.

Hover over an Inbox row or select it and click the ladybug (**Debug Inbox Item**)
to inspect the full local record as selectable JSON. Fritz links known GitHub PRs
and Linear records using their IDs, PR links and issue keys such as `APP-42`.
The sheet includes locally available comments, checks, reviews and triage state.
Opening it makes no network request. Message Fritz includes a shorter summary
with related links.

Use the sidebar icon
in the window toolbar to hide or show the left sidebar. Use **New Request**
to submit a task using an available default chat model. Choose a project or leave
it under **No project**. **Start Request** sends the request in a new chat.
Check **Save for Later** and click **Save Request** to capture a task even before
setting up a model. The request appears under **Open**. Use the message icon to open the saved request as an editable draft. You can also use **Save to Inbox** on a chat
message to capture its full saved text with a link back to the source.

Fritz adds explicit questions and proposals to create reminders, open mail
drafts, and send messages. Review the details and respond in Inbox or Chat.
**Open in Chat** returns to the source conversation. If that chat is unavailable,
Fritz shows a dismissible toast in the main window. The sidebar count tracks
requests that need your attention, including those you haven’t opened yet.
Resolved requests appear in **History**. Snoozed requests return at the selected
time. If a turn ended before you could respond, **Review again in Chat**
prepares a draft for a new turn.

## Chat instructions

The built-in instructions are “You are Fritz, a helpful assistant.” Edit them
in **Settings → Harness → Default Chat Instructions**. To add guidance for one
project, open its sidebar context menu and choose **Project Instructions…**.
Each new chat keeps the instructions it started with. Folder tool rules and
the folder’s `AGENTS.md` also apply when a folder is attached and project access
is enabled. Choose access per chat in the composer. Set the default for chats
that follow Settings in **Settings → Permissions → Default Project Access**.
Fritz starts with Read Only.

## Chat attachments on Mac

Use the composer’s paperclip button to attach up to eight files. The picker
starts in the project folder when one is connected. You can send files with a
message or on their own. Remove a file with its × button before sending.

Fritz uses selectable text from PDFs and recognizes text in scanned pages on
your Mac. It also reads UTF-8 and UTF-16 text files, including source code.
Photos are resized for models that accept image input. Built-in Fritz chat
models accept text. If you try to send photos to a text-only model, Fritz keeps
the draft. Removing all photos or selecting a compatible model clears the
warning. Other files in the project can be attached as paths for
models that can use the project’s file and command tools.

Fritz saves attachments with the draft and conversation. Sending with a remote
model shares extracted text, processed photos, and selected project-relative
paths with the provider as part of the conversation context.

## Personal memory

Use the table in **Settings → Memory** to add, edit, or delete facts and preferences Fritz
can use across chats. FritzClaw stores these entries on your Mac. The app includes
the current entries in each chat turn sent to the selected model, including
remote providers. Edits and deletions apply to subsequent turns. Earlier
messages may still contain information discussed before the edit or deletion.

## Calendar on Mac

Use **Settings → Calendar** to select calendars that Fritz can read when
you ask about your schedule in a desktop chat. Replies can link to the events
they use. **Disconnect Calendar** disables
those links.
You can also revoke macOS permission in **System Settings → Privacy & Security
→ Calendars**. macOS requires full events permission for Calendar reads.
Fritz uses EventKit for read access only.

## WhatsApp on Mac

Open **Settings → WhatsApp**, choose **Connect WhatsApp**, and scan the QR code
from **WhatsApp → Settings → Linked Devices → Link a Device** on your phone.
Select a group and use **Send Test Notification** to verify delivery. Fritz stores
its linked-device credentials in macOS Keychain.

Enable **Remote control** to send `/fritz <message>` from the linked account in
that group while Fritz is open. Each message starts a separate chat with the
default API-based model configured in Fritz. The selected model receives the
message and its reply is visible to the group. Chat history, personal memory,
and app tools are unavailable over WhatsApp. Send `/fritz cancel` to stop
pending work, or turn off **Remote control** to revoke command access.

## Telegram on Mac

Create a dedicated Telegram bot with BotFather. In **Settings → Telegram**,
enter the bot token, then send the displayed pairing command in a private chat
with the bot. Fritz stores the connection in Keychain. Use **Send
Test Notification** to check delivery. Enable **Remote control** to use
`/fritz <message>` from that chat while Fritz is open. Use a dedicated bot
without a webhook or another app polling its updates.

## Connected apps and chat tools on Mac

In desktop chat, ask Fritz to send a message to the WhatsApp group or
Telegram chat selected in Settings. Review the destination and message in
the chat before sending. Integrated sends do not require remote control.

Use **Settings → Connected Apps** to enable Apple Contacts, Apple Reminders,
or Apple Mail. Fritz can find contact names and email addresses, read incomplete
reminders, and search the last 30 days of the Mail inbox by sender or subject.
Fritz asks before creating a reminder or opening an unsent draft in Mail.
Mail search requires macOS Automation permission. The selected model sees
results used in the current chat. WhatsApp and Telegram remote turns use the
default API-based model for standalone messages.

## Browser

Ask a tool-capable chat model to “help me find new indie music on the web” or
to look up museum hours. Fritz searches DuckDuckGo by default. Choose DuckDuckGo or Google
in **Settings → General → Web Search → Search Engine**. Each new chat turn uses
the selected engine in a temporary embedded WebKit session, even with the
browser sidebar closed. The selected engine receives the search terms. The selected model receives result titles and the
text and URLs of pages it reads. The session lasts one turn and uses its own
website data. Pages that require sign-in, interactive verification, or scripts
may be unreadable. To work with an already-open page, mention its tab.

Choose **Browser → Show Browser** (⌘2) to open the right sidebar for manual
browsing alongside chat. The toolbar’s right-sidebar button shows or hides it.
On opening, the browser takes half the workspace width excluding the left sidebar,
with a minimum width of 320 points. Drag its divider to resize it.
Enter an HTTP or HTTPS address, use tabs to keep pages open, and
navigate with Back, Forward, Reload, and Stop. The tab strip supports drag
reordering and a More tabs menu when space is limited. Right-click a tab for
close actions. Closing the last tab leaves a centered New Tab button
for opening another tab. Use Control-Tab and Control-Shift-Tab to cycle tabs, ⌘T for a new tab, ⇧⌘W to
close a tab, ⌘L to focus the address field, and ⌘R to reload. Tabs stay open when
the sidebar is hidden or the workspace window is closed. After restarting Fritz,
open the browser sidebar to recover the previous tabs in order with the previous
tab selected. Each page loads when you first select it. Website data persists
within the app's browser profile. Type `@` in the chat composer and select an open Fritz tab by title
or URL. Each selected tab appears as a capsule in the draft. Sending the message
gives a tool-capable model access to up to four referenced tabs for the current response. Fritz can inspect visible text and controls,
click a control, or fill a text field in the live page in either browser build.
In either edition, ask a question such as “Which delivery options are selected?”
The agent can read main-document text, control labels, and accessibility states
through the browser’s accessibility tree without executing a script on the page.
For the WebKit edition, allow the Fritz app you use in **System Settings → Privacy & Security → Accessibility**.
Closing a tab ends access. If it moves to a different site, mention it again.
The model receives the reference and any content it reads through a tool call,
including when you use a remote model.

Use **Browser → Import Cookies and Passwords…** to merge data from a local
Chrome, Chromium, Brave, or Edge profile into this Fritz build. Choose cookies,
saved passwords, or both. Import reads the source databases without changing
them; macOS may request permission to read the source browser’s Safe Storage
Keychain item. Matching cookies and website accounts are replaced. Expired and
partitioned cookies, blocked logins, and unsupported login types are skipped
and counted. Unsupported database/encryption formats fail explicitly. An
interrupted import reports how many records were written; retrying is safe.

Imported website passwords live in Fritz’s own Keychain service, separately
from provider credentials and browser cookie encryption. Choose **Browser →
Fill Password…** on a matching website, then choose an account. Filling targets
a visible password field in the main document, checks the exact scheme, host,
and port, and never submits the form. It does not fill cross-origin frames or
forms. If several password fields are visible, select the intended field first.
Website credentials and cookies stay in the browser. Each Debug or ad-hoc
rebuild has its own website-password Keychain service; signed Release builds
keep a stable service across updates. Source browser access is requested only
after choosing Import, with no background import or shared source storage.

## CLI

Install the bundled CLI from **Settings → General → Command Line**, then use
an existing provider connection:

```sh
fritz providers
fritz models
fritz chat "Help me plan a quiet weekend" --connection Fritz
```

For a checkout-local CLI, run `mise install-cli`. See the [CLI guide](docs/cli.md)
for provider setup, local models, stdin input, and folder actions.

## Build and run

Requires macOS 15+, full Xcode with Swift 6.3+, and [mise](https://mise.jdx.dev/getting-started.html).
`mise setup` installs the development tools pinned in `mise.toml`: Rust with
rustfmt and Clippy, Python, CMake, Node/npm, XcodeGen, GitHub CLI, and sccache.
It also installs the pinned llama.cpp source archive used by the macOS build.
Swift, SDKs, signing, and system utilities come from Xcode and macOS.

```sh
mise trust mise.toml  # first checkout setup
mise setup           # check tools and resolve committed dependencies
mise dev-open        # build and launch this checkout's Debug app
```

`CONFIGURATION=release mise build` stages an optimized app at `dist/Fritz.app`.
Builds bundle the Rust runtime and Markdown resources and are locally signed by
default. See [building Fritz](docs/agents/building.md) for toolchain setup,
Debug app naming, build caches, and Xcode project details.

The default app uses system WebKit. To build the Chromium edition from the same
source, run:

```sh
BROWSER_ENGINE=chromium mise dev-open
BROWSER_ENGINE=chromium CONFIGURATION=release mise build
```

Apple silicon Chromium builds use the [pinned rel-tools framework and corresponding source](https://github.com/rel-me/rel-tools/releases/tag/cef-158.0.7-macos-arm64.1).
Intel builds use the pinned upstream x86_64 CEF distribution. Both builds verify
the archive SHA-256 before compiling. To use an existing compatible
macOS CEF binary distribution, set `FRITZ_CEF_ROOT` to its extracted directory
when running the Chromium build. The bridge builds against the supplied headers
and the app bundles the matching framework. The build uses the distribution’s `CEFPreferenceDefaults.json` when present.
To override its request-context preferences, set `FRITZ_CEF_PREFERENCES` to a JSON object mapping
preference names to their typed defaults. Fritz bundles this file at build time. The optimized app stages
at `dist/Fritz Chromium.app`. Chromium has its own app identity, settings, and
website data. Debug app names use `FritzDebug{PR number}` and
`FritzCrDebug{PR number}`, with a checkout hash when a linked branch has
no PR. WebKit debug builds share a bundle ID and Apple Development signing identity
so macOS can recognize them across rebuilds. App data, provider credentials,
browser storage and app preferences stay separate per worktree. Set
`FRITZ_CODE_SIGN_IDENTITY` to your Apple Development certificate name if you
build with a different identity. Each Chromium Debug or ad-hoc rebuild receives its own encrypted browser
profile and Keychain namespace. A certificate-signed Release build uses a
stable Fritz Chromium namespace across updates. The [Fritz download page](https://fritz.rel.me/) offers a separate Apple silicon installer. Use that installer or rebuild from source to update Chromium. In-app automatic updates are available for the default WebKit edition.

Run the local checks with:

```sh
mise test
mise check
```

See [runtime verification](docs/agents/runtime-verification.md),
[UI verification](docs/agents/ui-verification.md), and
[AGENTS.md](AGENTS.md) for development guidance.

## Documentation

- [Using chat](docs/chat.md): projects, conversations, keyboard shortcuts, activity, and usage.
- [Providers](docs/providers.md): connections, discovery, model selection, and import/export.
- [Local models](docs/local-models.md): downloads, storage, hardware estimates, and the local API.
- [Model catalog](https://fritz.rel.me/catalog): local downloads, remote model metadata, and pricing.
- [Decision models](docs/decision-models.md): remote and experimental local judgment backends.
- [App updates](docs/updates.md): update channels and release behavior.
- [Architecture and storage](docs/architecture.md): harnesses, process ownership, and persistence.
- [Shared libraries](docs/libraries.md): Swift and Rust APIs for native hosts.
- [Private protocol](docs/protocol.md) and [decision harness](docs/decision-harness.md): integration contracts.
- [Releases](docs/agents/releases.md), [model evaluation](docs/agents/model-evaluation.md), and [development skills](docs/agents/skills.md).

## License

Fritz's app and shared libraries are licensed under **AGPL-3.0-only**. See
[LICENSE](LICENSE) and [CONTRIBUTING.md](CONTRIBUTING.md). Commercial use is
allowed under the license's source-sharing requirements. Third-party dependencies,
vendored material and model weights retain their respective licenses.
