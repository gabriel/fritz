# Fritz

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="design/branding/FritzLogoDark.svg">
  <img src="design/branding/FritzLogo.svg" alt="Fritz" width="360">
</picture>

Fritz is a native AI assistant for Mac. Keep chats together in one window,
choose what Fritz remembers, and switch between models on your Mac and remote providers.

**[Browse the model catalog](https://getfritz.app/catalog)** · [Download for Mac](https://getfritz.app/download) · [Fritz for iPhone](docs/iphone.md)

For a smaller app with the same chat and Local Models interface, see
[Hancho](https://hancho.app). It runs GGUF models inside the Mac app.
Both apps and websites use the same [shared model catalog](https://github.com/gabriel/model-catalog).
Fritz checks for signed catalog updates at launch, when you open Models and every
six hours while the main window is open. In **Local Models**, click **Refresh Catalog**
(⌘R) to check immediately. Compatible models, hardware results and
prices appear automatically. You choose which weights to download. Offline, Fritz
uses the latest verified catalog or the copy shipped with the app.

## Choose a model

Compare [local models](https://getfritz.app/catalog#local) by download size,
estimated RAM and context window, or check [remote models](https://getfritz.app/catalog#remote)
for provider pricing and limits. Filter by capabilities such as reasoning and
tool use. **Models → Local Models…** opens with the highest
[**Score**](docs/local-models.md#compare-models) first. The shared catalog supplies
the Artificial Analysis Intelligence Index for each base model. Individual
quantizations leave the score blank.
Sort by **Popularity**
for all-time Hugging Face downloads across each repository. Choose **Families**
to browse by family and major version. Click the filter icon on a family
to compare its versions. Hover over the base score for the source. Expand a
file for hardware measurements and download controls. Choose
**For This Mac** for compatible picks that passed three chat checks, or
**Runnable** to filter by your Mac’s memory and Metal support.

With **Context Budget** set to
**Automatic**, Fritz [fits the chat window](docs/local-models.md#context-and-memory)
to available memory, starting at up to 32,768 tokens. Leave **8-bit Chat KV Cache**
off for automatic cache selection. Long conversations can grow before compaction.

Open a local model or choose **Show Models** on a remote provider to read
descriptions, supported reasoning settings and defaults. In chat, open the
model picker to change **Thinking**. Switching models selects the new model’s
default. Reopening a thread keeps its supported selection. For example,
[Qwen4](https://huggingface.co/Qwen/Qwen4-35B-A3B) defaults to High.
[Swift Qwen4](https://huggingface.co/ukisai/Swift-Qwen4-35B-A3B) uses fewer
thinking tokens and Fritz fixes it at the publisher’s recommended Extra High.
Higher effort can take longer and consume more output tokens.

[Compare local test results](evals/results/2026-12-14-local-models.md) for
follow-up questions, time calculations, file actions and reminder intent.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/local-models-dark.png">
  <img src="docs/screenshots/local-models-light.png" alt="Local Models sorted by release date, with filters for capabilities and columns for download size, estimated RAM and context." width="1120">
</picture>

## Start a chat on Mac

1. On macOS 15 or later, open the downloaded DMG, drag Fritz to Applications,
   eject the disk image and open Fritz.
2. **Get Started** opens in the main window when you have no projects.
   Keep **First Project** or enter another name, choose whether to use a folder,
   then click **Continue**. New projects start with Orchestration enabled
   for planning and [task routing](docs/decision-models.md#worker-routing).
   Review the models before creating the project, or turn off **Enable
   Orchestration** to choose a **Default Model**.
   Remote providers receive the content you send them.
   Chat requires a project. If you cancel, choose **New Project** to resume setup.
3. Click the model name in the composer to change models. With Orchestration
   enabled, **Choose Models…** opens the Plan, Worker, Fast and Decision pickers.
   Click **Plan Model** to choose the chat model. With Orchestration off,
   **Choose Model…** opens the chat model list directly. Select **Local** to
   [download a model](docs/local-models.md) without an API key, or **Remote**
   to [connect a provider](docs/providers.md) such as OpenAI, Anthropic,
   Gemini, OpenRouter or Ollama. Fritz stores keys in macOS Keychain.
   If [Hancho](https://hancho.app) has a model loaded, select it directly in
   the [Fritz model picker](docs/providers.md#use-the-model-running-in-hancho).
   No API key or provider setup is needed.
4. Ask a question. Fritz saves the reply and your next draft. Open
   [**Context**](docs/chat.md#context-and-browsing) with the brain in the toolbar
   and choose a section in the sidebar to edit prompts, manage memories,
   [enable or import skills](docs/chat.md#skills) or configure tools. **Overview** shows
   the assembled prompt and token estimate. Click the memory percentage
   at the top right to open **Local Models** or **Remote Models**. In a project,
   choose **Orchestration** there to open **Project Settings**.
   In **Preset**, choose **OpenAI**, **Anthropic**, **Google** (Gemini) or
   **OpenRouter** for recommended models. Choose **Custom** to pick a provider
   and edit each role. To run everything on your Mac, choose **Muse Glimmer**,
   **Qwen4**, **Local** or **Local with Routing**. **Remote Plan + Local Workers**
   combines both. A remote planner receives your messages
   and worker reports and writes the final answer. Review the
   [preset requirements](docs/decision-models.md#worker-routing) and expand
   **Models** to edit Plan, Worker, Fast and Decision. Saving enables
   [read-only workers](docs/chat.md#worker-agents) when the required roles
   are available. Otherwise the Plan Model works alone.
   For OpenAI, **Astra / Sol / Luna** means GPT-6.3 Astra for Plan,
   GPT-6.2 Sol for Worker and GPT-6 Luna for both Fast and Decision.
   **Advanced** contains the [planning instructions](docs/chat.md#orchestration-skill)
   and routing for local chats. Enabled [integrations](docs/connected-apps.md)
   are available to chat automatically.
   [Monitor workers](docs/chat.md#monitor-a-plan) in the reply as they run or
   expand the reply’s work summary afterward.
   To let project chats consult a [decision model](docs/decision-models.md), turn on
   **Enable Decision Tool** in **Settings → Tools** and choose a model.
   You can enable [automatic memories](docs/chat.md#automatic-memories) separately in **Settings → Memory**.
   Turn off **Context → Memories** to leave the saved list out of chat requests.
5. Start a **New Chat** with ⌘N. Open [**Previous Chats**](docs/chat.md#previous-chats)
   to resume, archive or delete a conversation. You can also ask Fritz to look
   up a previous discussion in the same project. In long chats, a model with tool
   support can look up original messages even after Fritz summarizes them.
   Manage both lookups in **Context → Tool Definitions → Search Chat History**.
6. Choose [**New Project**](docs/chat.md#projects) (⇧⌘N) to add a project to the sidebar.
   In **Directory**, keep the suggested path, choose an existing folder or select **No Directory**.
   Fritz reuses the suggested folder if it exists. When you choose a folder,
   Fritz suggests its name unless you’ve entered your own. **Continue** checks
   the name and folder before model setup.
   Chat can read, create and edit files in the [project directory](docs/folder-actions.md)
   and move them to the Trash. Fritz includes its root
   [`AGENTS.md`](docs/folder-actions.md#folder-instructions) in the chat prompt. Review it in **Context → System Instructions**.
   Open **Project Settings** beside a project to update its default model,
   folder or Orchestration. The toolbar shows the selected project in the center
   and [**Tasks and Artifacts**](docs/chat.md#tasks-and-artifacts) beside **Model Status** on the right.
   Open [**Model Status**](docs/local-models.md#model-status) to check memory
   pressure and how much RAM is free or cached. **Details** explains
   pressure and shows where a loaded model uses memory. Select the model
   for the active cache mode, time to first visible text and output tokens
   per second.
   Find earlier conversations in **Previous Chats** in the toolbar. Choosing a
   chat or Plan model sets that project’s default for new chats. With
   Orchestration enabled, the composer shows short names such as **Astra / Sol / Luna**.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/chat-dark.png">
  <img src="docs/screenshots/chat-light.png" alt="Fritz compares basil, mint and thyme for a balcony garden. The follow-up draft asks about morning sun." width="600">
</picture>

## Using multiple Mac builds

Fritz and Fritz Beta share the default profile’s provider connections, saved
API keys and general settings. Certificate-signed Debug builds share a separate
development profile across trusted checkouts. Configure development providers
once there. Switching to this profile leaves the installed app’s credentials and
settings in place. No production keys are copied.

Each checkout and browser edition keeps its own projects, chats, memories,
browser state and active sessions. The default model folder remains `~/Models`.
Use `mise dev-open` for a [stable Debug app location](docs/agents/building.md#staged-apps)
across worktrees so macOS can remember permissions such as Accessibility.
macOS can ask for access on first use. See [debug signing](docs/agents/building.md#debug-signing)
for how to keep those approvals across rebuilds.

Choose the **Fritz-Beta-** installer from a [Beta release](https://github.com/gabriel/fritz/releases)
to run Fritz Beta alongside Fritz. [Update channels](docs/updates.md) in the regular
app continue to update that app in place.

## Guides

| Task | Guides |
| --- | --- |
| Customize chat | [Chat and shortcuts](docs/chat.md) · [Projects](docs/chat.md#projects) · [Memories](docs/chat.md#personal-memory) · [Attachments](docs/chat.md#attachments) · [Interactive responses](docs/chat.md#interactive-responses) |
| Manage models | [Local downloads and storage](docs/local-models.md) · [Hugging Face import](docs/local-models.md#import-from-hugging-face) · [Remote providers](docs/providers.md) · [Decision models](docs/decision-models.md) |
| Generate audio or translate text | [Speech, sound effects, translation and language detection in Remote Models](docs/providers.md#speech-and-language-tools) |
| Publish a static site | [Connect Cloudflare and publish from chat](docs/connected-apps.md#cloudflare) |
| Share a Mac window | [Computer Use](docs/chat.md#computer-use) beside the attachment button shares one window for one message. Each change requires approval. |
| Work with other apps | [Connected apps and messaging](docs/connected-apps.md) · [Slack](docs/connected-apps.md#slack) · [Calendar](docs/connected-apps.md#calendar) · [Apple Messages](docs/connected-apps.md#apple-messages) · [Gmail, Drive, Docs, Sheets and Slides](docs/connected-apps.md#google) · [Web search and browsing](docs/browser.md) |
| Use Fritz on iPhone | [iPhone setup and sharing Mac models](docs/iphone.md) · [Privacy](docs/ios-privacy.md) |
| Update Fritz | [Mac updates and release channels](docs/updates.md) |

## Command line

Install the bundled CLI from **Settings → General → Command Line**. With a
default provider configured, try a prompt from Terminal.

```sh
fritz providers
fritz models
fritz chat "Help me plan a quiet weekend"
```

The [CLI guide](docs/cli.md) covers provider setup, local models, stdin and folder access.

## How Fritz runs a request on Mac

The Mac app talks to its Rust agent over [private pipes](docs/protocol.md).
Each remote request gets a fresh harness process. Local chats can keep a
model loaded across requests while Fritz supplies each chat’s own history
and project context.

| Component | What Fritz does |
| --- | --- |
| [llama.cpp b13559](https://github.com/ggml-org/llama.cpp/releases/tag/b13559) · December 20, 2026 | [fritz-gguf](native/) runs GGUF models with CPU support and embedded Metal shaders. It [fits the context to available memory](docs/local-models.md) by adjusting batch size and, when needed, using an 8-bit key/value cache with Flash Attention. Matching prompt and reply tokens can reuse cached work. |
| [Rig 0.47.0](https://docs.rs/crate/rig-core/0.47.0) | Fritz uses `rig-core` for message types, `rig-agent` for the tool registry and `rig-memory` to budget tokens and choose where to compact history. |
| [FritzClaw](docs/fritzclaw.md) | Fritz adapts the ZeroClaw loop to preserve each provider’s native tool history. It checks the whole batch against this request’s allowed tools before running calls in order. The harness limits a request to 64 tool calls and 10 minutes. |
| [Orchestration](app/Sources/Fritz/Skills/orchestration/SKILL.md) | [Orca’s orchestration skill](https://github.com/stablyai/orca/blob/main/skills/orchestration/SKILL.md) inspired Fritz’s approach. The Plan Model can assign up to four read-only tasks with dependencies. Each worker has a separate history. The Plan Model reviews the reports and writes the answer. |
| [Computer Use](docs/chat.md#computer-use) | [Freefall 0.3.2](https://github.com/walidboulanouar/freefall/releases/tag/v0.3.2) supplies `FreefallCore` and `FreefallClient` for macOS Accessibility. You share one window for one message and approve each press or text replacement. |
| [Browser Use](docs/browser.md#share-a-tab-with-chat) | [page-observation 0.2.0](https://github.com/gabriel/page-observation/tree/v0.2.0) renders both native accessibility reads and separate interactive inspections. WebKit and Chromium share a fixed script that groups controls by record, checks the live target before acting and verifies field edits and toggle changes. |

## Development

[Build and run Fritz](docs/agents/building.md) with Xcode and mise.
Explore the shared native controls in the [Swift Component Catalog](https://github.com/gabriel/swift-component-catalog)
app. Fritz and Hancho use the same Swift package. A sibling checkout is optional.
`mise test` runs [CI on the Mac mini](docs/agents/runtime-verification.md#checks-and-staged-artifact)
for a clean, pushed branch. Use `mise test-local` for local testing.
See [CONTRIBUTING.md](CONTRIBUTING.md) and [AGENTS.md](AGENTS.md) for project conventions.

- [Architecture and storage](docs/architecture.md) · [FritzClaw](docs/fritzclaw.md) · [Shared libraries](docs/libraries.md)
- [Agent protocol](docs/protocol.md) · [Decision harness](docs/decision-harness.md) · [Model catalog maintenance](docs/agents/model-capabilities.md)
- [Runtime verification](docs/agents/runtime-verification.md) · [UI verification](docs/agents/ui-verification.md) · [Model evaluation](docs/agents/model-evaluation.md)
- [Releases](docs/agents/releases.md) · [TestFlight](docs/agents/ios-release.md) · [Development skills](docs/agents/skills.md)

## License

Fritz's app and shared libraries are licensed under **AGPL-3.0-only**. See
[LICENSE](LICENSE) and [CONTRIBUTING.md](CONTRIBUTING.md). Commercial use is
allowed under the license's source-sharing requirements. Third-party dependencies,
vendored material and model weights retain their respective licenses.
