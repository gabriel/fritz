# Fritz libraries

Fritz provides source-distributed Swift and Rust libraries for native
macOS hosts. The app consumes these same modules. APIs are initial 0.x APIs;
pin a Git revision until a library release has been tagged. There is no separate
XCFramework download or crates.io release yet.

## Swift Package Manager

Use [Swift Component Catalog](https://github.com/gabriel/swift-component-catalog)
for reusable UI. Open its catalog app with `mise dev-open` in that checkout to
try components with sample data. The Fritz repository supplies the agent,
SQLite and Sparkle adapters. Add the packages you need and select only the
products you use. When using both packages, match the component revision in
[Fritz’s manifest](../Package.swift).

```swift
.package(url: "https://github.com/gabriel/swift-component-catalog.git", revision: "<component-sha>"),
.package(url: "https://github.com/gabriel/fritz.git", revision: "<fritz-sha>"),

// Target dependencies
.product(name: "FritzChatCore", package: "swift-component-catalog"),
.product(name: "FritzChatUI", package: "swift-component-catalog"),
.product(name: "FritzChatMarkdown", package: "swift-component-catalog"),
.product(name: "FritzModelCore", package: "swift-component-catalog"),
.product(name: "FritzUI", package: "swift-component-catalog"),
.product(name: "FritzUpdateUI", package: "swift-component-catalog"),
.product(name: "Bonsplit", package: "swift-component-catalog"),
.product(name: "FritzState", package: "fritz"),
.product(name: "Fritz", package: "fritz"),
.product(name: "FritzModelsRuntime", package: "fritz"),
.product(name: "FritzUpdates", package: "fritz"),
```

Requires Swift 6.3 and macOS 15. The `Fritz` product has no Sparkle or Textual
target dependency. Include the `ModelCatalog` package's resource bundle through
normal Xcode or SwiftPM integration. `FritzChatCore` uses `ModelCatalogTypes`
and `ModelCatalogUpdates`.
Hosts using `fritz-gguf` with `chat-catalog` get the chat selection from the same
revision without linking provider metadata or the full resource.

OpenAI chat capabilities come from the shared `catalog-v2.sqlite` resource,
also embedded by Rust. See [catalog maintenance](agents/model-capabilities.md)
for adding verified model IDs and the getfritz.app distribution format.

| Module | Public infrastructure |
| --- | --- |
| `Fritz` | Agent client, CLI installation, model catalog refresh and activation, and re-exported model and chat types |
| `FritzModelsRuntime` | Agent-backed `ModelsStore`, `ModelsLocalRuntime`, preferences and provider configuration transfers |
| `FritzModelCore` | Model and provider values, presets, usage, model guidance, catalog projections and integration contracts |
| `FritzUI` | Shared controls, Models screens, editors, download and transfer sheets, connected app rows and integration settings |
| `FritzUpdateUI` | Release, beta and staging channels, Settings controls and Check for Updates command |
| `Bonsplit` | Tab strips, new-tab controls, pane management and the adaptive palette |
| `FritzChatCore` | Chat history and mention types, hardware checks, local model metadata, capability labels and reasoning options |
| `FritzChatUI` | Chat window, projects, thread navigation, previous chats, composer, pickers, list styling, Local Models list and dialogs |
| `FritzChatMarkdown` | Selectable Textual rendering with optional offline attachment handling |
| `FritzState` | Host-owned SQLite connections, bound values, transactions, ordered migrations and schema validation |
| `FritzUpdates` | Sparkle configuration validation, updater lifecycle and required-update state |
| `FritzApp` | Application scenes, chat persistence, observable stores, settings and chat composition, app-specific process configuration |

The `Fritz` scheme builds the full application. `app/Package.swift` supplies the
`FritzApp` executable for Swift tests. Use `mise build` for a complete signed
application. [Hancho](https://github.com/gabriel/hancho) builds in its own repository.
It pins the chat and update controls directly to the component package.
`FritzState`, `FritzUpdates` and `fritz-gguf` share a Fritz revision. Each app owns its executable, storage, runtime policy and tests.

```swift
import Fritz

let installer = CommandLineInstaller(
    cliURL: URL(fileURLWithPath: "/Applications/Example.app/Contents/Resources/example")
)
let result = installer.install()
```

The installer derives the link name from the executable's last path component,
uses writable directories already in PATH, and never overwrites an unrelated
file. The host supplies its install path and presents its own feedback.

`AgentClient` is main-actor isolated. Initialize it with the bundled executable
URL, arguments and environment, then call `start()`. It speaks Fritz's private
NDJSON protocol; it is not an adapter for REL's current HTTP/browser transport.
Use `request`, or `stream` with an explicit request ID and `cancel` when a stream
consumer stops. The owner must call `stop()` on shutdown. No process launches at
module import. Never pass credentials through arguments or environment; use the
private protocol. See [protocol.md](protocol.md).

Import `FritzUpdateUI` for the shared controls. Use `AppUpdateChannelPicker`
with the host’s persisted channel and supported
channels. The picker updates the live `AppUpdater`. `AppUpdateChecksToggle`
binds directly to Sparkle’s automatic check preference in configured builds.
Both controls use Swift Settings UI.

Hosts own loading appearance and update-channel preferences, applying appearance,
starting update checks and calling `setUpdateChannel`. There are no implicit
UserDefaults reads. Sparkle feed/signing configuration remains in the host app's
Info.plist.

For a resident GGUF, pass the serialized `fritz_gguf::native::Model.memory`
snapshot to Swift as `FritzChatCore.LocalModelMemory`. Set `LocalModelStatus.memory`
and update `lastUsage` and `lastTiming` after a model call. Pass the current
snapshot to `LocalModelRow.Cache` separately from the saved preference so the
catalog reflects the active window and precision. The shared `FritzChatUI.ModelStatusButton`
displays these values per model. Supply `modelWeights` only for additional models
without a snapshot.

## Shared macOS views

Fritz uses [Swift Settings UI](https://github.com/gabriel/swift-settings-ui)
for its Settings sidebar, forms, and popup pickers. Other apps can use the
`SettingsUI` SwiftPM product directly. Each host supplies its own Settings
scene, pane content, and preference bindings.

New Project and Project Settings share a `GroupedForm` from
[Swift Forms UI](https://github.com/gabriel/swift-forms-ui). The provider
editor, configuration transfers, model storage progress, and Ollama download
dialogs in `FritzUI` also use `FormsUI`. The iOS provider and model screens
use the same package with native grouped forms.

API, memory, and model searches use `FormSearchField` from `FormsUI`.
The field updates its bound query as the user types or clears it. Each screen
owns filtering, focus, and empty results. `FritzUI.FritzSearchField` remains
available as a type alias.

Use `FormDisclosure` from `FormsUI` for inline details such as skill instructions
and tool parameters. The provider editor uses `FormDisclosureButton` with a
binding so each Advanced field remains a separate form row. Swift Forms UI
owns the full-row click test. Fritz verifies resizing and interaction in
the attached provider sheet.

The `FritzUI` product provides SwiftUI controls and the Models configuration
flow. Add `.product(name: "FritzUI", package: "swift-component-catalog")`.
Import `FritzModelsRuntime` separately for the agent-backed provider store,
installer and process owner. Other hosts can supply their own observable stores.

- `FritzButtonStyle`, `FritzGlassControlGroup`, `FritzPanelIconControl`, and
  `fritzButtonSize(_:)` preserve native button roles, keyboard activation,
  control sizing, and availability of Liquid Glass.
- `ModelPickerPopover<Value>` supplies model search, wrapping provider filters,
  recent/provider sections, selected-row accessibility, and dismissal after
  selection. `ModelPickerItem<Value>` carries the original host value plus
  display metadata; selection returns that item without changing its identity.
- `ProviderPicker<Value>` supplies the labeled popover control;
  `ProviderPickerContent<Value>` exposes its contents for embedded surfaces and
  previews. Hosts supply providers, categories, local badges, and selection.
- `ModelPickerData` and `ProviderPickerData` expose the view's filtering and
  grouping rules for host tests. Adapter group IDs are separate from displayed
  provider IDs, so Bedrock can remain a distinct filter while sharing an adapter.
- `fritzPickerStyle(_:)` overrides the picker palette. Badge help and accessibility
  labels are supplied by the host, preserving each application's branding.

```swift
import FritzUI

let provider = PickerProvider(id: "my-provider", displayName: "My Provider", groupID: "compatible")
let item = ModelPickerItem(id: "connection:model", value: "my-saved-model-id",
                           displayName: "My Model", modelID: "model-v1", provider: provider)
ModelPickerPopover(models: [item], recentModels: [], modelProviders: ["compatible"],
                   selectedModelID: item.id, selectModel: { item in
    // Persist or route item.value in the host application.
}, configureModels: {
    // Open the host's provider settings.
})
```

The host owns discovery, loading/error states around the picker, persisted recent
selections, reasoning/speed options, and the popover's presenting scene. The
shared picker owns only transient search, category/filter selection, hover, and
focus. IDs must be unique within the supplied model/provider list; a recent model
may also appear in its provider section because each section has its own identity.
Supply every filter category shown by the provider picker, including `.all`.
Model/provider lists remain in host order before the documented grouping or
alphabetical provider search. The library never starts processes or reads settings.

## Host-owned Models storage

Embed the complete Models flow with `ModelsConfigurationScreen` and a
`ModelsStore` backed by an explicitly configured `AgentClient`. Pass the host's
`keychainService` to `ModelsStore`; credential export uses that reference. Pass
an executable URL and environment to `ModelsLocalRuntime` so the host controls
its bundled runtime and model directory.

On the Rust side, implement `config::ProviderStorage::open` to return a connection
to the host-owned SQLite database. The host installs `config::PROVIDER_SCHEMA`
through its own schema migrations and retains ownership of `user_version`,
locking, recovery, and unrelated tables. Construct `RegistryStore::with_storage`
and `ModelsService::new` with that store, an explicit `CredentialStore`, a
`ModelLocationStore::with_storage` for the host
`model_locations (model_id TEXT PRIMARY KEY NOT NULL, directory TEXT NOT NULL)`
table, and
explicit chat/decision `ModelStore` directories. `models_service::run_stdio`
serves the shared private Models protocol, including per-model download folders.
`ModelsService::dispatch` also allows
an existing host agent to route Models requests itself. Neither constructor
selects Fritz's default database, Keychain service, or model directory.

Legacy provider migration uses the injected registry transaction and credential
store, persists its source-ID mapping, and retains completion state across
restarts. See [the private protocol](protocol.md) for migration requests.
For native inference, `Engine::installed_in_with_context` accepts an explicit
model store, and `local::generate_with_engine` uses that host-created engine.

## Tabs and split panes

Swift Component Catalog exports [Bonsplit](https://github.com/gabriel/swift-component-catalog/tree/6dbe242eda7e560cb25ee59d97514129e4232489/Packages/Bonsplit),
a self-contained MIT-licensed package. It includes the REL tab customization: rounded selected
tab shoulders, adaptive strip/content/hover colors, reserved close targets,
passive AppKit hover tracking, compact tabs with tail-truncated titles and reduced
padding, selected-tab-preserving overflow,
drag reordering, context menus, split panes and `BonsplitNewTabButton`.
See the package's `REL_PATCHES.md` for provenance and Fritz adaptations.

```swift
import Bonsplit

// Retain the controller in the host's state owner.
let tabs = BonsplitController(configuration: .singlePane)
BonsplitView(controller: tabs) { tab, pane in
    Text(tab.title) // Supply the host's content here.
} emptyPane: { _ in
    Color.clear
}
```

`BonsplitConfiguration` controls closing, reordering, splitting, content lifetime,
new-tab position and appearance. `BonsplitTabStyle` exports the shared palette,
geometry and title-based width calculation. `BonsplitTabBar` supplies the complete
standalone strip, including its content-sized layout, new-tab button, and context
menu builder, when a host owns content presentation separately. Use a single-pane
controller for that strip. Hosts supply tab content and context
menus, keep a strong reference to their delegate, map transient `TabID`s to domain
identities, and own persistence and new-tab actions. The default controller starts
with a Welcome tab; hosts can close it before restoring their own records.
The library reads no settings and starts no processes.

Fritz shows one chat at a time in its main window. Browser previews open in separate windows.

## SQLite state

`FritzState.StateDatabase` takes an explicit file URL, ordered SQL migration
strings and a dictionary of required tables/columns. Migration index + 1 is
SQLite's `user_version`. Append migrations; never edit one already shipped.
Opening acquires an immediate transaction before reading the version, applies
all pending migrations, validates tables, required columns, foreign keys and
integrity, then commits. Failure rolls back DDL and the version together.
Newer or unversioned nonempty databases are rejected without reset.

```swift
import FritzState

let database = try StateDatabase(
    url: dataDirectory.appendingPathComponent("state.sqlite"),
    migrations: ["CREATE TABLE notes (id TEXT PRIMARY KEY, body TEXT NOT NULL);"],
    schema: ["notes": ["id", "body"]]
)
try database.transaction {
    try database.execute("INSERT INTO notes VALUES (?, ?)", [.text("first"), .text("Hello")])
}
let notes = try database.query("SELECT body FROM notes ORDER BY id")
```

A recursive lock serializes the Swift connection and holds it across each
synchronous transaction closure. Do not nest transactions or dispatch work to
another thread and wait from inside a transaction. Hosts can call the library
from a worker queue; Fritz's small synchronous app stores use their UI owner.
Rows expose typed `SQLValue`s; bind record contents rather than interpolating SQL.
Migrations and schema definitions are trusted host code, not user input.

The independent Rust crate `fritz-state` has no inference or app dependency and
can be consumed directly (`fritz-state = { git = "https://github.com/gabriel/fritz",
rev = "<commit-sha>" }`). It is also re-exported as `fritz::state`.
Its `Database` exposes the same ownership pattern, with
`open(path, migrations, schema)`, `connection()` and a transactional closure.
It re-exports its `rusqlite` version for host schema/query code. Rust owns
`providers.sqlite`; the app owns `workspace.sqlite`, so schemas can evolve
independently without two runtimes racing to migrate the same file. Credentials
remain in Keychain. The app-specific schema and Codable records stay in FritzApp.

Both implementations adapt REL's `src/agent/database.rs` and
`src/agent/migrations.rs`: WAL, NORMAL synchronization, 5-second busy timeout,
bounded journals, private database/sidecar permissions, immediate schema
transactions, version rejection and structural validation. REL's browser tables,
old-version migrations, recovery/import machinery and dependencies are not copied.
WAL initialization retries only SQLite BUSY errors for up to five seconds; failed
statements release their locks before retrying. Migrations and user transactions
are never automatically replayed.
Fritz starts at schema 1; legacy JSON and UserDefaults are deliberately ignored.
Use a SQLite-aware backup (or close all connections before copying), since live
WAL files can contain committed data not yet present in the main database file.

## Rust

The `fritz-gguf` crate in `native/` owns the llama.cpp build and bridge, Metal
memory fitting, storage locks, Hugging Face URL construction and resumable
downloads with size and SHA-256 verification. Both apps use this crate.
Set `FRITZ_LLAMA_SOURCE` to the unpacked llama.cpp revision pinned in
`mise.toml`. Enable `chat-catalog` to embed a filtered list of in-process GGUF
chat weights from the committed catalog. The library excludes server-backed
models, unavailable entries and decision models. `catalog::CHAT_MODELS` exposes
the display data. `catalog::chat_model` looks up an immutable download and its
supported thinking settings. `hugging_face::lookup` and `resolve` also support
explicit import of public GGUF files. Hosts own their model registry and supply
the selected directory, history and cancellation policy.

Fritz and Hancho use `chat::ChatWindow::initial` and `ChatWindow::expanded`
for automatic sizing. The initial target is 32,768 tokens with a minimum
of 4,096, bounded by the model. Expansion uses the exact requirement as
its minimum and the next power of two as its target, capped at 262,144
tokens and the model limit. `ChatWindow::fixed` preserves explicit budgets.
Call `window.load` with the path, architecture, 8-bit preference, optional
previous allocation and progress callback. It uses `ContextFit::Adaptive`,
which keeps 2 GiB of host headroom and at least a quarter of Metal’s
recommended working set or 4 GiB. Explicit 8-bit requests stay 8-bit.
Read the selected mode and window from `Model.memory`.

For controlled comparisons, call `Model::load_with_context_fit` with
`ContextFit::Exact128` or `ContextFit::Exact512`, identical target and
minimum windows of at least 512 tokens, a chat architecture and memory
overcommit disabled.
These modes pin the physical microbatch and the requested KV precision
(standard or Q8_0). Both use the bounded pageable memory checks and
return an error if the allocation cannot be honored. They disable idle
growth and state transfers. The logical batch stays at 512.

`Model::timed_chat` returns the response and `ChatTiming` in seconds.
`LocalModelStatus` takes the decoded memory, usage and timing. Pass it to
`ModelStatusDialog` to show the active cache, first text and output rate.

With `reuse_prompt` enabled, `cached_input_tokens` can include the previous
assistant reply. The runtime checks the exact token sequence and current
memory position before reusing it. A different template or edited history
can use a matching earlier checkpoint or require a fresh prefill.
If the rendered prompt plus output allowance exceeds the active window,
`Model::chat` returns a typed `native::ContextOverflow` with the exact
`required_tokens` count before decoding or emitting text. A host can use
this as the minimum window for a bounded refit.

For a continuation, `Model::try_grow_chat` consumes the adaptive handle.
When the decoded sequence still matches, the model file is unchanged and
the budget permits, it transfers the live llama.cpp state into a larger
context with the same weights and KV precision. The transfer uses a physical
batch of 128, at most 768 MiB of temporary anonymous memory and a 3 GiB host
reserve. It releases the previous context before creating its replacement.
If the method returns `None`, use the ordinary fit and replay the original
messages. Never truncate the conversation to make a transfer succeed.

```toml
[dependencies]
fritz-gguf = { git = "https://github.com/gabriel/fritz.git", rev = "<commit-sha>", features = ["chat-catalog"] }
```

The full Fritz runtime is available separately.

```toml
[dependencies]
fritz = { git = "https://github.com/gabriel/fritz", rev = "<commit-sha>" }
```

The library is named `fritz`; the `fritz`, `fritz-harness`, and
`fritz-decision-harness` binaries remain separate targets. This initial library requires macOS and the native inference
build toolchain (Rust 1.97.1+, CMake and Xcode). Native Metal inference is currently
part of the crate, rather than an optional feature. `publish = false` prevents
an accidental crates.io upload; Git and path dependencies are supported.

| API | Host responsibility |
| --- | --- |
| `state::Database` | Supply a database path, ordered migrations and expected schema; own connection scheduling. |
| `config::RegistryStore` | Supply a data directory; updates are atomic SQLite transactions. No credentials are serialized. |
| `config::CredentialStore` | Supply a Keychain service name owned by the host. No Keychain migration happens automatically. |
| `provider::discover_with_key` | Supply a connection and credential explicitly. Remote discovery does not consult Fritz's registry or Keychain. |
| `local::models::ModelStore` | Supply the host Models directory. Inventory checks file presence; only `download` downloads and verifies new files. |
| `local::models::{catalog, manifest}` | Read the shared, revision/size/SHA-256-pinned model catalog. |
| `local::inference::Engine` | Use `installed_in` with the host's ModelStore; it resolves present local files before lazy llama.cpp loading. |
| `harness::run` | Supply the connection, chat request and credential in memory. Fritz owns its conversation and action policy. |
| `harness_client::chat_with_input` | Supply a bundled harness executable and explicit input; transport is private pipes. Dropping the future closes stdin for cancellation. |
| `decision::{DecisionModel, DecisionRequest, DecisionResponse}` | Evaluate typed Choice, Score, and Noul questions through a backend-neutral contract. A local model can implement the trait. |
| `config::{ModelCategory, ProviderKind}` and Swift `AIModelCategory` | Keep LLM and Decision connections distinct; OpenAI Decisions and TypeSafe supply remote decision models and cannot be selected for chat. The `jev` wire identifier is preserved for compatibility. |
| `decision::openai::OpenAI` | OpenAI Decisions adapter for GPT-6 Luna, translating the shared Noul/Choice/Score contract and rejecting refusals explicitly. |
| `decision::Jev` | Remote TypeSafe adapter; the host supplies a key in memory. Jev is separate from conversational providers. |
| `decision::local::{ModelStore, ModelStoreConfiguration, Ollaya}` | Supply explicit absolute host model paths. `configuration()` is serialized as local `HarnessInput.model_store`; inference never reads default Fritz state. |
| `decision::harness::run_stdio` | Call only inside an owned single-request child process. Supplies the shared private-pipe runner, signals/deadline and native cancellation exit. |
| `decision::local::ResidentOllaya` | Fixed explicit ONNX model/store, serial native admission and retained failures. Reuses weights/calibration with fresh state. The caller owns deadlines and child lifetime; dropping a future does not cancel native work. |
| `decision::harness::run_resident_stdio` | Owned-child-only versioned serial local runner; 60-second idle, 120-second admission/evaluation and 64-request bounds, correlated replies and native process exit. |
| `decision_client::evaluate_with_input` | Run the bundled decision harness with a private input pipe and receive one validated result. |
| `tools::Workspace` | Supply a trusted directory; commands run with user permissions, not an OS sandbox. |

`ResidentOllaya::open` includes synchronous filesystem admission despite its
async interface; the bounded private runner schedules opening on a blocking
worker. The low-level session does not itself enforce that runner's deadlines,
idle or request limits. Cancelling its evaluation future leaves native work busy
until completion. Use the owned child boundary for native cancellation and reap
the whole process group; never invoke a private stdio runner in the host's main
process. Installed file presence and the returned catalog revision do not verify
artifact bytes. Opt-in evals independently hash the staged binaries and installed
model files. See [resident protocol](decision-harness.md#explicit-resident-local-worker).

```rust
use fritz::config::RegistryStore;
use fritz::local::models::ModelStore;

async fn inventory() -> anyhow::Result<()> {
    let providers = RegistryStore::new("/path/to/host/data");
    let registry = providers.load()?;
    let models = ModelStore::new("/path/to/host/Models");
    let inventory = models.inventory().await?;
    Ok(())
}
```

Module-level convenience functions retain Fritz's data paths and Keychain
namespace. `provider::discover_with_key` with the built-in `Fritz` provider,
`local::generate`, the Ollama-compatible local API, and local-model calls
through the Fritz harness also retain the default Fritz model cache. Hosts
requiring independent storage should use `ModelStore` and `Engine::installed_in`
directly, not mutate process-wide environment variables to switch stores.

Each engine owns its llama.cpp model and lazily loads the present local GGUF. Invalid files surface native loader errors.
The harness owns model turns and drops the model before exit. Neither inventory
nor engine construction downloads a model.

## REL adoption map

This extraction was compared with REL's AppUpdater, CommandLineInstaller,
appearance/channel models, provider metadata and ai-service local-model code.
It prepares common infrastructure without changing REL in this repository:

- Adopt `Fritz` for provider/model metadata and CLI installation, retaining REL's
  endpoint and wire-model adapters where they differ.
- Adopt `FritzUI` for picker presentation and native control styles through
  host-owned presentation values. REL keeps its existing updater; do not adopt
  `FritzUpdates` as part of this integration.
- Adopt Rust model storage and inference with REL-owned data and Keychain paths.
- Keep REL's browser engine, browser tools, HTTP agent transport and application
  persistence in REL. Keep Fritz's chat stores and app-specific views
  in FritzApp.

REL must reconcile protocol and model-catalog differences during its later
migration; this change does not assert drop-in compatibility for either entire
application. Fritz’s manual browser is app-specific. The shared libraries
have no CEF or browser dependency.

## Host-owned harness tools

Use the independent `fritz-harness` crate when embedding execution without the
Fritz app, provider registry, Keychain defaults or native Metal inference:

```toml
fritz-harness = { git = "https://github.com/gabriel/fritz", rev = "<commit-sha>" }
```

Every `run` uses [FritzClaw](fritzclaw.md) with Fritz's host and provider adapters. The crate
has no app state, configured provider client, or native inference dependency. A host implements
`Host` (current tool definitions and execution) and `Model` (initial canonical
conversation, one provider-native turn with its text, and native result history),
then calls `run` with explicit model-turn, tool-call and deadline limits. Tools are
refreshed before each turn. The entire call batch is validated against that
turn's advertised tools, unique call IDs and remaining budgets before any call
executes. Unavailable tools fail closed by default; a host can return an error
result through `unavailable_tool` to allow correction. A mixed batch is skipped
in full, and rejected calls consume the tool budget. Tool-specific authorization and argument validation belong to the
host. Expected tool failures are `ToolResult { failed: true, .. }`; an `Err`
stops execution. Dropping the run or reaching its deadline drops in-flight work.
Hosts must make spawned work cancellation-safe; the library spawns no tasks.

The FritzClaw loop dispatches each validated batch sequentially and records
the native receipts through `Model::results` before continuing. The provider
session keeps native history including opaque reasoning and signatures. The
host retains the app transcript in its own store.

The crate re-exports the existing message types as
`fritz_harness::message` and tool registry utilities as `fritz_harness::tools`.
Hosts supply their own tool definitions, implementation, and authorization.

The full `fritz` crate additionally exposes `harness::run_with_host(input, instructions,
host, emit)` for its existing native provider adapters, including its local text
model. This path does not install folder tools or read folder guidance. It
retains Fritz's 40-turn maximum, 64-tool budget and ten-minute deadline. These
remote adapters accept JSON, text, and typed image results using each provider's
native wire representation. Local text models explicitly reject image results.

Embedding hosts that need per-turn policies can use `harness::Session` with
`harness::Options`, implement `harness_core::Model` by delegating `conversation`,
`turn`, and `results`, and execute through the same `harness_core::run` engine.
`Model::prepare` runs before tool selection or provider IO, allowing host budget
checks and dynamic instructions. `Session::configure` changes instructions while
retaining opaque native reasoning; `replace_tool_results` replaces selected bodies
with host receipts while preserving native call pairing, and `append_user`
continues the same conversation. The host supplies its own model store, selected
output and request limits, strict OpenAI tools, and allowed provider settings.
No application registry, folder tools, or folder guidance is installed.
See [the embedding settings and events](protocol.md#embedded-application-hosts).

The crate requires Rust 1.97.1 or newer. Downstream applications pass their own
tools, prompts, and policy at runtime. Pin the crate's Git revision independently
of any Swift products.

## License and verification

Project-authored app and library code is AGPL-3.0-only. See [LICENSE](../LICENSE)
and [CONTRIBUTING.md](../CONTRIBUTING.md). A proprietary combined application
needs appropriate separate rights; this repository grants no commercial exception.
Third-party dependencies, bundled notices and vendored skills retain their own
licenses. Model weights have their separately linked licenses.

`mise test` runs CI on the Mac mini. `mise test-local` runs Rust tests, public Swift-library tests, app tests, and CLI/agent
integration tests. The public API tests deliberately avoid `@testable` imports
for library APIs, and Rust integration tests exercise the crate from outside its
module boundary. `mise check` runs formatting and Clippy. `mise build` verifies
the staged app, framework/resource packaging, Rust binaries and signatures.

### Model management presentation

`FritzUI` also provides host-driven management views:

- `ModelsView` owns the Models page heading, provider table, optional local-model
  pane, selection actions, and empty/error presentation. Hosts provide their
  provider records, installed-model sessions, persistence actions, and runtime
  callbacks. Fritz and REL use this page in their native windows.
- `ModelManagementHeader` gives model management pages the same heading
  and action layout while accepting the host's workspace color and actions.
- `ModelProvidersTable` renders provider readiness, local/default badges, model
  inventory and native multi-selection. Hosts attach selection context menus,
  deletion commands, export and edit callbacks.
- `ModelProviderEditor` supplies native sheet navigation, cancel and save actions.
  Its optional saving state shows progress and disables both actions.
  `ProviderConnectionSection` supplies endpoint and secure/revealed credential
  fields, model discovery feedback and the default-provider toggle. Hosts supply
  field copy, credential-reveal policy and provider-specific sections.
- `LocalModelSessionsView` renders empty and populated
  local process states; `LocalModelSessionsList` is the collection-only variant.
  Each host supplies stable IDs, display values and process callbacks.
- `LocalModelInstallSection` accepts a catalog of `LocalModelInstallItem` values,
  hardware values and `LocalModelInstallState`, including verification, download,
  installed and error states. The selected catalog entry may be absent without
  crashing the view.
- `OllamaModelsView` presents connection recovery, model selection, progress,
  cancellation and download/add actions, with host-provided recommendation and
  error content.

Apply `.fritzSettingsTitleStyle(font: .title2.weight(.semibold), bottomPadding: 8)`
to customize page titles in management headers and shared Settings forms. The
modifier leaves section labels and control fonts unchanged. Without an override,
titles retain the existing headline font and zero added bottom padding.

These views do not discover models, access Keychain, persist provider settings,
install artifacts or launch processes. Hosts own their observable state and
asynchronous task lifetime. Pass catalog and runtime snapshots as values and
selection/editor fields as bindings. Supply host colors and heading/feedback
content to preserve branding without coupling the library to an app schema.
REL's management snapshots cover its adapters and their existing loading,
empty, populated, download, error and appearance states.

FritzApp uses `ModelManagementHeader`, `ModelProvidersTable`,
`ModelProviderEditor`, and the shared `LocalModelInstallState`. It retains its
grouped download table with category and family filters. The general download
browser includes both chat and decision catalogs; a provider's download sheet
stays scoped to that provider's category.
The selected model determines which private agent installer receives the request.
Decision models are used on demand through their harness, not as persistent chat
server sessions. Fritz connections expose opt-in local API start/stop/restart
and process monitoring in their editor on the Models page.

### Shared chat presentation

`ChatProviderSetupButton(action:)` provides a standalone “Choose Model…” action; Fritz uses `ModelPickerLabel` for both empty and configured composer selections.
Place it in `ChatComposer`'s accessory builder when a provider needs configuration;
the host owns the setup flow and decides when to show the action.

Use `ChatProjectSetup` and `ChatProjectSettings` for project editing.
Use `ChatProjectsSidebar` for the SwiftUI project list inside an AppKit split,
or `ChatProjectsSplitView` for a complete SwiftUI split. Pass `showWorkspace`
to `ChatWorkspaceCommands` when an app owns its main window directly. SwiftUI
hosts can keep the default `main` window identifier.
`ChatWorkspaceToolbar` and `ChatHistoryPopover` share navigation, search,
archiving and deletion.

For an inline thread list like Hancho’s, put `ProjectChatThreads` in the sidebar
of a `NavigationSplitView`.
Conform the host’s projects to `ChatThreadProject` and chats to `ChatThreadItem`
or use `ChatHistoryItem`. Supply stable chat IDs across projects, pass the
current project and chat IDs, and handle selection, edits and delete
confirmation in the host. Empty projects remain available for new chats.

`ChatConversation` owns scroll position and composer placement.
Hosts provide rows, history loading and actions.
Use `ChatMarkdown(text, allowsAttachments: false)` for offline replies.

`LocalModelsWindow` and `LocalModelsCatalog` present the same titled, searchable
list in each host. An AppKit `NSOutlineView` handles selection, disclosure and
scrolling in both layouts. SwiftUI renders the window, toolbar, section headings,
summaries and inline controls. Supply `LocalModelRow` snapshots including transfer state,
a selection binding and a `details` builder keyed by the row ID. Capture the
target conversation on selection. Keep transfers in the host so collapsing
the row leaves the download running. `LocalModelSetupDialog(inline: true)`
uses the same actions in the expanded row as the standalone setup flow.
Omit the `kinds` builder to show the Mac and its estimated Metal model budget
beside the filters. The summary and rows share a single memory snapshot.
`LocalModelHardware.recommendations(from:quantized:model:)` shares the order with
hosts that also present compact lists. Bind `HuggingFaceImportDialog`,
`ModelStatusButton` and `ModelStatusDialog` to the host’s state. `ModelPickerContent` supplies
search, recent and installed sections. `ChatModelConfiguration` presents the
model’s supported thinking levels. Extra provider controls are supplied by Fritz.

`FritzChatUI` also owns the native composer, reply copy action and user/error/status
messages. `FritzUI` re-exports them and adds assistant actions, activity lists,
tool details, completed-work disclosure and start-screen layout. Hosts supply draft
and focus bindings, send/stop callbacks, model controls, options, Markdown content,
copy behavior, work summaries, and activity views. These views never read provider
configuration, start a harness, register tools, or access application persistence.

## Shared integrations

Integration libraries accept explicit host identity, transport, and command policy.
They must not discover another app's process, credentials, or state. Service and
RPC documentation URLs remain host-owned; shared library documentation describes
only reusable contracts.

`Fritz` exports `IntegrationClient`, `IntegrationTransport`, the WhatsApp and
remote-access wire models, `WhatsAppRemoteWorker`, and `MCPConnection`.
`FritzUI` exports `MCPSettingsView`, `WhatsAppSettingsView`,
`RemoteAccessSettingsView`, and `ServiceSettingsView`. The UI uses an explicit
client, product copy, settings-key prefix, and background color. Hosts retain
window ownership and their existing settings preferences.

`IntegrationTransport.integrationRequest` receives a relative operation path,
HTTP-style method, and optional JSON body. It must authenticate the caller,
validate its own RPC success/error envelope, and return only the JSON success
payload. This supports a host's local HTTP API or private agent pipes without
introducing another daemon. Cancellation propagates through the transport.
`WhatsAppRemoteWorker` runs one claimed command at a time, invalidates execution
when status or authorization changes, and never retries uncertain replies.
The host supplies command execution, conversation invalidation, and reply sizing.

`MCPConnection` takes the adapter executable, server name, client environment,
process environment, status tool, client name, and asynchronous preflight. The
preflight must check the selected host runtime before launching the adapter.
Configuration export escapes paths through JSON encoding; connection tests use
bounded polling and terminate their adapter when cancelled or finished. The
status tool must return a structured success payload with `status: "ok"`.
Application tool catalogs and executable entry points stay with their host.

The Rust crate `fritz-integrations` offers the optional
[`speech-language` feature](#speech-and-language-clients) and two default services:

- `whatsapp::WhatsAppService` owns linked-device networking, QR expiry, group
  permissions, recent text buffers, secure persistence, enable/disable/removal, outbound messages, and
  the owner-only command inbox. `Config` explicitly selects the Keychain service,
  linked-device app name, reply label, and slash-command prefix. The macOS Keychain snapshot
  commits before in-memory keys advance. No credentials enter Swift or SQLite.
- `remote::RemoteAccessService` owns the HTTPS listener, bounded request parsing,
  same-origin checks, single-use pairing, expiring device cookies, revocation,
  job admission and idempotency. `Identity` selects an isolated `__Host-` cookie
  and request header. `RemoteHost` provides static assets, validates permitted
  commands, executes them, and allowlists read operations. The library never
  discovers a local endpoint or forwards arbitrary URLs, paths, or credentials.

Services are owned instances, not process-global singletons. Management requests
must arrive over the host's authenticated local control channel. The remote
listener remains opt-in and lasts only for the service lifetime. Pairing expires
after five minutes, device access after seven days; revocation rejects new work
but cannot undo a command already executing. See
[integration services](integrations.md) for the transport and security contracts.

### Speech and language clients

Each provider has a standalone Rust crate. A host can depend directly on the
provider it uses and `fritz-integration-core` without linking the desktop agent,
chat harness, WhatsApp, or inference runtime.

| Crate | Public client | Capability |
| --- | --- | --- |
| `fritz-deepl` | `DeepL::Free`, `DeepL::Pro` | `Translation` |
| `fritz-google-translate` | `GoogleTranslate` | `Translation` |
| `fritz-detect-language` | `DetectLanguage` | `LanguageDetection` |
| `fritz-deepgram` | `Deepgram` | `TextToSpeech` |
| `fritz-fish-audio` | `FishAudio` | `TextToSpeech` |
| `fritz-mistral-audio` | `Voxtral` | `TextToSpeech` |
| `fritz-speechify` | `Speechify` | `TextToSpeech` |
| `fritz-cartesia` | `Cartesia` | `TextToSpeech` |
| `fritz-elevenlabs` | `voices`, `Speech { voice_id }`, `Effects` | Voice discovery, `TextToSpeech`, `SoundEffects` |

Use the same Git revision for the provider and core dependencies. Run requests
on a Tokio runtime. The host owns the HTTP client and supplies the approved
credential for the selected account.

```rust
use fritz_deepl::DeepL;
use fritz_integration_core::{Client, Http, Result, Translation};

async fn translate(http: &Http, key: &str, text: &str) -> Result<String> {
    let client = Client::new(http, key)?;
    DeepL::Free.translate(&client, text, "DE").await
}
```

`Http::new()` creates an HTTPS transport with redirects and retries disabled.
Dropping the request future cancels local work. A provider can still charge
for a request it received. Each adapter owns its destination, authentication
scheme and response decoding. The core bounds response sizes and maps failures
to typed errors without forwarding server bodies. Custom `Transport`
implementations receive authenticated requests and must protect their headers.

Hosts supporting all nine providers can enable `speech-language` on
`fritz-integrations` with `default-features = false`. Its
`speech_language::Operation::run` dispatches a typed request and returns a
`Reply`. The [desktop protocol](protocol.md#speech-and-language-requests)
keeps authentication, approval and saving files under the host's control.

### Cloudflare Workers

`fritz-cloudflare` depends on the shared HTTPS transport and can be used
independently of the speech and language clients. Construct
`Workers::new(&http, account, token)` with a `fritz_cloudflare::Http` or a
trusted custom transport. Call `subdomain().await` to check access.

Freeze the files in a `Site` (a map from absolute web paths to `Asset` bytes
and content types) and obtain approval for the public destination. For a new
site, call `create(name, subdomain).await` and save the returned ID before
uploading. Pass that ID to `deploy(name, subdomain, id, &site).await`.
The library rechecks the Worker and public URL, uploads requested assets and
deploys the version. The host owns file selection, authorization, cancellation
and recovery from ambiguous results. See [Cloudflare setup](connected-apps.md#cloudflare).

### Models configuration and runtime

`ModelsCatalogView(store:runtime:location:)` supplies separate Local Models and
Remote Models lists in Fritz's model windows. Remote rows represent saved
provider connections or unconfigured presets (including Ollama), with recent-first, comma-separated
model summaries truncated at the tail. Hosts can also supply `toolProviders`
to include remote speech and language tools in search, capability filters and
sorting. Each `RemoteToolProvider` supplies a setup action and status. The host
owns its credentials and execution. These rows stay out of the chat picker
and provider export. `ModelsStore.pickerModels` combines
ready connections with local downloads and the bundled remote chat catalog;
unconfigured entries remain candidates, not usable connection identities.
`ModelProviderEditor(title:primaryActionTitle:content:)` supplies native sheet
navigation and actions without custom header or palette parameters.
`ModelsProviderEditor(initialModel:onSaved:)` presents setup for a specific
selection, downloads a local model after confirmation when needed, and reports
the saved connection before the host selects it. Hosts keep the originating
conversation and its draft alive until completion or cancellation.

`ModelsConfigurationScreen(store:runtime:)` remains a combined configuration
surface for library hosts; Fritz no longer places it in Settings.
`ModelsDownloadSheet(store:hardware:modelID:category:)` provides the filtered download
catalog and cancellable installer. Its destination is a path-valued footer
button rather than a separate location row.

Create one `ModelsStore` and one `ModelsLocalRuntime` per app with the same
`AgentClient`. `ModelsPreferences` supplies the app's existing nonsecret settings
persistence for recent selections. Provider records and credential updates go
through the bundled Fritz agent and its Rust registry. Start the agent, call
`startService()` and `refresh()`, and call `stopAll()` and `agent.stop()` at
shutdown. Call `start(_:)` when the user starts a model for the Local API. The
runtime uses the bundled `fritz` executable and the app's `FritzDataDirectory`,
`FritzModelsDirectory`, and
`FritzKeychainService` bundle configuration; keep each Debug checkout isolated.

`ModelsConfigurationView` accepts a `ModelsProviderStore` and a
`ModelsRuntimeStore`. The standalone model windows extend those contracts with
`ModelsCatalogStore` and `ModelsCatalogRuntime` for discovery, manual catalog
refresh, inventory, import, and installation. The host retains ownership of
requests and cancellation.

For a one-time import, call `ModelsStore.migrate(_:)` with a `ProviderMigration`
and nonsecret `ProviderMigrationItem.CredentialSource` references. Rust performs
the Keychain copies and commits the records and completion together. Preserve the
source until this succeeds; use the returned UUID map to resolve saved selections.
A repeated migration returns its original map and preserves later edits.
`migrationResult(id:)` method reads the committed map without accessing the
previous records or credentials, so a completed import can retire its old input.
The `AgentClient(bundle:)` initializer uses the same bundle storage configuration in
all native hosts.

Embedded hosts can use `local::ollama::serve_in` with their explicit model directory
and `ModelLocationStore` to supervise the shared local API without accessing
Fritz's default databases. `ModelsLocalRuntime` accepts the bundled executable,
arguments, and environment for this host composition. Saved per-model folders
are read on inventory and model admission, including context-size reloads.

Transcript compaction is implemented by Fritz's native session. Set
`Options::history_compaction` to `Some(Compaction { token_threshold,
recent_messages, summary_max_chars })` and delegate the model's
`compact_conversation` hook by calling `Session::compact_conversation` and then returning
`Some(session.conversation())` on every turn, including turns that need no
further reduction. Compaction runs before the
host's `prepare` hook, so budget policy sees the actual bounded request history.
Fritz requests without `context` use a default threshold of approximately
16,000 readable-text tokens, up to eight recent messages and a 4,000-character
summary. Embedding hosts opt in explicitly. This path needs no model call.
It shares the excerpt budget between the first entry and recent exchanges,
preserving both ends of long messages. It labels these excerpts as untrusted
transcript data and excludes native tool payloads, images and opaque reasoning.
Retained tool receipts keep their complete calls and the native suffix retains
exact reasoning and signature fields. Current system instructions remain
outside the compacted prefix. A large recent suffix can still exceed the
provider limit. Fritz preserves active tool pairs and surfaces provider errors.
Desktop chat sends `context` and uses the model-specific budget described
in the [agent protocol](protocol.md#context-budgets-and-compaction).

Local text inference escapes literal `<|` chat-template delimiters in supplied
message text, tool arguments/results and tool descriptions/schema data before
the model template is rendered. Native role and call metadata remains structured;
stored transcript text and UI output remain unchanged. Remote provider messages
retain their original text.

## Response usage and supplemental model metadata

The shared [catalog-v2.sqlite](https://github.com/gabriel/model-catalog/blob/main/Sources/ModelCatalog/catalog-v2.sqlite) combines reviewed request capabilities
with provider metadata and pricing. Models.dev is an import source used by the
repository maintenance script; apps fetch only the getfritz.app representation. Provider
APIs always remain the authority for account-visible models.

Fritz passes `RemoteModelCatalog(workspace:agent:)` to `ModelsStore` for signed
updates to native weights metadata, reasoning, reviewed capabilities and prices.
See [catalog updates](protocol.md#catalog-updates) for the workspace contract.
Standalone GGUF hosts can use `FritzChatCore.NativeCatalogUpdates` and
`fritz_gguf::catalog::ChatCatalog` with the signed Hancho feed. Apply a release
on the session's queue before refreshing any visible model list.

A pricing-only host can pass `RemoteModelCatalog(cacheURL: ...)` to `ModelsStore`. Every Models
refresh revalidates it, sharing in-flight requests and sending saved ETags. The
catalog exposes `metadata(provider:modelID:)`, `pricing(provider:modelID:)`, and
`summary(usage:provider:modelID:modelName:speed:)`. `ChatUsageCall` accepts either
normalized counters from a host or merged provider usage metadata. Persist each
`ChatResponseUsageSummary` with its completed, failed, or stopped response, then
render `FritzUI.ChatResponseUsageFooter(summary:)`. It adapts to narrow widths and
supports text selection and accessibility. Summaries retain completion-time prices
when subsequent requests, model selections, or catalog updates occur.

Estimates price each model call independently, including cache writes and context
thresholds. Complete provider-reported costs take precedence; local inference is
free. Missing counters/rates and unsupported service tiers show unavailable cost.
Total-only usage can still show tokens without inventing input/output costs.

`ModelPickerPopover` accepts `supportedProviders` and optional `configureLocalModels` and `configureOrchestration` actions. Local and Remote filters precede provider filters. Filters narrow choices without opening setup. `selectModel` returns the chosen value so the host can select a ready connection or present setup. All supplied chat choices remain browsable beyond the recommendation list. `PickerProvider.chatProviders` supplies language-model presets. `ModelsProviderEditor(initialModel:onSaved:)` fixes setup to a selected model and reports its saved connection. `ModelPickerLabel` shares the compact composer display.

### Registered @ references

Hosts can opt into the shared composer's reference picker with a host-owned
`ChatMentionRegistry` and a `Binding<ChatMentionDraft>`. The existing string-draft
initializer stays available. Register plugins, artifacts, or entities using stable,
source-scoped IDs. Refreshing a source replaces its entries; unregister it on
account changes or removal. Invalid entries or duplicate IDs reject the entire
refresh with an actionable error and preserve the existing catalog. No global catalog or host discovery is involved.

```swift
let references = ChatMentionRegistry() // main actor; retain in host state
try references.register(source: "profiles", items: [
    ChatMentionItem(id: .init(source: "profiles", value: "reddit-profile-id"),
                    name: "Reddit", kind: .entity, detail: "Social profile")
])
try references.register(source: "proxies", items: [
    ChatMentionItem(id: .init(source: "proxies", value: "oxylabs-proxy-id"),
                    name: "Oxylabs", kind: .entity, detail: "Proxy")
])
// In a View with @State var draft = ChatMentionDraft() and @FocusState var focused:
FritzUI.ChatComposer(mentions: $draft, registry: references,
                     placeholder: "Message", canSend: !draft.text.isEmpty,
                     isResponding: false, isFocused: $focused,
                     send: { send(draft.text, draft.references) }, stop: {}) {
    modelControls
}
```

Type `@` at a word boundary and filter by name or detail. Use Up/Down and
Return/Tab to select, or click a result; Escape dismisses. Queries apply at the
caret, including in the middle of a draft, and exclude email addresses. The
picker displays the source to distinguish similarly named entries. A mention
with spaces in its name can be chosen by searching the start of its name.

`ChatMentionDraft` stores text and explicit selections together as a Codable
value. Each reference captures its stable item ID, display metadata and UTF-16
range. Persist the complete value per conversation. `updateText` shifts references
when preceding text changes and removes references edited internally. If repeated
identical text makes an edit location ambiguous, affected references become plain
text rather than risking a different entity identity. Deleting
or undoing a selection removes its reference; retyping or redoing plain text
does not recreate an identity. Ordinary typed `@Reddit` remains plain text.

On send, the host must validate IDs against its current account/catalog, resolve
permitted context or route actions, and persist the selected references with its
message if needed. Selection alone activates no plugin and grants no permissions.
Catalog removal does not silently change a saved selection. Keep secrets and
private entity payloads out of display metadata; resolve them in host code. This
API does not change the Fritz agent protocol or automatically send metadata to a
model. Fritz.app currently registers no built-in mention sources; embedding
hosts supply their own catalogs and send policy.

`ModelsProviderStore.modelStorage` supplies a shared observable `ModelStorage`
instance backed by the host's event stream and cancellation callback. Fritz uses
its private agent transport. `ModelStorageLocation(storage:)` renders the native
pop-up path control in Settings, stages selections, asks Move Models / Keep Existing
/ Cancel when needed, and presents native cancellable progress. Hosts can pass
a new `refreshID` to retry loading the location from a separate action.
`ModelStorageDestination(storage:)` shows a read-only destination and Change Folder button
in download/setup views. It uses the native openSettings action and sets
`settingsRequestID`; the host selects General, reveals its storage preference, and consumes the request
so ordinary Settings commands retain the selected page. `ModelProviderEditor` takes
an optional `modelStorage` instead of per-download directory/chooser parameters.
Hosts must implement durable default/location handling and relocation semantics;
Fritz's standalone implementation lives in `model_storage`. Existing installed
models continue to resolve through explicit saved per-model locations.

Targeted native-model setup uses the internal `LocalModelSetupSheet` with a native
details grid and fitted presentation sizing. Labels and values share leading
alignment, with consistent row spacing and content margins. It keeps records, the read-only
storage destination/Settings action, progress and error feedback in one content
flow. Generic and remote setup retain `ModelProviderEditor`; installation/save
state, cancellation and originating-chat selection remain in `ModelsProviderEditor`.
