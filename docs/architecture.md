# Architecture and storage

[Back to README](../README.md)

[Architecture review and proposed evolution](architecture-review.md)

[FritzClaw](fritzclaw.md) drives each chat turn inside the bundled `fritz-harness` process.
Fritz supplies provider adapters, local inference, chat history, and tool
policy. Folder tools resolve paths relative to the attached folder, with `.`
identifying its root. The process running a resident local model starts a
fresh FritzClaw turn with the selected chat's history and tools.

- `Sources/Fritz/`, `Sources/FritzModelsRuntime/`, `Sources/FritzState/` and `Sources/FritzUpdates/` contain the host Swift libraries.
- [Swift Component Catalog](https://github.com/gabriel/swift-component-catalog) provides the shared native UI and its data types.
- `app/`: `FritzApp` SwiftUI/AppKit executable with Textual for native Markdown rendering.
- `crates/fritz-state/`: independent Rust SQLite state library, also re-exported by `fritz::state`.
- `src/`: Rust provider adapters, catalog discovery, credential storage, registry, and CLI. The app supervises `fritz --agent` over private stdin/stdout pipes using request IDs and newline-delimited JSON.
- `src/bin/fritz-harness.rs`, `src/harness.rs`, `src/harness/`: the separate per-request harness, FritzClaw runtime, and provider-native action history. The service resolves credentials and passes them to the harness through private stdin. The harness opens no listener and reads no Keychain items.
- `src/bin/fritz-decision-harness.rs`, `src/decision.rs`, `src/decision_client.rs`: a separate typed-judgment runtime with OpenAI Decisions, Jev, and native Ollaya adapters. The host supplies remote credentials over a private pipe; local decisions need no key. OpenAI chat and Decisions can share one connection while retaining separate model choices.
- `src/tools.rs`: current folder actions, including listing, reading, creating, and changing files, plus noninteractive local processes. Stop cancels the harness request and terminates child process groups. Closing the app closes the private pipes; closing only the window keeps the app available in the Dock.
- `~/Library/Application Support/Fritz/Data/providers.sqlite`: non-secret provider records and the default connection, owned by Rust. Concurrent CLI/agent updates use SQLite transactions.
- `~/Library/Application Support/Fritz/Data/projects.sqlite`: project settings, chat selection, drafts, model selections, transcript entries, message chunks and tool activity. A Swift actor serializes writes and pages through the transcript. An incremental transcript checkpoint and a bounded recent suffix supply model context.
- `~/Library/Application Support/Fritz/Data/workspace.sqlite`: appearance, update channel, settings page, model recents and the explicit default model choice per project. Earlier projects and transcripts in this database remain untouched.
- SQLite connections use WAL, foreign keys, bounded lock waits, private file permissions, schema validation and atomic versioned migrations. The chat store uses durable commits and keeps data-wide integrity scans out of its startup path. A corrupt or newer database produces an error; it is never silently reset.
- Legacy JSON files and old application preferences are ignored. There is no import or backwards compatibility. Existing files are left on disk but are no longer read or written.
- Provider secrets remain in Fritz’s Keychain namespace; they are never stored in SQLite. Chat and decision model files share the [model storage locations](local-models.md#storage-and-runtime).
- `FRITZ_DATA_DIR` overrides databases and the default regular-app/CLI model root (`FRITZ_DATA_DIR/Models`). Debug apps use the shared system model root. Set `FRITZ_MODELS_DIR` to override model storage independently, including isolated Debug app tests. Neither override changes the Keychain namespace or macOS/Sparkle-managed preferences.
- Interrupted prose is omitted from future context unless it has tool records; the next turn then receives the activity and an interruption notice so it can inspect current state before retrying.

The native app owns the manual Browser panel and tab state. The default build
hosts system WebKit. The opt-in Chromium build packages upstream CEF and its
sandboxed helpers behind the same browser controls. Chromium's cookie encryption
uses an explicit Fritz-owned Keychain service and account. Each Debug or
ad-hoc build receives a unique browser profile and namespace. Certificate-signed
Release builds retain a stable namespace. The browser is separate
from the Rust runtime, which handles providers, local models, chat, and folder
actions.

## Shared libraries

The root Swift package provides **Fritz** (agent transport, catalog refresh and
CLI installation), **FritzModelsRuntime** (the agent-backed Models stores),
**FritzState** (SQLite) and **FritzUpdates** (Sparkle lifecycle and update policy).
The [component package](https://github.com/gabriel/swift-component-catalog)
owns the shared chat, model and update views, Markdown rendering, and Bonsplit
tabs and split panes. It can run the catalog app with sample data independently
of either product. The **fritz** Rust library exposes provider networking, host-scoped
registry/Keychain/model storage, native inference and the current folder actions. The
app's executable module is **FritzApp**; the product remains **Fritz.app**. The shared
chat composer supports host-registered `@` references to plugins, artifacts, and
entities. See [the library guide](libraries.md) for Git dependency examples, public
APIs, ownership and the planned REL adoption.

## Projects and chat selection

The main window hosts a single chat detail. Each project has one sidebar row and
a current chat. With no projects, the workspace has no selected chat and offers
project creation. Legacy Global Chat sessions remain under a reserved folderless
parent. When a saved selection is outside the sidebar, Fritz opens the first
listed project. Selecting a chat updates the project’s current chat
and the global navigation record in one SQLite transaction. Projects without a saved selection resume their most recent
unarchived chat, or start a new one if none remain. Previous Chats loads only
the selected project’s history when opened. The legacy Global Chat protocol supports read-only
project summaries and unarchived message text through the history tools.
The repository checks the calling chat against the saved selection on each
request. A non-null project configuration distinguishes current projects from
pre-session records, which cannot supply folders or transcripts to new chats.
Each project stores its Orchestration policy in its configuration. On upgrade,
Fritz copies the old defaults into projects that had no policy. Explicit choices
stay intact. New projects start with planning enabled when the built-in skill
is available. Delegation stays off until approved.
Global Chat stores its model choice under the reserved parent ID and omits
Orchestration and the Decision Tool from previews and turns.

Projects share a provider registry, Keychain namespace, browser, integrations,
memory and resident model. For older installations, `Workspaces/index.json`
still identifies the original data directory, preferences suite and Keychain
services. Only installations with additional saved profiles offer **Open Legacy
Data**. Switching legacy data requires a restart. Project navigation does not.
