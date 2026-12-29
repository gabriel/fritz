# Local models

[Back to README](../README.md) · [Browse the model catalog](https://getfritz.app/catalog#local)

Fritz runs local text chat with llama.cpp and Metal. You can download a model
and chat without an API key or an Ollama installation. To connect to a running
Ollama service, use [Remote Models](providers.md) even if it runs on this Mac.

## Download and install

1. Choose **Models → Local Models…** or click the memory percentage at the top right and choose **Local Models**.
   **File → New Local Model** opens the same list.
2. Choose **LLMs** for chat and **Runnable** to check the recommended RAM and
   Metal requirements against this Mac. Available memory and disk space can
   still affect installation and startup.
3. Select a model to expand it. Review its download source, size, memory
   recommendation and destination, then choose **Download**.
4. Choose **Use Model** to select it in the composer, or find it later under
   **Installed** in the chat model picker. Send a message to load it.

Downloads continue while Fritz is open. Click the disclosure arrow or press
Escape to collapse a row. A small progress bar stays in the row. Select it
again to see bytes, speed and estimated time remaining. Choose **Stop Download**
in the expanded row or its context menu. Restart in the same folder to resume.
Find licenses in **Settings → General → Licenses**.

### Mistral 5

Fritz can download [Mistral 5 Nano and Flash](https://mistral.ai/news/mistral-5)
from the Ollama registry and run their NemoChonk GGUFs directly in text mode.
The Q4_K_M downloads are about 53 GB for Nano and 232 GB for Flash. Check
**Runnable** and available disk space before downloading. Both models support
Low, High (default) and Max reasoning effort. **Automatic** fits the context
window to available memory, up to 262,144 tokens. A fixed budget can request
a larger window within the models’ 1M-token limit.

### Import from Hugging Face

In **Local Models**, choose **Import from Hugging Face**, paste a public model
repository URL or `owner/model`, and choose a single-file GGUF chat model.
Fritz downloads it to Model Storage, verifies the publisher's checksum, and
adds it to Local Models and the chat picker. Closing the sheet leaves the
download running. Reopen it to check progress or stop the download.

## Compare models

Local Models opens with **Local**, **List** and **Score** selected. Higher
scores come first. Hover over a score or expand a download to see the
evidence. Other model types have separate tasks and show a dash.

Qwen4 35B A3B uses the [Artificial Analysis Intelligence Index](https://artificialanalysis.ai/models/qwen4-35b-a3b)
of 24 at Xhigh for every build. The index describes the base model and uses
a different scale from the local scores below. Unsloth downloads include
both the main GGUF and its disk-backed lookup table. Keep both files in
the same directory.

**Popularity** shows the all-time [Hugging Face download count](https://huggingface.co/docs/hub/models-download-stats)
for a repository. Hover to see its name and the date the catalog collected
the count. Files from one repository share a total. Ollama listings and
other sources without a published count show a dash. Click **Popularity**
to see the most downloaded repositories first. It has no effect on Score.

A direct local score is the median quality for that GGUF across selected
[Kingy Local AI Scoreboard](https://kingy.ai/local-ai-scoreboard/) runs.
Kingy AI tests nine tasks three times each. Fritz compares the full file
hash and uses Mac results when available, then other consumer hardware.
The details show the tested files, machines and tokens per second. In short
windows, choose **Benchmarks** to see those results. Speed and hardware fit
have no effect on this score.

The expanded row identifies estimated scores. Fritz first looks for measured results on other
builds of the same model release, then the [Epoch AI ECI](https://epoch.ai/eci)
for the upstream model, subtracting 60 and limiting it to 0–100. The last
fallback starts at 50 for 4B parameters and changes by five points per
doubling or halving, within 25–70. Unknown size starts at 50.

When [chat checks](../evals/results/2026-12-14-local-models.md) exist for
this exact file, they contribute 30% of an estimate and its baseline
contributes 70%. Otherwise the baseline stands alone. The three checks cover
retaining details, revising an answer and doing time arithmetic. The two
file tasks have no effect on the order. These estimates are for browsing.
Small differences across builds or tests may not carry over to your tasks.

Choose **For This Mac** for up to three picks from different families. Each
meets the Mac’s memory and Metal requirements and passed all three chat
checks. The rest of the list includes other variants, untested downloads
and models above this Mac’s recommended memory. Within each fit category,
three passes come first, then two, unknown, one and zero. A completed chat
on the same chip and RAM breaks ties before release date.

- Switch to **Families** and expand a family, then a major version.
  For example, **Qwen → 4.x** lists the Qwen4 builds. You can collapse
  a single version or the entire family.
  Groups follow the order of their first match. Click the filter icon
  beside a family or choose it in the family menu to compare all its builds.
  **All Families** returns to the previous
  layout. **Filters → Expand All Families** reopens collapsed groups.
  **Pick a Random Model** expands another visible result. Selection alone
  never downloads weights or changes the active model.
- Click **Size** (total parameters), **Active** (parameters used per
  token), **Quant** (method) or **Variant** (grade) in **List**. In
  **Families**, choose one of these fields in the sort menu to show it
  in place of **Est. RAM**.
  **Download** sorts by bytes. Versions stay in model names. Use the sort
  menu for **Version** and for columns that don’t fit the window.
  Choose the same sort again to reverse it. Missing
  values appear last. Fritz remembers the view, collapsed groups, sort order
  and source across launches.
- **Local** shows Fritz-managed downloads. Select a model to see its source.
  Fritz runs GGUFs from Ollama and Hugging Face directly on your Mac.
- **Ollama** shows Ollama-sourced builds and Library listings. A matching Fritz
  variant replaces its Library listing. Control-click it for **Ollama Details**.
  Select a standalone listing for a summary, then choose **Ollama Details**
  for its installation status. **Install in Ollama** downloads the displayed
  variant into Ollama. Fritz shows the `:latest` tag when it has a local
  download, or the first downloadable tag otherwise.
- **Filters → Capabilities** requires every selected tag. The type controls
  narrow the list to LLMs, decision models, embeddings, speech or OCR.
  Use **Filters** for download status, **Runnable on This Mac** or
  **Abliterated**. Choose **Clear Filters** to reset them.

**Native tools** uses the model’s tool format. **Emulated tools** asks for
one structured action or answer at a time. The green **Verified tools** seal
means Fritz tested tool selection, arguments and result handling on those weights.
Other capabilities can come from the publisher or chat template. A Vision tag
can describe the original model even though Fritz runs local GGUFs in text mode.

**Unverified** means Fritz has no recorded pass for its separate streaming,
cancellation and shutdown check. You can still download the model and try it.
[Five local scenarios](../evals/results/2026-12-14-local-models.md) show how
individual downloads handled reminders, follow-ups and file actions on one Mac.

### Download size and memory

**Download** shows the file size. **Est. RAM** shows approximate weights plus
KV cache for the selected cache mode, rounded to the nearest half GiB. An
8-bit estimate has a `≅` prefix. Hover to see the reference token count used for
each estimate. The chat window can be larger or smaller, so actual cache memory
can vary. Compute buffers and other runtime allocations add memory. Where
the catalog identifies weights read from disk on demand, the estimate uses
the remaining weight size. Other rows without cache data, including Ollama
Library listings, estimate weight memory from download size when available.

### Verified on a Mac

In Local Models, search for a chip such as **M2 Pro**. For a matching chip
and memory size, **Test** shows the lowest estimated system memory available
during those runs in GiB. Expand the model to compare starting and lowest
values for each tested app and KV cache mode. A current memory warning takes
precedence over a historical test in the list.
The window size describes the allocated context. A chat can use fewer tokens.

For example, on a 32 GB M2 Pro with a 32,768-token window, Qwen4 35B-A3B
IQ3_XXS dipped to 3.38 GiB left in Fritz and 3.43 GiB in Hancho with the
standard cache. The 8-bit runs started with more room and dipped to 4.09 and
4.13 GiB respectively. These are historical measurements. An earlier startup
with 17.65 GiB available stopped when memory pressure rose. Other apps and
macOS can change how much room a new chat has.

## Context and memory

**Likely fits**, **Runnable** and the picks for this Mac check both the
published requirements and the estimated weights and cache at the reference
window. The catalog caps the model budget at 75% of physical RAM and leaves
2 GiB of available system memory in reserve. For Metal it also allows for
current allocations and reserves at least 4 GiB or a quarter of the recommended
working set, whichever is larger. The lower budget applies. This estimate
counts reclaimable file cache as available and treats private app memory
as occupied, even when macOS could page it out. Hover over the
fit label for the estimate. Returning to the window or choosing **Refresh
Catalog** updates the budget.

**Less context** means the reference window would use up the budget. Chat
can try a shorter window. **May fit** means closing other apps may make
room for the weights. **Low memory** means there is no budget left after
reserves or the weights alone would exhaust the Mac’s maximum model budget.
The loader measures the full allocation, including compute buffers, at startup.

**Context** shows the active context window and cache mode while a model
is loaded. Before loading it shows the model maximum and the previous
measured fit when available. An explicit **8-bit** preference appears
beside the counts. Hover over the counts for exact token limits.

With **Settings → Harness → Context Budget** set to **Automatic**, Fritz
starts with up to 32,768 tokens. It fits the weights, cache, state and compute
buffers to both Metal and available system memory. If needed, it can reduce
the processing batch, select 8-bit cache and search smaller windows down to
4,096 tokens or the model limit. It reserves at least 4 GiB or a quarter of
Metal’s recommended working set, whichever is larger, and 2 GiB of estimated
system memory. Those budgets overlap on Apple silicon.

Before generating a reply, llama.cpp measures the full prompt and output
allowance. If needed, Fritz tries a larger window up to 262,144 tokens or the
model limit. When the earlier tokens match and a temporary copy fits, the
worker keeps the weights and transfers the previous conversation state.
Otherwise it releases the old allocation and fits the full prompt again.
If the prompt still cannot fit, the existing automatic compaction setting
controls whether Fritz can summarize earlier turns. A fixed Context Budget
keeps the requested size up to the model limit. Stop and reload the model to
apply a changed budget.

Leave **8-bit Chat KV Cache** off in the expanded **Local Models** row to let
Fritz choose. Turning it on requests 8-bit whenever that model starts in chat.
Automatic selection leaves the saved choice alone. **Model Status** reports
the active cache and the last call’s speed. First text and tokens per second
include prompt processing and reasoning, and exclude loading. A long first
prompt can take much longer than a follow-up that reuses the earlier tokens.

If a safe allocation is unavailable, close other applications, choose a
smaller context or use a smaller model. Fritz stops local chat and releases
the worker when macOS reports warning or critical memory pressure. A partial
reply stays visible. If no text or tool activity was received and the
composer is untouched, the unanswered prompt returns to the draft.

### Example models

Inkling 2 Mini is available for local text chat under the Inkling family. The
IQ4_NL download uses Ollama's 17.63 GB GGUF weights. Fritz recommends 24 GB of RAM. The weights are
licensed under Apache 2.0. When Metal has less than 20 GiB of working-set space
available, Fritz keeps the model's first six layers' expert weights in CPU
memory to make room for its attention and compute buffers. Chat can select an
8-bit cache automatically on Macs with less memory.
Actual fit depends on context size, available memory, and other running apps.

**Qwen 4 35B-A3B** is available under **Local** for native text chat.
Fritz recommends 32 GB of unified memory for **IQ1_M** (20.42 GB) and
**IQ3_XXS** (27.92 GB). IQ1_M uses Qwen 4’s non-thinking chat mode.
IQ3_XXS includes an 11.52 GB lookup table that the runtime reads from SSD on
demand. Fritz recommends 64 GB for Ollama’s **Q4_K_M** build (36.08 GB).

The **Abliterated** filter includes Huihui Qwen3 4B Instruct 2507 and Nueva Tech Qwen3
8B v2, two variants modified to reduce refusals. The same filter is available
in the [web catalog](https://getfritz.app/catalog).

[Dolphin's publisher](https://huggingface.co/dphn/Dolphin3.0-Llama3.1-8B)
describes its models as steerable, with alignment controlled by your system
prompt. [Hermes 3](https://huggingface.co/NousResearch/Hermes-3-Llama-3.1-8B)
is another instruction-following and roleplay option. These descriptions come from
the publishers. Responses depend on the model and prompt.

| Model | Approximate download | Recommended RAM |
| --- | ---: | ---: |
| Dolphin 3.0 Llama 3.2 3B | 2.02 GB | 8 GB |
| Dolphin 3.0 Llama 3.1 8B | 4.92 GB | 16 GB |
| Hermes 3 Llama 3.1 8B | 4.92 GB | 16 GB |
| Mistral Nemo 12B Instruct | 7.48 GB | 24 GB |

## Storage and runtime

Choose **Settings → General → Model Storage** to set the folder for future
downloads. Fritz starts with `~/Models`. During setup,
**Change…** opens this preference. If the previous folder contains downloads,
choose **Move Models**, **Keep Existing**, or **Cancel**. Keep Existing preserves
those models at their saved locations. Move Models copies and verifies only
Fritz-managed catalog files, then updates their locations and removes the originals.
Unrelated files and models in other folders stay in place. Stop affected local
models and finish downloads before moving storage. A cancelled or interrupted copy
keeps the previous setting and originals. Retrying reuses verified completed copies.
If Fritz cannot remove the originals after a move, it reports the remaining copies.
In **Set Up Model**, use **Installed at** to copy the file path or reveal it in Finder.

Fritz pins catalog downloads to repository revisions or Ollama manifests, file
sizes and SHA-256 hashes. Listing models or sending a chat never starts a download.
Fritz creates the default folder only when you first download a model. Debug provider and
conversation databases remain separate. Fritz reports a storage error if it cannot
create or write the selected folder. `FRITZ_MODELS_DIR` overrides the default model
folder for tests or CLI use. A model's saved download folder takes precedence over that
default. Folder choices are stored in the profile's `model_locations.sqlite` database.
On follow-ups, the resident model can reuse the prompt and the previous reply
when their tokens match the new conversation exactly. If the chat template
changes the reply, Fritz can still reuse the matching prompt checkpoint.
Stopping the model releases both caches.

Chat GGUFs and decision artifacts are flat files in their selected folder. A model is
installed when its required files are present, regardless of size, checksum, or optional
metadata. Decision configuration uses the matching model filename with a `.json`
extension (for example, `laya-en.onnx` and `laya-en.json`). New downloads still validate
size and SHA-256 before atomic publication. Older model directories are not read or
migrated.

In a folder-attached thread, Fritz uses native function calls for GGUF templates
that reference tools. Otherwise Fritz asks llama.cpp for one schema-constrained
action or final answer per turn. It waits for a complete response before showing
an emulated answer or dispatching a call. Both modes use the same selected folder
permissions, cancellation, activity history and execution limits. No folder
means no folder actions. The app can separately supply other tools.

A template can accept tool definitions without reliably choosing a tool.
Use **Verified tools** to see models that passed a synthetic read and response
check. [Capability probes](agents/model-capabilities.md#capability-probes)
are independent of chat verification.

## Start a model in chat

Select an installed model and click **Send** or use the play button beside the
model picker to load it ahead of time. Chat and the Local API share one resident
language model. Changing the selection keeps it loaded. Starting another model
asks for confirmation. Cancelling keeps the running model and your draft.

**Stop Response** ends the turn and keeps the model loaded. If loading fails or
you stop during startup, your draft stays in the composer. The next load uses
the current context budget and KV cache settings.

## Model Status

The upper-right toolbar shows the share of physical memory that is free
or cached. Click the percentage to compare two categories in GiB.

- **Free and cached** includes unused memory and caches macOS can discard.
- **Pageable app memory** is in use. To reclaim it, macOS may need to
  compress data or move it to disk, which can slow down other apps.

On a 32 GiB Mac with 11.5 GiB free or cached and 7.75 GiB of pageable app
memory, the toolbar shows **36% free + cached**. The popover also shows
**60%** including pageable memory. Fritz's [budget for loading models](#context-and-memory)
excludes pageable app memory and keeps a reserve for other work.

While the popover is open, it refreshes pressure, wired and compressed
memory, swap used and swap traffic about once per second. These figures
cover the whole Mac. The model section lists its allocated buffers, usable
context, batch and microbatch sizes, and KV precision. Input includes
the reused prompt tokens. **Context remaining** subtracts the last input
and output from the window, before reserving room for the next reply.

When a local model is active, its short name appears first, as in **Inkling 2 · 36% free + cached**.
A green dot means a local model is loaded or running. An orange clock indicates
startup or shutdown when no other model is ready. The popover shows each
model’s full name and status, and estimated model weights when available.
You can open **Local Models** and **Remote Models**
from the popover even when no local models are running. In a project, choose
**Orchestration** to open **Project Settings**. Hover over **Context** in the
toolbar to see token usage when available. An ≈ marks an estimate.

Select a model in the popover to open **Model Status**. The dialog shows live
startup progress, KV cache usage, and Local API process details. Use **Stop** to
cancel startup or stop the model and its active chats. **Open in Finder**
reveals the installed file.

## Run a local model API

Fritz starts one loopback-only local API when the app opens, including when no models
are installed. Its address and process ID are in **Settings → Service**. Open
a Fritz model in **Local Models** to access its installed path, download, and
startup controls. **Start** makes the model available through the API and loads
it if needed. **Stop** releases that model for Chat and the API, leaving the
listener available. The last column in **Local Models** shows **Running**
while the API has loaded the model.

Local Models displays the last successful chat model inventory while checking
for changes. If an inventory check times out after ten seconds, make sure the
model storage folder is accessible and click **Retry** in Local Models.

Use **Start** to load a model for the Local API. The app's API returns HTTP 503
for inference requests to an unloaded model.

Fritz unloads the shared model and stops its listener when it quits. Changing or
deleting a connection unloads its previous API model. Decision inference
uses a separate harness.

For command-line use, `fritz local-models serve` listens on `127.0.0.1:11435` until
interrupted. Pass `--port` to choose another port or `--model MODEL_ID` to expose only
one installed model. The API supports `GET /api/tags`, `POST /api/chat`, and `POST
/api/generate`. Chat and generate accept text, `stream: false` for one JSON response, or
the default incremental NDJSON stream. `format: "json"` and `options.num_ctx` /
`num_predict` are supported up to 8,192 context tokens; temperature is fixed at zero.
Raw prompts, tool calls, and images are unsupported by this optional API. The listener
binds only to this Mac's loopback interface. Standalone CLI listeners load on request
and retain one model between requests.

## Refresh the catalog from source

Use sibling checkouts of Fritz and [model-catalog](https://github.com/gabriel/model-catalog).
From the Fritz root, run `mise setup` and then switch to the catalog repository
with the path to the runtime's pinned llama.cpp sources.

```sh
export FRITZ_LLAMA_SOURCE="$(mise where http:llama-cpp)"
cd ../model-catalog
```

Review and merge data changes in the catalog repository. Both sites publish
automatically. [Update the Fritz dependency](agents/model-capabilities.md#adopt-a-new-revision-in-fritz)
to change the native downloads shipped in an app.

### Hugging Face refresh

Run `mise exec -- python3 scripts/update-model-catalog.py` for models.dev and
Hugging Face, or add `--hugging-face` for the Hub alone. The Hub scan checks the
100 trending GGUF repositories for public text-generation and image-to-text chat
models created in the last 14 days. It tries one preferred single-file variant
per new repository. To add other releases or variants, pass one or more
`owner/repo` or `owner/repo:filename.gguf` arguments after `--hugging-face`.

Review the diff and run the cache estimator below. The refresh pins the revision,
file size, LFS SHA-256 and weight publication date. It checks a bounded GGUF
header against the pinned engine and requires a chat template. It skips split
files and gated repositories. Existing pins retain their verification status.
New pins start with `runtime_verified: false` regardless of Mac memory.
Only set this to true after verifying the full checksum and passing
Fritz's `tests/local_inference.py` with those exact weights and catalog settings.
This checks text inference, not output quality or tool support.

### Archived models

Use **Archived Models** in the Local Models toolbar to browse older downloads.
The web catalog has the same filter. Installing an archived model moves it
to the main list and chat picker on that Mac. Removing its weights moves it
back. The public website has no access to the Mac’s inventory.

Set `archived: true` on a local chat pin when a newer generation covers
its use and size. Keep distinct variants available, including small models
for constrained hardware. The flag changes discovery only. Retain the ID,
weight pin and metadata so saved chats can resolve it and users can reinstall it.

### Ollama refresh

Run `python3 scripts/update-model-catalog.py --ollama` to refresh the listings.
The refresh preserves curated release dates, publisher weights, and published
package tags by Ollama model ID. Use a
dated public release or publisher weight publication at the precision the
source supports. Record the evidence in `release_date_source_url`, and set
`release_date_basis` to `weight_publication` when citing the publisher's
weight history. Leave the fields absent when there is no reliable date.
To add native Ollama chat pins, run the following in the repository:

```sh
mise exec -- sh -c 'python3 scripts/update-model-catalog.py --ollama-native "$FRITZ_LLAMA_SOURCE"'
```

The importer scans each listing's reference variant. It pins unique, causal
single-file GGUFs with embedded chat templates, a recognized architecture and
quantization, and no external projector or adapter. Other variants remain
available through the Ollama service. Fritz keeps existing IDs and checksums
for saved connections. Mark an exact
pin `status: "unavailable"` when the bundled runtime cannot load that artifact.
This removes its native download and blocks inference, including imports with
the same SHA-256. The Ollama Library entry remains separate. Check the pin
again before restoring availability after an engine upgrade. Check the resulting diff
and smoke-test representative downloads on the bundled runtime.

To refresh missing or outdated KV cache estimates for pinned GGUFs, build the catalog estimator
on a Metal-capable Mac. Run this command from the Fritz root with the catalog checkout next to it.

```sh
mise exec -- python3 scripts/build-cache.py sh -c '
  cmake -S native -B "$FRITZ_SWIFT_BUILD/kv-estimator" -DFRITZ_LLAMA_SOURCE="$FRITZ_LLAMA_SOURCE" \
    -DCMAKE_OSX_SYSROOT="$(xcrun --sdk macosx --show-sdk-path)" &&
  cmake --build "$FRITZ_SWIFT_BUILD/kv-estimator" --target fritz_cache_estimate --parallel &&
  python3 ../model-catalog/scripts/update-model-catalog.py --estimate-kv-cache "$FRITZ_SWIFT_BUILD/kv-estimator/fritz_cache_estimate"
'
```

The estimator reads bounded GGUF prefixes and uses llama.cpp's no-allocation
memory measurement. It uses the pinned engine and records an 8-bit endpoint
when the engine reports a smaller cache with that mode.

The website uses standard cache precision and shows estimated GiB rounded up
to a tenth. The RAM filter uses the underlying byte count. A dash means no
cache measurement is available. Ollama Library listings have no fixed Fritz
runtime context. Their download size is shown separately.
