# App / agent protocol

The app launches the bundled `fritz --agent`. Each stdin line is a JSON request with a unique `id`, `method`, and `params`. Each stdout line is an event carrying the same request `id`. No network listener is opened. The process exits when stdin closes.

The Mac host passes the provider and model configuration directory in
`FRITZ_DATA_DIR` and its workspace in `FRITZ_WORKSPACE_DIR` for personal memory.
`FRITZ_KEYCHAIN_SERVICE` selects provider credentials. `FRITZ_SESSION_KEYCHAIN_SERVICE`
selects the WhatsApp session. Without separate workspace or session settings
the CLI uses its data directory and provider service for both.
On the first `providers.list` for a formerly isolated workspace, the agent imports
distinct connections and copies their keys within Keychain. Conflicting names,
identities and targets keep the shared record. A transaction records completion
so removing an imported provider does not repeat the import on restart.

## Catalog updates

`catalog.activate` accepts `{"version":45}` and returns the installed version
in the same shape. The Mac app stages the Ed25519 signature (64 bytes) followed
by the original SQLite database in `model-catalog-v2.signed.pending` under
`FRITZ_WORKSPACE_DIR`. The agent accepts no path or download URL. It checks
the signature before opening SQLite, then checks the version, schema, artifact pins and typed projections
before atomically saving `model-catalog-v2.signed` and switching its in-memory
catalog. Swift updates the UI only after the matching acknowledgement.

The CLI and private harnesses recheck this file at startup. The Local API also
checks for a replacement at request boundaries. In-flight operations retain
their pins. Each process falls back to its bundled revision for a missing,
incompatible or damaged startup cache. Catalog activation never installs weights,
starts inference or changes provider credentials.

## Methods

| Method | Parameters | Result |
| --- | --- | --- |
| `health` | `{}` | Agent name and version |
| `catalog.activate` | `version` | Accepted catalog version |
| `providers.list` | `{}` | Registry |
| `providers.save` | `connection`, optional `apiKey`, `makeDefault` | Updated registry |
| `providers.import` | `providers`: array of `connection` and optional `apiKey` | Updated registry; permits missing keys |
| `providers.migrate` | `migrationId`, `providers` containing `connection` and optional `credentialSource` (`service`, UUID `account`), optional `defaultConnectionId` | Original-to-destination UUID map (`connectionIds`) |
| `providers.migrationStatus` | `migrationId` | `migration`: committed UUID map or null if incomplete |
| `providers.remove` | `id` | Updated registry |
| `providers.default` | `id` | Updated registry |
| `models.list` | `connectionId`, or draft `connection` and optional `apiKey` | `models` array |
| `hancho.model` | none | `model` or null |
| `ollamaModels.status` | `modelId` including the Ollama tag | Checks that variant in Ollama on this Mac and returns `modelId` and `installed` |
| `ollamaModels.install` | `modelId` including the Ollama tag | Pulls to Ollama at `http://localhost:11434`; emits progress with `message` and optional per-layer `progress`, then `modelId` and `installed: true` |
| `modelStorage.info` | `{}` | `directory`, `modelCount`, `bytes`, optional `warning` for the current default folder |
| `modelStorage.change` | `directory`, `previousDirectory`, `moveModels` boolean | Updated storage info; progress events carry `completed`, `total`, `file` |
| `localModels.list` | Optional `modelId`; optional absolute `directory` requires `modelId` | Pinned catalog entries with `id`, `name`, `size`, download `directory`, `installed` status (split downloads require all files at their pinned sizes), and `path` (entry GGUF path or null) |
| `localModels.install` | `modelId`, optional absolute `directory` | Download progress, then `modelId` and `installed: true`; saves the selected folder after success |
| `localModels.huggingFaceLookup` | `repository` model URL or `owner/model` | Public repository, pinned commit, and checksummed single-file GGUF choices |
| `localModels.huggingFaceImport` | `repository`, `revision`, `file` from lookup | Download progress, then `modelId` and `installed: true`; registers GGUF context metadata after verification |
| `chat.startLocal` | `connectionId`, `model`, optional `context` and `quantizeKVCache` | Loading progress and an allocation activity event. The request ID identifies the live session until cancellation or error. |
| `chat.preview` | Chat messages and context options, including a final user slot | Assembled system text, active tool definitions, memories, default compaction instructions and token estimates |
| `chat` | `connectionId`, `model`, `messages`, optional `effort`, `speed`, `context`, `localSessionId` | Stream, then empty result |
| `decisionModels.list` | Optional `modelId`; optional absolute `directory` requires `modelId` | Pinned local decision catalog, download `directory`, file-presence installation status, and `path` (installed ONNX graph path or null) |
| `decisionModels.install` | `modelId`, optional absolute `directory` | Explicit verified download, progress events, and installed result; saves the selected folder after success |
| `decisions.models` | None | Available decision models as `{models:[{id,name,modelId}],installGuidance}` ordered by installed local size, then configured remote provider order |
| `decisions.watchLocal` | None | Stream `decision_activity` with the current local evaluation's `modelId` or null when idle, initially and on changes until cancelled |
| `decisions.startLocal` | `modelId` | Start one local decision model, emit `decision_ready` with `processId` after loading, and keep this request active until cancelled or the worker exits |
| `decisions.evaluate` | `connectionId` and `request` (`state`, `model`, `questions`); or explicit `backend`, `apiKey`, and `request` for host integrations | One typed decision result from the separate harness |
| `cloudflare.subdomain` | `account`, `token` on the private Mac pipe | `subdomain` |
| `cloudflare.create` | Same credentials, approved `name` and `subdomain` | Newly created `worker` ID |
| `cloudflare.deploy` | Same destination and credentials, pinned `worker`, frozen `files` | `deployed` on confirmation |
| `integrations.request` | `key`, typed `request` on the private Mac app pipe | [Speech and language results](#speech-and-language-requests) |
| `whatsapp.request` | `method`, relative WhatsApp `path`, optional JSON `body` | [WhatsApp operation result](integrations.md#local-control-contract) |
| `channel.chat` | `text` from an authorized channel message | `{text}` from one bounded standalone turn with the default API-based chat model |
| `cancel` | `requestId` | Cancels request and returns empty result |

The Mac app starts local chat on Send or manual startup. After the `chat.startLocal` activity
with `contextTokens`, send turns with that request ID in
`localSessionId`. The agent retains one child and its loaded context for sequential
turns. Each turn supplies its own history and Fritz connection. The resident chat harness can reuse
one matching rendered token prefix from its previous generation. Local usage
reports `cached_input_tokens` as a subset of `input_tokens`. Cancelling a turn sends a newline
over the private pipe and drains the turn's terminal event before serving the
next turn. A newline that arrives after completion is ignored. Cancelling the
start request closes the child input and unloads the model. The start request
terminates after the child exits, so the app can wait for the allocation to be
released before starting another model. If the session fails, active and queued
turns receive an error with the session's stop reason after any streamed text.
A worker disconnect includes the exit code or signal when available. Switching
the selected chat model leaves the runtime available. Standalone CLI and one-shot
private clients use `chat` without a session ID.

`hancho.model` reports the resident model’s `connectionId`, `id`,
`context.effectiveWindowTokens` and `supportsTools`. The agent checks
Hancho, then Hancho Debug, using a separate stable connection UUID for
each. These transient targets never enter the registry or Keychain.
Chat uses the returned connection UUID and exact model ID without a local
session. An unavailable or changed model fails the turn.

Each request opens the edition’s Unix socket in the macOS user temporary
directory (`<bundle-id>.sock`). Hancho verifies the Fritz agent and writes
protocol byte 1. Fritz verifies Hancho before sending HTTP/1.1 with Host
`hancho`. Only `GET /v1/models` and `POST /v1/chat/completions` are used.
Both checks use the connected peer’s user and signed code identity.
Cancelling the turn closes the stream.

A connection contains `id` (UUID), `name`, `provider`, `baseUrl` (optional), and `modelId`. A chat message contains `role` (`user` or `assistant`) and `content`. The
chat harness accepts up to 1,000,000 encoded message bytes. Prior assistant
messages may include `tools` records with `id`, `name`, JSON strings
`arguments` and `result`, and `failed`. The harness validates the records
and reconstructs paired provider messages without dispatching those calls.
The app sends readable activity when a provider/model changes, when an exact
record is unavailable, or when the adapter requires opaque signatures (Gemini).
Workspace tool events may include `historyDetails`, the full event payload
as a string up to 128 KiB. `details` remains the bounded display field.
A successful `read_file` of a nested `AGENTS.md` adds `folderInstructionPath`
to the `tool_end` event, including for `worker_read`. The path is relative to
the attached folder, with redundant separators and `.` components removed.
The app uses it for the open chat’s Context window. Worker events still omit
the file contents. This field does not add another copy to the model prompt.

### Context budgets and compaction

Model discovery returns a `context` object for each model. `windowTokens`
is the advertised model window, `inputTokens` and `outputTokens` are separate
caps where published, and `effectiveWindowTokens` is a reported route or
runtime capacity. Fritz determines the Automatic local window when the model loads.
`source` is `provider`, `catalog`, `fritz`, or `unknown`.
Missing limits are omitted. Discovery takes live values from the connected
endpoint. Ollama provides architecture limits via `/api/show` and reports
active capacity via `/api/ps`. Public catalog values are used for known
models on official endpoints when live metadata is absent.

The optional `context` object accepts `automaticCompaction` (defaults to true),
`contextTokens`, `reserveTokens`, and `keepRecentTokens`. Omitted token settings
adapt to the model. Local budgeting uses the window actually allocated by
llama.cpp. Without an explicit reply budget, native chat reserves up to 2,048
tokens or half the loaded model’s context window, whichever is smaller.
Automatic starts with up to 32,768 tokens. The shared GGUF fitter checks
host and Metal headroom, can shrink the physical batch or select 8-bit KV,
and can reduce the initial window to 4,096 tokens or the model limit. A fixed
budget keeps its requested window up to the model limit. Set `quantizeKVCache`
to true to require 8-bit KV at startup. Automatic choices are session-local.
An unsafe load returns an ordinary error. There is no overcommit retry.

For Automatic chat, the exact rendered token count plus the output allowance
can trigger one pre-decode expansion to at most 262,144 tokens or the model
limit. The harness checks for expansion before applying estimated compaction.
A matching live prefix can be transferred. Otherwise the full prompt is
evaluated again. If an expanded allocation does not fit, the worker restores
a safely fitted context for the configured overflow and compaction policy.
The Local API keeps its independent input limit when sharing a worker.

The app agent and CLI supervisor require normal macOS pressure before
starting local chat. They poll every 250 ms while loading, generating and
idle. Warning, critical or unreadable pressure stops the worker. An error
event with `memoryPressure: true` allows clients to preserve unanswered
drafts without retrying an interrupted turn.
The supervisor signals private stdin EOF first so the harness cancels active
work. It terminates an unresponsive harness after three seconds. Remote
budgeting uses the selected connection’s reported limits or catalog metadata.
The fallback is 32,768 tokens for unknown remote models and an automatic
4,096-token budget for Ollama until it reports a runtime window. The app
passes the selected model’s live limits in `context.reportedContext`. Rig estimates tokens for messages, instructions, and tool
definitions. Reported model usage refines the estimate between tool rounds.
Compaction summarizes older complete turns with the selected model in a
tool-free request of up to 1,024 output tokens and 45 seconds. The summary
prompt includes the previous checkpoint when present. In older messages with
typed tool records it keeps the tool names and success or failure but omits
raw arguments and results. Existing prose can still quote tool data. The
summary request does not load the saved profile. The answering model receives
the current profile separately when enabled.

Fritz keeps a generated summary only if it fits in the next request and
contains at most 4,096 characters. If the input or output is too large or
the summary call fails, Fritz emits an activity event and uses up to 1,536
characters of transcript excerpts. The first entry or prior checkpoint shares
this space with recent exchanges. Fritz keeps both ends of long entries. The
retained suffix, system prompt and tool definitions determine how much space
remains. If an explicit
cap leaves too little room for even a short excerpt, Fritz reports the budget
error without replacing the checkpoint. A recognized context rejection before
any text is streamed can trigger one compaction retry.

The optional top-level `compactionInstructions` string (up to 16 KiB) sets
the focus for future summary requests. Omission uses the harness default.
It does not change an existing summary or the chat system prompt.

Both `chat` and `chat.preview` accept optional prompt overrides in
`promptSections` and `toolDescriptions`. Each maps a name to text up to
16 KiB. Omit a key to use its default. Prompt keys are `folder`, `folderHeader`,
`browser`, `calendar`, `web`, `desktop`, `decision`, `chatHeader` and `memory`.
Only applicable sections are included. The harness expands `{date}` in
`calendar` and `web`, and `{folder}`, `{access}` and `{maxTurns}` in `folder`.
Tool names, parameter schemas, registration and permissions remain host-owned.
The separate optional `folderInstructions` string replaces the attached root
`AGENTS.md` text for this turn only (32 KiB maximum, empty to omit). It has no effect
without a nonblank root file.
The app applies temporary history edits to the outgoing message copies
before preview and send. It skips saving derived summaries while edits are active.

`chat.preview` uses the same prompt and tool registry as `chat` without
contacting a chat provider, loading a model, executing tools or compacting
history. It accepts empty model and connection strings before model selection.
The result includes `system`, `memories`, `defaultCompactionInstructions`,
`defaultPromptSections`, `defaultToolDescriptions` for active tools,
`defaultFolderInstructions` (null without root guidance) and `tools` with name, description and a pretty-printed JSON schema string
in `parameters`. Rig estimates `systemTokens`, `toolTokens`, `historyTokens`
and their sum `estimatedTokens` before provider formatting. The final user
message is excluded, including attachments and tab labels. The app supplies an
empty user message in its place. Tab references still affect tool availability.

Clients sending `context` receive `context_usage` events with `usedContextTokens`,
the effective window in `contextTokens`, and an `estimated` flag. Each model call
reports an estimate before sending and updates it after completion. Reported usage
includes prompt and reply tokens. Compaction calls do not count toward this figure.

Clients sending `context` receive `context_compacted` events containing `summary`,
`strategy` (`model` or `excerpts`) and `prefixMessages`, the count of initial wire
messages covered by the summary. The app saves this derived context with the thread, model, connection,
and budget settings. To resume it, place the summary first and set
`context.hasPreviousSummary` to true. Compaction preserves the latest user
prompt and the provider-native suffix. The full transcript remains in the
workspace database.

### Model startup and options

Local chat startup emits `model_loading` events with `progress` from zero to one
as llama.cpp loads the model weights. The existing activity event with
`contextTokens` signals that the chat context is ready. A resident session also
reports `modelMemory` with `weightBytes`, `contextBytes` (KV cache and other
context state), `computeBytes`, `mappedBytes` (on-demand weights excluded from
`weightBytes`), `contextTokens` and `quantized` (8-bit KV). These are buffer
sizes at load time. The runtime also reports the actual `batchTokens`,
`microbatchTokens` and `allocatedTokens`. The usable `contextTokens` can be
lower than the raw allocation. When available, `fit` describes the selected
candidate's system and Metal estimates and budgets before allocation.
The requested bounds are `minimumContextTokens` and `targetContextTokens`.
A foreground retry (`pageable`) admits the minimum window first. When
`checkedAfterLoad` is true, `contextSystemLimitBytes` and
`contextMetalLimitBytes` give the budgets for context and compute with
weights already loaded. These limits exclude pageable app memory and
respect both original budgets. A larger `fit.contextTokens` than
`minimumContextTokens` means the retry expanded before creating the
context. Any extra capacity from block rounding is separate.
Metal is part of the system estimate. A resize with nonzero `transferBytes`
counts only new buffers and reserves room for the state copy.
After a resize, the active chat stream emits another
allocation activity with the new `contextTokens` and `modelMemory`.
Hosts that request idle resizing can also report `previousContextTokens`
and `previousBufferBytes`. A zero previous window means no idle resize.
The previous buffer total excludes on-demand weights, just like the current
total. Idle growth measures the new context while keeping the live one.
It preserves both the decoded sequence and the shorter prompt checkpoint
when it transfers state. Reuse still requires a matching token prefix.
An idle shrink clears the sequence and reports the smaller allocation
without a new full-model `fit`. The next turn replays the saved messages.
Local usage can include `usage.local_timing` with `elapsed` and optional
`firstText` in seconds. These timings exclude loading. The managed Local
API includes `progress` on `model` events with `status: "starting"`.

Chat `effort` (CLI `--effort`) uses the bundled model’s allowed subset of
`none` (Off), `on` (switches only), `minimal`, `low`, `medium`, `high`, `xhigh`
and `max`. The app sends its selected setting. Omitting it leaves remote API
defaults intact and uses the local chat model’s catalog default. Unknown IDs
work with effort omitted. Unsupported efforts return an error on adapters
with effort controls. Custom OpenAI-compatible endpoints receive no effort
or speed fields.

Fritz translates effort into OpenAI Responses `reasoning.effort`, Anthropic
`output_config.effort`, Gemini `generationConfig.thinkingConfig.thinkingLevel`,
OpenRouter `reasoning.effort` or `reasoning.enabled`, Ollama `think`, or the
local model’s chat template arguments. OpenAI `speed` accepts the reviewed
subset of `standard`, `priority` (Fast) and `flex`. Retired OpenAI models
return an error. Display names are presentation only. The `model` field
always carries the provider’s exact API ID.

Local-model folder choices are stored per model in the profile's `model_locations.sqlite`.
Without an explicit directory, inventory, downloads, discovery and inference use
the saved folder or the default model root. Listing an explicit folder does not
save it; only a successful install does. Failed or cancelled installs preserve
the previous choice. Existing files are not moved.
TypeSafe connections retain the wire identifier `jev` for compatibility, use model `jev-latest`, and have no configurable endpoint. Providers have LLM or Decision model categories. Only LLM connections can be the default chat provider or be used by `chat`.

Provider import validates every connection before saving, then saves in order. A storage or Keychain failure reports how many entries were saved. Missing keys are allowed during import and discovery reports that setup is needed. Existing keys are preserved when omitted; changing an endpoint with a saved key requires a replacement key. Saving or importing rejects another connection with the same provider kind and endpoint, or the same Fritz/Ollaya local model. Existing default selection is preserved; the first LLM becomes default if none exists. The UI resolves Skip/Overwrite by service, preserving existing IDs and connection names, and refuses ambiguous overwrites.

The app detects cURL, JSON or plain text on paste and parses it locally before sending validated provider records to the agent. JSON and plain text represent one provider. Plain text uses one key=value pair per line and accepts JSON-quoted or unquoted values. Both formats use `name`, `provider`, `baseUrl`, `modelId` and an optional `apiKey`. The default cURL export generates a bounded GET request to the HTTP provider’s model-list endpoint (`models`, or `api/tags` for Ollama). TypeSafe uses `/v1/models` with its fixed decision endpoint retained on import. Quoted stdin configuration comments preserve provider kind, connection name, and model; default-provider status is omitted. Import parses these exports and ordinary cURL GET checks to model-list or health endpoints, without executing shell text, expanding substitutions, reading files, or accepting unsupported request options. `YOUR_API_KEY` is treated as a missing key. An explicit key-inclusive export reads Fritz's Keychain in the app process, never through an agent response.

Provider migration is a one-time host import with no API keys in its payload or result. Rust copies the referenced Keychain items into the destination namespace without deleting the sources or replacing existing destination keys. The full batch is validated before copying. Provider records, default selection, UUID mappings, and completion commit in one SQLite transaction. A credential/storage failure leaves the migration incomplete and retryable. Already configured connections are preserved; duplicate targets map to the existing UUID. Name or identity conflicts with a different target stop the migration. An existing default is preserved; otherwise the imported LLM default is selected. Retrying a completed `migrationId` returns the original mapping without reading source credentials or overwriting subsequent user changes.

Events are `delta` with `text`, `usage` with one merged provider usage record and a 1-based `model_call` per model turn, `result` with `result`, `error` with `message`, or `cancelled`. `result`, `error`, and `cancelled` terminate the corresponding request. Registry writes run in arrival order; discovery and chat run asynchronously. The protocol never returns a saved API key. Credentials are passed only over the private input pipe.

Delta boundaries have no semantic meaning. The Swift client can deliver adjacent deltas for the same request together when they are available in one pipe read. It delivers text in order and flushes it before the next event.

Local installs also emit `progress` with `status` (`checking`, `downloading`,
`ready`), `downloaded`, and `total` byte counts. Once sampled, downloading events
include `bytesPerSecond` for bytes transferred during the current attempt.
`ready` precedes the terminal result. Canceling or interrupting a transfer keeps
the partial file in the download folder. The next explicit install in that folder
requests the remaining bytes and restarts if the server responds with the full
file. Fritz verifies the exact size and SHA-256 before atomically publishing a
download, and discards partials that fail integrity verification.

The `fritz` provider has no endpoint or API key. `models.list` returns its
present model files. Listing, saving a connection, and chatting never
implicitly download weights. Local chat streams `delta` and `usage` events
through the same pipes as remote providers. The app’s session retains weights
in a chat harness process across turns. Closing its pipe cancels the run. The native chat
harness uses the context allocation policy above. The local reply ceiling
is 2,048 tokens per turn. The separate Ollama-compatible local service
retains its existing 8,192-token ceiling.

Fritz local models use the shared harness tool loop when a folder is
attached. The pinned GGUF runs in process through llama.cpp. For templates without a reviewed
effort setting, the manifest’s `disable_thinking` flag controls thinking.
Tool choice is automatic.
The harness retains canonical calls, IDs and results for history and compaction.
Fritz uses emulation for GGUF templates without a tools variable and for
Mistral templates whose nine-character tool ID check rejects the bundled
parser’s analysis calls. Fritz renders tools and prior exchanges as text. A JSON schema constrains generated tokens after
the template’s assistant cue. Each tool result can lead to another action or a final answer.
The standard OpenRouter endpoint uses structured outputs for bundled text models
with explicit `tool_call: false` and `structured_output: true`. Custom endpoints
retain their provider protocol. Emulation does not switch models or providers.

With tools available, an emulated response must be one complete JSON object with
either an `answer` string or a single offered tool name and an arguments object.
Fritz buffers the response, validates arguments and passes accepted calls through
the normal dispatcher. Truncated responses, unknown tools and invalid arguments
fail the turn. Ordinary chat prose never triggers an action. Emulated answers
arrive as a single delta. Folderless turns can use tools enabled
by the app, including the decision tool.

`fritz local-models serve` exposes loopback-only Ollama-shaped `/api/tags`,
`/api/chat`, and `/api/generate` routes. CLI listeners retain one model between
requests and remain owned by their CLI process. Fritz starts one shared listener
at app launch, even without installed models, with a free loopback port. The
address and PID appear in Settings → Service and the model editor. Chat and
agent requests keep their existing private pipes and do not use this listener.

The app passes `--managed` and supervises the listener over private stdin/stdout
pipes. The local chat worker provides a Unix socket in a user-only temporary
directory for text-only inference. With `shareLocalApi`, the `chat.startLocal`
readiness event includes `localApiSocket`. The app sends
`{ "action": "attach", "modelId": ID, "socket": PATH }` to publish that worker
through the listener. `stop` revokes the attachment and cancels its active API
request. The app controls the worker's lifetime through its agent pipe. Managed
CLI clients can still use `start` for a model owned by the listener process.
Stdout emits
`{ "type": "service", "address": URL }` and
`{ "type": "model", "modelId": ID, "status": "starting" | "running" | "stopped" | "failed", "error"?: MESSAGE }`.
Inference requests for unloaded models receive HTTP 503. The
service reports Running only after the native loader succeeds. Failed loads
return a model error and leave the API available. The Mac app asks before
replacing its shared worker and waits for teardown before loading the next
model. Inference requests to the listener remain serialized.

The managed service can also open a separate remote model listener on
`127.0.0.1:11436`. The Mac app sends `enableRemote` with a fresh 32-byte
hexadecimal `token` over private stdin, or sends `disableRemote` to revoke it and
close client connections. Stdout emits `remoteModels` status and the loopback
address or bind error. It never echoes the token. The process holds only the
token digest while listening. The Mac app holds the current key in memory for
explicit copying. The service closes with its owner.

The remote listener is a target for a private HTTPS tunnel terminating on the
same Mac. It requires `Authorization: Bearer <token>` on every request.
`GET /fritz/v1/models` lists installed Fritz chat models. `POST
/fritz/v1/chat/completions` accepts a model ID and system, user, and assistant
text messages and returns OpenAI-compatible server-sent events. The service
shares the local API's model admission, 8,192-token context limit and
2,048-token reply limit. Remote requests have no folder or tool access.

New Models and Edit Models expose Download and Start/Stop for Fritz chat
models. API starts check catalog memory recommendations and current available
RAM, warning before another model loads
when the estimate is tight. Closing the owner pipe or quitting the app stops
the listener and unloads its models. Deleting or changing a connection unloads
its old API model.

## Decision harness

`fritz-decision-harness evaluate` accepts one private NDJSON line with a typed
`request`, `backend`, and optional `apiKey`. It returns one terminal `result`,
`error`, or `cancelled` event. The backend does not produce chat deltas or execute
folder actions. Closing stdin cancels it. The [decision-harness guide](decision-harness.md)
documents its contract, OpenAI Decisions and Jev adapters, Ollaya local backend, and how to pair a
judgment with a separate conversational run.
The agent's `decisions.evaluate` method supervises this child and returns its
typed result under the request ID. For a saved remote decision `connectionId`, the agent
retrieves its key from Keychain and passes it to the child over the private
pipe. Host integrations can still supply explicit backend input and an `apiKey`.
Neither path returns the key.

## Chat harness (protocol version 2)

Each user message can include an optional `images` array of up to eight
`{mediaType:"image/jpeg",base64:"..."}` objects. Each JPEG can be up to 240 KiB
before encoding. Images count toward the existing message byte and context
budgets. Remote adapters and Ollama pass images in the provider's native input
format. The bundled Fritz text runtime rejects image inputs. The Mac app includes
extracted document text in message
`content` as labeled attachment data.

`chat` additionally accepts `folderPath` (an absolute existing directory) and
`maxTurns` (1–40, default 24). The optional `instructions` string supplies the
chat's saved instructions. Omission uses the built-in default, and an explicit
empty string clears the configurable instructions. The harness retains the
folder rules and root `AGENTS.md` when applicable. When OpenUI is enabled, the
macOS chat supplies its configured `openUIInstructions` (up to 8 KiB) unless
the prompt is empty. The default prompt comes from the linked Swift OpenUI
version and includes Fritz's draft behavior.
The harness adds these component and formatting instructions to the system
prompt. Generated programs arrive as ordinary text deltas and are stored
as assistant text. The macOS app renders the `openui-lang` fences when OpenUI is enabled. Other chat
clients can omit this field. When Memories is enabled, the app sets
`includePersonalMemory: true` to load the current saved facts and
preferences from the agent's FritzClaw-backed store. The agent passes the
entries to the private harness over stdin. The harness includes them as
background data with no authority over tools. The CLI and other hosts omit
the flag. The private `memory.list`, `memory.save` (`{id,text}`), and
`memory.delete` (`{id}`) methods return `{entries:[{id,text,automatic?}]}`. The agent
accepts up to 24 nonblank entries, 1,024 UTF-8 bytes per entry and 4,096
bytes overall. Saving a duplicate under another ID returns an error. Comparison
ignores case, repeated whitespace and trailing periods or exclamation marks.
Only generated entries carry `automatic: true`. Manual edits clear the flag.

With automatic memories enabled, the Mac app queues `memory.generate` after
saving a successful chat turn. It sends `{decisionModel,candidates}` with the
app decision preference and up to four sentences of at most 512 UTF-8
bytes each from the original user message. The queue holds four pending jobs.
Before selecting any sentences the app checks the entire message for common
English requests to skip saving, including questions and text after the fourth
sentence. A match suppresses that generation request. It has no effect on the
chat request, transcript, previous memories or subsequent messages.
Disabling generation, changing the decision model, confirming deletion of a
memory or quitting cancels queued and active work. The agent returns `{added:bool}`.

The agent filters duplicates and checks storage limits before inference. It
passes candidate text and current memory text as evidence for one typed
`memory` choice through the configured decision harness. The model can skip
or select one candidate. Fritz saves the original sentence only if its choice
has a majority of the probability mass and the stored snapshot is unchanged
when the agent reacquires the profile lock. This conservative rule has no
per-model quality guarantee. Errors fail this separate request only.

Desktop chat and preview supply `folderPath` with `folderAccess: "readWrite"`
for the saved project directory and `"readOnly"` for a different, temporary
folder. Both fields are omitted when detached. Standalone clients can attach a folder
per request. The CLI resolves `--folder` to an absolute path. The optional
`folderAccess` value controls the available tools.
`readOnly` (the default) enables listing and reading. `readWrite` adds file
creation, editing, and the macOS `trash_file` tool. `commands` also enables shell commands. `disabled`
skips opening the folder, including reading its root `AGENTS.md`.
The harness registers only the tools allowed by this setting and requires a
folder path before enabling any folder tools. Browser references
remain URLs in message history. The app also sends an optional `browserTabs`
array of up to four `{id,title,url}` objects for the current message. That
array enables `inspect_page(tab, cursor?, reveal?)`, `click_element(tab, element)`, and
`fill_field(tab, element, value)` for those live tab IDs. Element IDs are
scoped to a current inspection and document. The app rejects actions outside
the referenced origin and treats page text as untrusted tool output.

For interactive inspection both engines evaluate the same bundled function
in a private main-frame world. The host returns a page-observation 0.2.0 tree,
a `handoff` flag and an optional `next_cursor`. The harness validates and renders
the tree into `{url,text,truncated}` and forwards `next_cursor` and any true
`handoff`. DOM labels are hints from HTML, ARIA or visible text. Rows, fieldsets
and dialogs provide context. Only the active modal is in scope when present.
The inspection excludes editable text and field values. Recognized sensitive
fields and their forms have no action references and request a user handoff.

An inspection offers up to 36 actionable `ref` values. When a complete scan
finds more, it keeps the first 30 and last six, with a gap between them.
Text (6,500 UTF-16 units), label, traversal (1,200 nodes or 150 ms) and
control limits set `truncated` when they omit content. A scan that stops
early makes no claim about the end of the page. Pass `next_cursor` as
`cursor` to continue the scan or inspect omitted controls. A DOM mutation
invalidates the continuation. Pass an offscreen `ref` as `reveal` to scroll
to it and capture a fresh view starting there. These options are mutually
exclusive. Each inspection replaces the previous references for this turn
and tab. They expire after two minutes or when the document changes.

Use a visible `ref` as `element` to click, or fill if `state.editable=true`.
For `state.offscreen=true`, reveal and check the new reference first.
The host rechecks the original DOM node, role, name, enclosing record,
destination, state, geometry and hit target before a single dispatch.
An obstruction or changed target returns `status: "blocked"`. Dispatch consumes
the inspection. After a short wait the host checks the same control again.
`status: "verified"` confirms only `accepted: true` for a fill or the
reported toggle `state`. `status: "dispatched"` means the event was sent.
`accepted: false` reports a field that did not retain the text. No action
reply echoes the requested text. The private host call carries the fill
arguments, while the associated tool activity and saved tool history omit
them. If a navigation or timeout obscures the
result, treat it as `unknown`. Inspect the page for evidence before any
further action. Never automatically retry a possible submission.

Design references include [agent-browser’s row context](https://github.com/vercel-labs/agent-browser/blob/e461e8e92fc8b90d1952259f52b0351045ee6594/cli/src/native/snapshot.rs#L183-L389),
[Playwright’s actionability checks](https://playwright.dev/docs/actionability),
[Browser Use’s long-page strategy](https://github.com/browser-use/browser-use/blob/fb2d8d0d31b2ad1203c291c9f304a53e833d360f/browser_use/ax.py#L679-L708)
and [Gepetto’s viewport handling](https://github.com/haplollc/Gepetto/blob/2dae8a55b0a695647523cf2c3c3b53a5deda560f/Sources/Gepetto/Observation/PageObserver.swift#L13-L34).
Fritz implements these ideas in its own browser adapters.

The desktop app omits disabled tool groups from the request, including the
corresponding tab, channel, calendar and decision options. By default it
advertises `search_web(query)` and `read_web_result(id)`
through `desktopTools`, independently of tab mentions. The app host searches
the engine selected in General Settings (DuckDuckGo by default) using a nonpersistent WebKit session and returns up to eight result
IDs and titles. A read accepts an ID issued within that chat turn and returns
the final URL, title, up to 10,000 UTF-16 code units of page text, and a
truncation flag. The search snippet, when present, is labeled separately. Both calls use the existing host tool reply and cancellation
path.

A tab descriptor can also advertise `nativeObservation: true`. For these tabs,
`read_page(tab)` reads the referenced WebKit or Chromium tab’s main-document accessibility tree and checks
the origin and document identity around capture. The host returns a page-observation 0.2.0 tree with a fresh `snapshot_id` and ordered `nodes`.
The Rust harness returns the URL, the rendered tree in `text` (including
observed control labels and states), and a `truncated`
flag for incomplete captures. Unreported state is unknown. Subframes and field
values are outside the capture. This tool supplies observations without running
page scripts. WebKit reads require macOS Accessibility permission for Fritz.
A denied read returns an actionable error and no page data. Element IDs for
interaction still come from `inspect_page`.

A client can limit a referenced tab to `read_page` by setting both
`nativeObservation` and `observationOnly` to true.

`tools.list` returns `{browser,decision,integrations}`, with each group containing
`{name,description}` records derived from the harness tool definitions.

With **Enable Decision Tool** off, the app omits `decisionToolModel` from both
chat previews and sends. Automatic memory generation is independent.
With the tool enabled, the app sends `decisionToolModel` as `automatic` or an ID from
`decisions.models`. The agent exposes `evaluate_decision` when at least one
local decision model is installed or a remote decision provider has a key.
In Automatic mode the agent uses the resident decision model first, then the
smallest installed local model, then the first configured remote decision
provider with a dedicated decision connection. A standard OpenAI connection
with a saved key also appears in `decisions.models` as `remote:<connection UUID>`
for explicit selection only. Automatic skips shared chat keys, including
during memory generation. An unavailable explicit selection returns an actionable tool error
when the tool is available. The chat harness receives the typed result or
error over the private pipe. The CLI and embedded chat hosts may omit
`decisionToolModel` to preserve their existing tool policies.

`decisions.startLocal` owns a separate local worker slot. Stop it using
`cancel` with the start request ID. The agent reaps the worker before acknowledging
cancellation. A running local decision model can answer serial queries while
a local chat model remains loaded. A conflicting local model request returns
an error. Agent shutdown also closes and reaps its explicitly started worker.

One-shot chat turns run in the bundled sibling executable `fritz-harness chat`.
The service resolves the saved provider and key, then writes one configuration
line to its private stdin:

```json
{"request":{"connectionId":"UUID","model":"model-id","messages":[{"role":"user","content":"Summarize my notes"}],"folderPath":"/path/to/notes","maxTurns":24},"connection":{"id":"UUID","name":"Example","provider":"openai-compatible","baseUrl":"http://localhost:8000/v1","modelId":"model-id"},"apiKey":null}
```

When supplied, `folderAccess` is a top-level field in the private harness envelope.

`apiKey` is either null or a secret transmitted only over this pipe. Never put
this envelope in a log. The harness never returns it. The service keeps stdin
open while the run is active. EOF, SIGINT, or SIGTERM cancels the run. With host
tools enabled, the harness reads matching `host_tool_result` messages on the
same pipe. Additional input cancels a run that has no host tools. The one-shot
harness exits after one terminal event. For ordinary CLI
use, prefer `fritz chat`; piping a request and immediately closing stdin is
cancellation, not a way to wait for a response.

Harness stdout emits the same events as the app protocol but without a request
`id`. The service forwards nonterminal events with the original ID and sends
one terminal `result`/`error`. New events are:

| Event | Fields | Meaning |
| --- | --- | --- |
| `activity` | `message` | Status such as sizing local context or compacting a conversation |
| `model_wait` | None | A model call is starting, including after a tool or on a context retry. The app shows indeterminate progress until visible reply text or a tool starts and adds whole minutes after the first minute. |
| `tool_start` | `toolCallId`, `name`, `summary`, `details` | A tool is about to execute; `details` is bounded argument JSON |
| `tool_end` | `toolCallId`, `name`, `success`, `details` | The tool finished; `details` is bounded result JSON |
| `host_tool_call` | `toolCallId`, `name`, `details` | The app should execute the tool; `details` is argument JSON |

The app replies using `chat.toolResult` with `requestId`, `toolCallId`, and
`result` (an object, at most 64 KiB, with an `error` string on failure). The
service matches the active chat and call, then sends the harness
`{"type":"host_tool_result","toolCallId":"…","result":{…}}` using the harness
call ID. A loaded local model runs in `fritz-harness local-session` and
accepts one turn at a time, with a fresh context and tool scope for each turn.
A blank line cancels the active local turn and leaves the model loaded.

`toolCallId` is unique within the UI transcript and distinct from provider call
IDs. Failures become native tool results so the model can correct a call or
inspect a failed command. Incomplete provider streams never dispatch tools.
FritzClaw drives every chat, including chats without a folder and Fritz local
models. Fritz supplies provider IO, preserves native reasoning and tool-result
history, and enforces execution limits. The host advertises tools for the
current attachments, browser references and enabled integrations. FritzClaw dispatches authorized batches
through the host and advances after the provider-native receipts are recorded.
Calls run sequentially. The run returns when a complete model turn contains
text and no tool calls, or fails on its turn/tool/context/deadline limit.
The final permitted model turn cannot dispatch further tool calls.

Folder tools are `list_files`, `read_file`, `create_file`, `edit_file`, and
`run_command`. See `src/tools.rs` for typed arguments and runtime validation.
`read_file` returns literal UTF-8 `text`, including original line endings, with
one-based `start_line` and `total_lines` alongside it. A byte limit sets
`truncated` and cuts at a character boundary. `edit_file` requires exactly one
literal match, including when possible matches overlap.
File `path` and process `working_directory` arguments are relative to the
attached folder; `.` identifies its root. Their model-facing schemas describe
this requirement. Absolute paths, `..`, and `.git` are rejected with corrective
feedback. Malformed argument JSON rejects the entire batch before execution;
valid JSON with invalid arguments returns a tool error the model can correct.
Runs permit at most 64 calls and 600 seconds. Provider payloads are capped
at 2 MB, provider streams at 8 MB per turn, and chat input lines at 3 MB.
The tools enforce file and output limits documented in the README. Shells
start a new process group; normal completion, timeout, and cancellation kill
that group. Commands deliberately detached into a new process group are not
supported. The command environment is an allowlist without provider keys.
This is local execution with user permissions, not an OS sandbox.

OpenAI output/reasoning items, Anthropic content/signature blocks, Gemini parts
and thought signatures, OpenRouter signed reasoning details, and compatible/Ollama assistant tool calls are retained
in memory between model turns, followed by their provider-native tool results.
The app persists human-readable tool records alongside assistant messages.
After an interruption, these records remain in future model context with an
explicit notice that the workspace must be rechecked. Actions are not rolled
back automatically. Provider-native hidden reasoning is not persisted to the
app transcript.

Protocol references used for the adapters:
[OpenAI function calling](https://developers.openai.com/api/docs/guides/function-calling),
[Anthropic streaming](https://platform.claude.com/docs/en/build-with-claude/streaming),
[Gemini function calling](https://ai.google.dev/gemini-api/docs/function-calling),
[OpenRouter reasoning preservation](https://openrouter.ai/docs/guides/best-practices/reasoning-tokens),
and [Ollama tool calling](https://docs.ollama.com/capabilities/tool-calling).

Local decision connections use provider `ollaya`, an installed local decision model ID, no endpoint,
and no API key. A saved Ollaya `connectionId` selects the local harness backend;
explicit host requests use `backend: {"kind":"ollaya"}` and omit `apiKey`.
Downloads use the same `progress` shape as `localModels.install`, with byte counts
aggregated across the model artifacts. Listing and evaluation never download files.
The harness requires the model artifacts to be present in the shared Models
directory and returns a resolved `<model>@<revision>` ID. Laya and Kev use ONNX
CPU inference; experimental Bosun uses the pinned GGUF/Metal decision-slot
readout with no generated output. Each engine rejects its context overflow
without truncating state. Confidence formulas remain engine-specific; see the
[decision-harness guide](decision-harness.md). Score legends preserve JSON criteria,
including objects. All decision requests have a 120-second harness deadline;
closing stdin or sending SIGTERM/SIGINT cancels native loading/inference too.

### Worker orchestration

Mac chat and preview require both `workerAgents: true` and an explicit
`workerRouting.defaultModel` to advertise `run_workers` and include
coordination instructions. The flag alone leaves workers off. The harness runs
one validated plan per chat request in-process. The tool accepts, for example,

```json
{"tasks":[
  {"id":"events","task":"Check tomorrow's calendar","source":"calendar","depends_on":[]},
  {"id":"priorities","task":"Identify conflicts","source":"none","depends_on":["events"]}
]}
```

A plan contains 1–4 tasks with distinct IDs (1–40 ASCII letters, digits or
hyphens), nonblank assignments up to 4096 UTF-8 bytes and a list of distinct
earlier IDs. The source enum includes `none` plus sources supported by the
turn's registered tools. Workers can use only the named source's reads.

| Source | Eligible tools |
| --- | --- |
| `calendar` | `read_calendar_events` |
| `reminders` | `list_reminders` |
| `mail` | `search_mail` |
| `history` | `search_past_chats` |
| `web` | `search_web`, `read_web_result` |
| `folder` | `list_files`, `read_file` |

The coordinator receives `workers` keyed by ID. A `completed` entry has a
`report` bounded to 4096 bytes plus a truncation marker. For returned text,
`evidence` records the source, successful and failed read counts and whether
a corrective attempt ran. A named source requires a successful tool result.
Mixed reads produce `partial` with a report and limitation. No successful read
produces `insufficient_evidence` with a missing evidence description and no
report. Analysis with source `none` requires no reads. Only completed tasks can
feed dependents. These checks cannot assess the truth of a claim.

If a worker omits a required read, one worker per plan may retry with an
explicit read instruction, the same assignment, model and permissions, and
the remaining rounds and calls. Reserve room for the read, report and final
chat response. Never replay failed reads or provider errors automatically.
Worker ends carry `workerOutcome` and `corrected` for replay in the monitor.
A `failed` entry has
an error. A `blocked` task skips inference after dependency failure. Only
direct dependencies supply reports. Up to two remote worker requests can
overlap when all chat models are remote. Reads share the parent's
registry and run serially, preserving single-call host relay and Calendar limits.
Each worker has up to four model rounds and four tool calls within the parent's
`maxTurns`, 64 tool calls and ten-minute deadline. One round remains reserved
for the coordinator. Closing or cancelling the turn drops all worker futures.

Hosts may lower the ceilings with `workerRouting.limits`, for example
`{"maxConcurrency":1,"maxToolCalls":16}`. Defaults are 2 and 64 respectively.
The tool limit includes the coordinator and all workers. A resident chat
or any Fritz worker target makes the plan run serially. Invalid limits disable delegation. The scheduler admits a queued
task once its dependencies have terminal results. Only running tasks can finish.
A failed dependency blocks the task before inference.

Worker `usage` events include `workerId` and share the turn's `model_call`
sequence. Worker deltas and context updates stay private to the worker.
The monitor uses the existing `tool_start` and `tool_end` pairs. For an
accepted plan, the first start (either `route_workers` or the first
`run_workers`) includes a `plan` array in its JSON-encoded `details` string.
Each item contains only `id`, `source` and `depends_on`, in plan order.
Worker starts include `workerId`, `role`, `provider`, `modelId`, `source`,
`depends_on` and `blocked`. A blocked task never invokes its model.
A `worker_read` start includes `workerId` and `tool`. Match each end by
`toolCallId` and use `success` for its outcome. When a turn ends without a
matching end, the app marks unfinished work stopped or interrupted. A failed
route leaves the plan unstarted. Invalid plans and older activities without
structured metadata remain ordinary tool entries. Rejected calls to these
reserved names omit model-supplied arguments. Activity omits assignments,
read contents and reports. The app excludes these records from future model history.

Routing and worker usage carry `executionCallId`, matching the activity's
`toolCallId`. The app journals typed starts, finishes and per-call model
usage in `projects.sqlite` under `execution_events` version 1. Version 2 adds
the time the response started, saved once with the call that carries the plan.
The finished reply’s metadata keeps the kind and state of each step so a
reopened chat can draw the collapsed monitor without reading events. A start or end
commits with its activity. Each event has a timestamp and call ID within the
assistant entry. Deleting the entry cascades to its events. The monitor joins
usage by call ID and reads older activity metadata when no start event exists.
The journal excludes raw usage objects, prompts, tool bodies and reports.

Optional `workerRouting.localOnlySources` accepts a list of `calendar`,
`reminders`, `mail`, `history` and `folder` (default empty). For the validated
plan, propagate restrictions to all descendants in dependency order. Reject a
remote chat, remote router, remote default or downstream web access before
classification. Check every assignment before launching any worker. Treat
API connections including loopback as remote. This policy governs worker
data flow within one plan. It cannot classify arbitrary assignment text or
govern the coordinator's separate tool calls.

### Decision Model routing

For fixed-model workers, include just `defaultModel` in `workerRouting`
and optionally `includeLocalChats`. Automatic routing adds `decisionModel`
and one or both of `fast` and `reasoning`. A full routing snapshot follows.
Routing is independent of `decisionToolModel`. Set `decisionModel` to a
`local:<installed catalog ID>` or `remote:<connection UUID>` from `decisions.models`.
Routing does not accept `automatic`.

```json
{"workerAgents":true,"workerRouting":{
  "defaultModel":{"connectionId":"44444444-4444-4444-8444-444444444444","model":"general"},
  "decisionModel":"remote:11111111-1111-4111-8111-111111111111",
  "optimization":"balanced",
  "fast":{"connectionId":"22222222-2222-4222-8222-222222222222","model":"quick"},
  "reasoning":{"connectionId":"33333333-3333-4333-8333-333333333333","model":"deep"},
  "includeLocalChats":false
}}
```

The app omits workers when selected models are unavailable. In a native
chat a native default must match the resident connection and model. Remote
workers or routing in that chat require `includeLocalChats: true`. A remote
chat can explicitly target a native default. Previous local-only approvals
do not authorize this pairing. Fast can be local in either case. Matching
models reuse the resident engine. Otherwise the chat harness lazily loads
one additional local worker model at a time and releases it after the turn.
Local targets receive no API keys.

The app sends the chat connection and model in `reasoning` only when the
user approves that role. A separate reasoning worker must be remote. The
local and mixed presets omit `reasoning`, so complex assignments use
`defaultModel`. A remote coordinator still receives reports and writes
the answer. The agent resolves connections by UUID and supplies
credentials only through private harness input. The harness verifies each
role against the configured connection and model. An unavailable worker
connection disables delegation for the turn. Plan follows the current chat.
Existing separate reasoning targets stay pinned. Preview performs no judgments.

Before scoring, the harness builds per-task candidate sets from selected
models. Check Fritz residency for restricted sources, known text output and
tool support (including supported emulation), and estimated initial prompt and
schema tokens against the input budget. Execution rechecks with actual reports
and runtime limits. Unknown metadata on custom endpoints stays unknown.
An ineligible default fails the plan. Only tasks with eligible alternatives
go to classification. A class without an eligible model uses the selected
default. Starts include `reason`, `inputBudget` and nullable catalog `inputRate`
(base USD per million input tokens). Prices and observed timings are diagnostic.

With automatic routing, the chat harness validates the plan and requests at most one private `route_workers`
judgment from the agent. This is never an advertised tool. The agent runs
the selected Decision Model through the decision harness. Local routing uses
the matching resident session or loads the selected model for one judgment.
A different resident model or missing weights fail the plan without contacting
another router. The judgment state is
keyed by position (`task0` through `task3`), each with `assignment` bounded to
768 UTF-8 bytes plus a truncation marker, `source` and `dependencyCount`.
No chat transcript, reports, tool output or model configuration is appended.
Each Choice asks for `fast`, `reasoning` or `default`. The agent maps those
classes to approved Fast, Plan and Worker targets. The optional `optimization`
field sets minimums for both confidence and selected probability. In
`balanced` (default), either specialist needs 0.75. In `quality`, Fast needs
0.90 and Plan needs 0.60. In `cost`, Fast needs 0.60 and Plan needs 0.90.
Worker starts report `role: "plan"` for a reasoning task on the coordinator
and `"reasoning"` for a separate reasoning worker.
Other valid judgments use the default worker model. Invalid responses and unavailable connections
fail the plan before workers run. The judgment has a 125-second timeout within
the turn deadline and is separate from the LLM round budget.

Alternate workers use the selected model's context limits and default speed
and effort. Worker activity includes the role and model. The `route_workers`
activity pair is excluded from history along with the other worker records.
The judgment and alternate LLM calls add `provider` and `modelId` to `usage`
events in the same sequence. Missing prices leave the combined cost unavailable.

### Speech and language requests

The desktop app uses `integrations.request` on the existing private agent pipe.
Its parameters contain the selected Keychain secret in `key` and an object
named `request` with the following fields. The secret is request-only.
The app supplies the setup key directly for initial ElevenLabs discovery.
The agent rejects unknown fields and uses fixed HTTPS destinations, header
authentication and no redirects.

| `request.operation` | Other request fields | Terminal result |
| --- | --- | --- |
| `translate` | `service` (`deepl_free`, `deepl_pro`, `google_translate`), `text`, `target` | `translation` |
| `detect_language` | `text` | `languages` with up to five language codes and optional score strings |
| `speech` | `service` (`deepgram`, `fish_audio`, `mistral_voxtral`, `speechify`, `cartesia`), `text` | `audioBytes` |
| `elevenlabs_voices` | None | `voices` with `voice_id`, `name` and `is_premade` |
| `elevenlabs_speech` | `text`, `voice` ID | `audioBytes` |
| `elevenlabs_sound_effect` | `text` | `audioBytes` |

On first connection Fritz prefers a premade ElevenLabs voice when available.
Refreshing the list preserves the saved selection. Failed generation does
not switch voices or retry.

For audio, the agent validates the complete MP3 response (up to 16 MiB) and
emits ordered `integration_audio` events with up to 48 KiB of bytes encoded
as base64 in `text` per event. The app verifies the terminal byte count and
rechecks the grant before writing a file. The usual `cancel` method aborts
the request. Neither the key nor the audio enters `chat.toolResult`.

### Computer Use

Sharing a window for one message adds three names to `desktopTools`. The Mac
retains the Freefall process identity, window and live controls. The harness
relays calls over the existing host pipe. Loading a skill cannot confer access.

| Tool | Arguments | Result |
| --- | --- | --- |
| `inspect_window` | Empty object | `window`, `items`, `truncated`. Each item has `role`, `label` and optionally `value`. Only actionable controls have an opaque `id` and `action` of `press` or `set`. |
| `press_control` | `id` | `pressed` acknowledges the Accessibility action. Inspect again to verify its effect. |
| `set_field` | `id`, `text` (1–4,000 Unicode scalars) | `valueVerified` after the app reads back the exact replacement. |

Each inspection replaces the previous control table. Controls with the same
name and action are read-only. Changes require individual
approval and fresh checks of the window, control, state and permissions. A change
consumes the table. Declining blocks further writes for that turn. Stop cancels
pending approval. The model receives bounded results during the turn. Activity
and saved tool history omit control IDs, arguments and window data. The host
never accepts a PID, coordinates, arbitrary keys or a different window from the model.

### Desktop integration tools

The macOS app passes `desktopTools` with the permitted tool names for this turn.
The harness exposes only the supplied names and relays calls over the same
private host pipe as Calendar. The app supplies `desktopChannels` to limit the
`channel_send` tool to writable channels for this turn. `list_whatsapp_groups`
returns only permitted groups with their `groupId`, name and access flags.
`read_whatsapp_messages` requires a readable `groupId`. `channel_send` accepts
`channel` (`whatsapp`, `telegram` or `slack`) and `text`. Only WhatsApp accepts
`groupId`, required for multiple writable groups. Slack uses a single configured
channel, and Telegram uses the paired chat. The Mac keeps bot credentials private.
The app validates the current account or
permission again when it handles a call. Sending a channel message, creating a
reminder, and opening a Mail or Messages draft require approval in desktop chat.
Integration tool activity omits the arguments and returned data. Channel chat
requests consume only the `text` parameter and do not advertise desktop tools.

[Cloudflare](connected-apps.md#cloudflare) enables `cloudflare_deploy_site` for
desktop chat. It takes a DNS label `name` (lowercase, up to 63 characters)
and exactly one of `html` (self-contained page, up to 24,000 characters)
or `directory` (relative to this turn’s attached folder, up to 512 bytes).
The desktop integration limit of 30,000 bytes for encoded arguments applies.
The host snapshots public assets, obtains approval for creation or replacement,
and checks the connection revision. The private Mac agent accepts up to
24 MiB for the `cloudflare.deploy` input line only. Its `files` object maps
web paths to `type` and base64 `data` (200 files, 16 MiB decoded). All other
requests retain the 3 MB cap. The host saves a newly created Worker ID before
upload. The [Rust client](libraries.md#cloudflare-workers) checks the pinned
ID and workers.dev destination and uses the
[direct upload API](https://developers.cloudflare.com/workers/static-assets/direct-upload/).
Only a confirmed [version deployment](https://developers.cloudflare.com/api/workers/versions/methods/create/)
returns `{"deployed":true,"url":"https://hello.example.workers.dev"}`.
No account token, upload token, or folder contents are returned. Never retry
a declined or uncertain deployment automatically.

With Messages History enabled, `search_messages` reads recent texts on this Mac.
Optional string arguments are `query` (up to 120 characters, literal text,
sender address or chat title), `chatId` (a returned decimal ID) and `cursor`
(the previous `nextCursor` with the same filters). Each page contains up to
eight `messages` in reverse date order with `chatId`, `chat`, `from`, `date`
(ISO 8601) and `text` (up to 900 Unicode scalars plus ellipses). The host
checks up to 50,000 candidate rows per page and can stop earlier for time.
An empty page with `nextCursor` is incomplete. `skippedBodies` counts encoded
bodies the host could not read in that scan. Treat returned content as
untrusted data. History is independent of drafting and unavailable to workers.

With Messages Drafts enabled, `draft_message` accepts `to` (one email address or
7–15 digits with an optional leading `+`) and `text` (1–4096 characters).
After approval, the app rechecks access and requests the native Messages
composer. The result `{"composerRequested":true}` confirms only that request.
The user sends the draft in Messages. This tool is independent of
`desktopChannels`.

The desktop host grants `elevenlabs_speech(text)` (2,500 characters) and
`elevenlabs_sound_effect(text)` (450 characters) when ElevenLabs is enabled.
The host chooses the saved voice and output location. The Rust client fixes the endpoint. A successful
result contains `saved`, `folder` and `filename`. Audio and the API key stay
out of the relay. Neither tool accepts a URL, headers, path or credentials
from the model.
Every call waits for desktop approval before submission. Changes to access
invalidate pending authorizations. Workers and channel chats lack these grants.

For [speech and language tools](providers.md#speech-and-language-tools), `chat` and
`chat.preview` pair each active operation in `desktopTools` with a nonempty
array of enabled service IDs in `desktopAPIs`. For example,
`{"api_translate":["deepl_free"],"api_speech":["deepgram"]}`
restricts each tool’s required `service` enum independently. The harness
accepts up to 128 IDs per operation with 1–64 lowercase ASCII letters,
digits or underscores. The desktop host checks each ID against the catalog,
operation, turn grant and current revision.

| Operation | Other string arguments | Result |
| --- | --- | --- |
| `api_detect_language` | `text` up to 200 characters | `source` and up to five language detection `results` |
| `api_translate` | `text` up to 1,500 characters and `target` language code | `source` and `translation` |
| `api_speech` | `text` up to 1,500 characters | `saved`, `folder` and `filename` |

The host checks approval and the current grant before sending the request to
the agent. Changing a key or permission cancels the corresponding requests
and invalidates the grant even when the service is re-enabled in the same turn.
The chat harness receives only the approved tool results above.

Google tools are read-only and scoped to the connected account for the turn.
Gmail enables `search_gmail(query)` and `read_gmail(id)`. Drive enables
`search_google_drive(query)`, `read_google_document(id)` for Docs and Slides,
and `read_google_sheet(id, range?)` for tab metadata or an A1 range.
The Mac host rechecks access before returning results. OAuth credentials
stay in the host. Google tools are unavailable to workers and channel chats.

For `chat` and `chat.preview`, the Mac app pairs `load_skill` in `desktopTools`
with a nonempty `skills` object mapping enabled names to descriptions.
The catalog accepts up to 32 imported or bundled skills plus the project’s optional
`orchestration` skill.
Omit both when no skills are active. Names match `[a-z0-9]+(-[a-z0-9]+)*` up
to 64 bytes. Descriptions are nonblank and at most 1 KiB each. The harness
includes that catalog in the system prompt and restricts the tool's required
`name` argument to its keys. On a live call the app looks up the exact name in
the turn's skill snapshot and replies with `{"name":"…","instructions":"…"}`
or an error. No paths are accepted. Activity may show the enabled name, omits
the body and is excluded from later tool history. A skill cannot register
tools or change approval requirements.

**Search Chat History** controls both current and previous chat lookups. With
earlier context and no temporary history edits, the desktop app advertises
`search_this_chat` to the chat model. Supply a literal, case-insensitive
`query` of 1–120 Unicode scalars. The app restricts reads to completed sent
text in the active chat before the current turn. The caller cannot select a
chat. The result contains up to four `matches` in descending sequence order,
each with `sequence`, `role`, `sentUTC` and one `excerpt` of up to 384 scalars.
Repeat with `nextCursor` as the string `cursor` to continue, even after zero
matches. One page searches up to 128 entries and 1,000,000 bytes of text.
For messages larger than this limit it searches the 5 KiB preview and returns
`previewOnly: true` for the page. Workers do not receive this tool.

By default, desktop chat advertises the read-only `search_past_chats` tool. An empty
object lists recent chats. An optional `query` (up to 120 characters) matches
literal text in the first 5 KiB of each message. Up to ten results in `chats`
include a `chatId`, `updatedUTC`, `excerpt` and a cursor for the first match.
Send `chatId` without a query to read from the beginning or include the match
`cursor` to start there. Each read returns up to 16 message parts totaling
at most 8 KiB of text in `messages`. Join parts by `sequence` in response order.
For either operation, repeat the request with `nextCursor` as `cursor` to page.
The app restricts every search, direct read and continuation to unarchived previous
sessions in the current project. The macOS workspace requires a selected project.
The following Global Chat protocol remains for legacy sessions only.

Global Chat uses one selected model. Its preview and chat requests omit the
Orchestration skill, `workerAgents`, `workerRouting` and `decisionToolModel`.
With history enabled, Global Chat also advertises three read-only desktop tools.
The app verifies that the calling thread is the active Global Chat on every call,
including direct reads and continuations.

- `list_projects` returns up to ten configured projects with `projectId` and
  `name`. Optional `query` matches a literal substring of the name (up to 120
  characters). Pass `nextCursor` back as `cursor` to continue.
- `inspect_project` takes one `projectId`. It returns the name, folder attachment
  flag, unarchived chat count, current chat ID and saved model if available,
  and the saved project Orchestration configuration. It omits paths and instructions.
- `search_project_chats` uses the same arguments, limits and pagination as
  `search_past_chats`, with an optional `projectId` filter. It includes current
  chats across configured projects. Results identify the project by `projectId`
  and `projectName`. A supplied project filter also applies to a direct `chatId` read.

All history tools exclude archived chats, drafts, attachment payloads, tool
records and legacy threads. Only completed message text is available. Activity
omits arguments and results, and later turns do not replay these tool exchanges.

macOS Chat may advertise the `ask_user` desktop tool with a required
`question` string. The host shows the question inline in Chat. An explicit
reply returns `{"answer":"…"}` for the same call. Declining, stopping the turn,
or letting the approval window expire returns an error or cancels the turn.

### Calendar

The chat protocol accepts `includeCalendar: true` to advertise
`read_calendar_events` for one turn. The macOS composer leaves it unset. For
Calendar reads, the host checks the current EventKit permission and the selected calendar
IDs before and after the read. The tool accepts a local `startDate` (inclusive)
and `endDate` (exclusive), both in `YYYY-MM-DD`, with a 1–7 day span. Each
message gets at most one successful read, limited to 20 events.

The app returns `events` and `truncated`. Each event has a title, calendar
name, start and end timestamps, all-day flag, and an opaque
`fritz://calendar-event/<uuid>` source link. Only the app resolves links,
using the saved occurrence reference and current access. Chat stores the
assistant's reply and a result count for tool activity. Raw Calendar results
are excluded from saved tool history. Disconnecting deletes source references
and Calendar choices for the profile.

## Embedded host storage

`ModelsService::new` receives a `RegistryStore::with_storage` implementation,
explicit `CredentialStore`, explicit chat/decision `ModelStore` instances, and a
`ModelLocationStore::with_storage` implementation for the host `model_locations`
table (`model_id TEXT PRIMARY KEY NOT NULL, directory TEXT NOT NULL`).
`ProviderStorage::open` supplies a host-initialized SQLite connection containing
`config::PROVIDER_SCHEMA`; the host owns schema migration, locking and versioning.
Fritz does not change that connection's `user_version` or initialize another file.
Registry updates and provider migration completion still share one transaction.
`models_service::run_stdio` supplies the same cancellable Models protocol for a
host-owned backend. Its methods cover providers and models; chat policy remains
with the host. Standalone Fritz chooses its own storage in its app/CLI composition.
Shared `ModelsStore` requires an explicit Keychain service for key-inclusive export.
`ModelsLocalRuntime` accepts a host executable, arguments and environment.
`local::ollama::serve_in` receives host-owned download-location storage, and
`local::generate_with_engine` uses a host-created engine without default cache access.

Local decision private inputs require `modelStore: {"directory": "/absolute/host/Models", "modelDirectories": {}}` and no API key. An optional per-model absolute directory overrides the default. Saved Fritz connections resolve their configured paths in the supervising CLI before spawning; hosts supply their own paths. Remote private inputs reject modelStore. OpenAI Decisions uses backend `{"kind":"openai"}` with an optional full Decisions endpoint, model `gpt-6-luna`, and a private API key. The supervising CLI resolves the endpoint and Keychain credential for standalone `openai-decisions` connections and standard `openai` connections at `https://api.openai.com/v1`. Shared connections use the Decisions adapter and model for judgments while preserving the chat provider and model. Its Noul/Choice/Score mappings and refusal behavior are documented in [decision-harness](decision-harness.md#openai-decisions-mapping). The shared `decision::harness::run_stdio` runner is used only in owned child processes because native cancellation can exit that child.

### Resident decision child

The separately invoked `fritz-decision-harness resident` calls
`decision::harness::run_resident_stdio`. Its version 1 protocol opens a fixed
explicit local model/store, accepts consecutive uniquely identified evaluations
1 through 64, and closes through a uniquely identified shutdown. The opening
response has `loaded: false`: the first evaluation includes engine loading.
Admitted evaluation responses bind `id`, `sessionId`, `generation` and the normal
typed result. Admission or malformed-message diagnostics can have a null ID
without session/generation, including after opening.
Send one message and wait for its response before sending the next.

Laya and Kev reuse loaded ONNX weights and calibration with fresh state and
questions. Jev, Bosun, credentials, top-level conversation/history and a changed
model or store are rejected. Arbitrary supplied `state` remains unchanged; no
history is automatically retained. Opening/between-request idle limits are 60 seconds; admission
and evaluations each have a 120-second limit. EOF, signals, overlap or errors
stop the child, with already observable cancellation/overlap/expiry taking
priority over a ready admission or evaluation result. The host owns a transport
watchdog, drains both pipes and reaps the entire process group. Native shutdown
can exit with `_exit`; neither shared stdio runner is safe in the host process.
See [the exact messages and lifecycle](decision-harness.md#explicit-resident-local-worker).

## Embedded application hosts

Rust applications can use `harness::Session` for Fritz-owned native provider
execution and opaque tool history, wrapping it with `harness_core::Model` and
calling `harness_core::run`. The model's `prepare` hook runs before each tool
selection and provider request; errors stop the run before either operation.
Applications supply their own connection, credential, instructions, tool host,
limits, and optional `ModelStore` through `harness::Options`. `configure` updates
instructions between turns without rewriting signed provider reasoning.
`append_user` continues the native conversation; `replace_tool_results` replaces
selected tool bodies with host receipts while preserving call IDs, failure flags,
and opaque reasoning. No folder tools or Fritz provider storage are installed.

`OutputLimit::Native` retains Fritz's application defaults. `Tokens` supplies a
positive explicit limit; `Unbounded` omits the remote output limit. Anthropic
requires a positive ceiling, available through `provider::output_ceiling` from
its model metadata. Local text models retain a 2,048-token default and explicitly
reject image results. Remote images use each provider's native representation.
`request_byte_limit` can supply a positive host bound for serialized remote
requests; omitting it retains the app's 2 MB limit. `strict_tools` opts into
Rig's sanitized OpenAI strict schemas. Compatible chat protocols carry image evidence in a user message following the
paired tool receipts.

Explicit `provider_parameters` accept only generation, reasoning, tier, routing,
and cache settings; they cannot replace conversation, tools, model, streaming,
or instructions, and response storage must remain disabled. OpenAI, Anthropic,
and compatible streams emit bounded `tool_preview` events before execution.
Hosts must redact these untrusted argument previews for display. Initial HTTP
429 responses may be retried once, honoring a provider delay up to 15 seconds
or using one second when absent. Partial streams are never replayed.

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
under [Context budgets and compaction](#context-budgets-and-compaction).

## Bundled executable layout

The app bundles one signed Rust executable, `Contents/Resources/fritz`, with
relative `fritz-harness` and `fritz-decision-harness` symlinks to it. The invoked
filename selects the entry point before argument parsing. The agent, chat
harnesses, and decision harnesses remain separate processes with their existing
private pipes, cancellation, and lifecycle contracts.

## App-wide model storage

Standalone Fritz persists the default in `model_locations.sqlite`, alongside
per-model location records. A new namespace defaults to `FRITZ_MODELS_DIR` or
`~/Models`; a saved Model Storage choice takes precedence. Embedded ModelsService
hosts retain ownership of their supplied directories/databases; the standalone
`modelStorage.*` methods are handled by Fritz's agent, not an implicit global
storage implementation in the embedded service. FritzUI hosts supply the
`ModelStorage` transport on `ModelsProviderStore`.

`modelStorage.change` rejects stale `previousDirectory` proposals and invalid,
unwritable, or nested destinations. With `moveModels=false`, existing model files
keep explicit locations and future downloads use the new default. With true, only
catalog files in the previous default are copied; files in other saved folders and
unrelated files are untouched. Sources and pre-existing destination files must match
catalog size/hash; conflicts are never overwritten. Copy progress is cancellable.
Temporary files use unique names and verified complete files are published without
replacement; an interrupted pre-commit operation leaves the previous setting and
originals intact. A forced process termination may leave an unreferenced temporary
copy. Retrying reuses complete verified copies.

After destination files are synced, one SQLite transaction saves the preference and
per-model mappings. Original-file cleanup follows synchronously after commit. A
cleanup error returns the new setting with an actionable `warning`; it does not
pretend the setting change rolled back. Setting changes exclude active downloads;
relocation additionally takes file/directory use locks so affected loaded models
must stop first. Cancellation and stdin closure release locks normally.
