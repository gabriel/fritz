# Fritz model catalog

[catalog-v2.sqlite](https://github.com/gabriel/model-catalog/blob/main/Sources/ModelCatalog/catalog-v2.sqlite) is the source for Fritz's local download
manifests (`local_chat` and `local_decision`), fixed remote decision model IDs
(`remote_decision`), reviewed OpenAI chat capabilities, and supplemental remote
metadata and pricing. Swift loads the package resource and Rust embeds the
same revision. The catalog repository publishes both websites on merge.

Make data and importer changes in [gabriel/model-catalog](https://github.com/gabriel/model-catalog).
Increase `catalog_version` when changing data and update `generated_at` in UTC.
The importer does both. Use the [refresh instructions](../local-models.md#refresh-the-catalog-from-source)
to select Fritz's llama.cpp revision. Merging data publishes both web views and
signed native feeds independently of an application release. Existing model IDs
keep their artifact identity. Archive old entries and assign new IDs to new
weights. Review new runtime requirements against the [compatibility policy](https://github.com/gabriel/model-catalog/blob/main/native-v1.json)
before publishing a model that needs a newer engine, template or protocol.

## Upgrade the bundled fallback or the runtime

Update the full commit in `Cargo.toml`, `Package.swift` and the test dependency in
`website/package.json`. Resolve the workspace, both Swift packages, Xcode and the
website lockfile. Run `mise exec -- python3 scripts/check-catalog-pin.py` and
`mise setup`. CI verifies all the pins before testing. After merge, update Hancho's
Fritz dependency to adopt the same native chat selection and shared types.

## Verified hardware runs

Record completed local chats under `hardware_verifications` on the exact
`local_chat` pin. Include the tested file's `weights_sha256` so CI catches
stale results if the download changes. Group measurements by chip, installed
memory, date and allocated context. The first group supplies the short label.
FritzChatUI and the website show all groups in the model details. Hancho uses
the same views and the `fritz-gguf` chat catalog.

For each app and KV cache (`standard` or `q8_0`), use the completed run with
the lowest sampled available memory and pair it with that run's own starting
value. Round GiB to two decimals. The M2 Pro measurements used physical memory
minus internal, wired and compressor pages, adding back purgeable pages.
All included runs stayed at normal pressure without new swap-outs. Exclude
interrupted sessions. Keep results separate from runtime verification,
capability tests, RAM recommendations and live admission checks.

## Descriptions and reasoning

Each model needs a short description covering what distinguishes it. Local
Ollama pins inherit the library description unless the pin overrides it.
On remote models, set `description_source_url` to keep a curated description
through imports. Review the model card and exact template or adapter before
enabling a control. A reasoning tag, numeric token budget or generic support
for a field does not establish a set of usable effort levels.

For providers other than OpenAI and for local pins, mark one entry in
`reasoning_options` with a reviewed `default`. Use `type: effort` with ordered
`values` containing that default, or `type: toggle` with `none` or `on`.
A single level is fixed. Without a reviewed default Fritz sends no override.
The importer preserves reviewed options and strips unreviewed defaults.
Compare the preserved choices with provider changes at each refresh.
For Ollama, each reviewed option lists its `tags`, including `latest` for bare IDs.
Check the registry manifest’s renderer against [Ollama’s thinking controls](https://github.com/ollama/ollama/tree/main/model/renderers)
for each tag. Tags in one family can use different templates. Map `on` and
`none` to booleans, and avoid aliases for the same level.

* Check [Claude effort](https://platform.claude.com/docs/en/build-with-claude/effort),
  [Gemini thinking](https://ai.google.dev/gemini-api/docs/thinking) and
  [Ollama thinking](https://docs.ollama.com/capabilities/thinking).
* For [OpenRouter](https://openrouter.ai/api/v1/models), use the route’s
  `supported_efforts` and `default_effort`. For optional switches, follow
  `default_enabled` when published and otherwise start off. [Amazon Ergo](https://docs.aws.amazon.com/bedrock/latest/userguide/model-card-amazon-ergo-1-0-coding-tools.html)
  always reasons at fixed effort.
* Inspect the pinned GGUF’s Jinja template. Named levels use
  `reasoning_effort` unless `parameter` names a different template argument.
  Off disables thinking and supplies an explicit value only when the
  template requires `off_value`. Check the publisher for narrower guidance,
  such as [Swift Qwen4](https://huggingface.co/ukisai/Swift-Qwen4-35B-A3B#efficiency-across-reasoning-efforts).
  Preserve prior evaluation records as historical runs with their original
  settings. New downloads stay unverified until exercised.

## OpenAI capabilities

The `reviewed_openai` section defines OpenAI chat model names, reasoning
efforts, and selectable speeds. Discovery controls
which models the account can use. Catalog entries do not add connections or
grant model access, and do not apply to OpenAI-compatible endpoints or Decisions.

The schema has `schemaVersion: 1`, a positive catalog `revision`, a `reviewedAt`
date, and `models` keyed by exact API ID. Bump `revision` for content updates;
change `schemaVersion` for incompatible format changes. Each entry has
`displayName`, `status`, ordered `reasoningEfforts`, ordered `speeds`
(`standard`, `priority`, `flex`), `defaultReasoning`, and `defaultSpeed`.
`priority` is labeled Fast in the app. Defaults must belong to their capability
lists. `defaultReasoning` is required and null only when `reasoningEfforts` is
empty. Follow [OpenAI’s model documentation](https://developers.openai.com/api/docs/guides/reasoning)
for per-model defaults. The default speed is `standard`. Switching models resets
effort to the new default. Supported saved choices survive restoration and
refresh of the same selection.

Status is one of `active`, `deprecated`, or `retired`. Active entries are
recommended normally. Deprecated entries remain selectable and usable but are
excluded from automatic recommendations. Retired entries are excluded from
discovery and the chat picker, including manually configured choices; explicit
chat requests fail with an actionable retirement error. Keep retirement entries
in the catalog: deleting an entry instead makes its ID unknown and conservatively
selectable again. Status does not delete connections, transcripts, or preferences.
Newly reviewed entries also link to the official model documentation in `source`.
Established entries preserve the subset of options previously offered by Fritz;
verify documentation before expanding those options. Snapshot IDs and aliases
require their own entries rather than inheriting capabilities by name prefix.

To add a model, verify its official API documentation and processing-tier
availability, add the exact ID, and exercise both the picker and request body.
Keep IDs unchanged in requests and saved preferences. Provider-supplied friendly
names are preserved; raw GPT IDs get readable labels even without a catalog
entry. Unknown IDs can be selected and sent without optional reasoning or speed
parameters. Explicit unsupported parameters produce an error rather than being
silently discarded. Refreshing discovery updates metadata for saved selections.

## Supplemental metadata and pricing

The same file includes `model_info`: full provider/model metadata imported from
Models.dev, with USD-per-million-token prices and import provenance. Refresh it
in the catalog checkout with `mise exec -- python3 scripts/update-model-catalog.py` and review the diff.
This also discovers [Hugging Face GGUFs](../local-models.md#hugging-face-refresh). Imports preserve
`reviewed_openai`, previously recorded model IDs, curated release-date sources,
and the verified-model inventory. IDs missing from a refreshed feed are marked
`unlisted` for saved sessions. The next import clears that marker if the ID
returns. Curated `catalog_only` listings are maintained separately.
Imports never enable optional request parameters
or mark a model verified. The Rust request builder and Swift
controls use the same reviewed release. Provider APIs still determine which
models an account can use.

The Mac app uses `RemoteModelCatalog(workspace:agent:)`. It revalidates
`https://getfritz.app/catalog/v2.sqlite` at launch, when Models loads
and every six hours while the main window is open. The shared updater coalesces
requests, reuses verified ETags and throttles repeated checks for 15 minutes
after success or five minutes after a network failure. **Refresh Catalog** (⌘R)
in Local Models skips both delays and uses the same signed update path. Requests contain no
chat content, local file inventory or account credentials.

Swift verifies the Ed25519 signature before opening SQLite read-only, then checks
the schema, increasing version and typed projections. The Rust agent independently validates the staged release
before committing it. Both processes keep the last accepted release on failure.
See [the agent protocol](../protocol.md#catalog-updates). The standalone
`RemoteModelCatalog(cacheURL:session:)` API remains available to pricing clients.
Its unsigned supplemental feed cannot replace native manifests or request options.

The shared [catalog Worker](https://github.com/gabriel/model-catalog/tree/main/worker) serves the canonical catalog with a content-derived
ETag and conditional GET/HEAD. The HTML view at
[Catalog](https://getfritz.app/catalog) has separate Local and Remote views,
each with a flat list sorted by release date, newest first. Column sorting
applies across creators. The Local source filter starts selected. Clear it to
include Ollama. The website hides unlisted, restricted, deprecated, discontinued,
retired, and unavailable entries. Provider accounts can have different access.
Filter by creator or expand a model for its metadata.
The Released column links to the date source when recorded. Expanded catalog
rows link to reviewed publisher weights and Ollama package tags. The desktop
chat model list omits entries marked `catalog_only`, which covers API methods
outside the app's chat flow and restricted model listings. Dates reflect
published releases or publisher weight publication. Unknown dates sort last.
Local hardware filters use the visitor's RAM and Metal selections. Remote
filters use the published provider and capability metadata. Clients fetch
Fritz's catalog only. See [publishing and recovery](https://github.com/gabriel/model-catalog/blob/main/docs/publishing.md)
for the automatic deployment and live checks.

Use official docs as evidence, not model-name guesses or automatic paid probes.
Run `mise test`, `mise check`, UI snapshot comparisons, and the staged native
picker workflow when changing capabilities or presentation.


## Ollama listing identity

The desktop and website catalogs show the native model in place of a matching
standalone Ollama Library row. Ollama-backed pins identify the listing by the
repository basename. For a verified match from another source, set
`ollama_library_id` on the native pin to the exact `ollama_local` listing ID.
Check the reference model when making this association, since a family can
contain distinct checkpoints and sizes. The source listing supplies Ollama
metadata and details for the native row.

## Context limits

The catalog records the published model limit. Fritz measures how much
context fits when a local chat starts, using the selected cache format and
available Metal and system memory. The RAM estimate’s `kv_cache_estimate.tokens`
records a sample size independent of the chat window. New chat estimates use
up to 8,192 tokens and existing measurements keep their reference size.
For pinned GGUFs, use the publisher’s context limit or
the pinned repository’s GGUF metadata and record the source in
`limit.source_url`. Local decision models
record the usable input cap from their pinned configuration or Fritz runtime.
The website displays the published snapshot. Fritz refreshes provider-reported
limits through model discovery and leaves unreported limits unknown.

## Capability probes

The local chat inventory records template hints in `capabilities`. Native tools
means the GGUF template references tools and lacks the nine-character ID
check that rejects the bundled parser’s analysis calls. Templates with that
check and those without tool definitions use emulation.
Reasoning tags come from thinking or effort markers and Ollama metadata.
Coding is a name-based discovery hint. Publisher modality tags do not install
projectors or enable image input. The website and app combine selected filters
by intersection.

Run an offline probe against one installed pin. The probe hashes the weights
before loading them. Set `FRITZ_MODELS_DIR` to the folder with the pinned files
when using an isolated store. No provider account or real folder action is
needed. Review the report before importing into a sibling `model-catalog` checkout.

```sh
mise probe-capabilities qwen3-0.6b-q4_k_m > /tmp/fritz-probe.log
mise exec -- python3 ../model-catalog/scripts/update-model-catalog.py --capability-results /tmp/fritz-probe.log
```

The probe compares reasoning output with thinking enabled and disabled,
checks schema-constrained output, asks for a file by relative path and supplies
a synthetic result. It never dispatches a generated call. A failed reasoning
control check means the probe could not demonstrate both modes. It does not
establish whether the model can reason. Missing results are untested. Only
successful selection, argument and result checks together earn Verified tools.
Results are tied to the model ID, SHA-256 and tool mode. They do not mark
`runtime_verified` or establish general model quality. Remove stale results
when changing weights or the tool protocol. CI runs the protocol and importer
tests without downloading weights.
