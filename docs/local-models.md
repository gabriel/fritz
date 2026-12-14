# Local models

[Back to README](../README.md)

## Download and install

Click the download icon at the top of **Settings → Models**, or choose **New Local
Model** from the **+** or **File** menu, to download a Fritz model from a selectable
list with Name, Type, Size / Status, and Hardware Requirements columns. Use the type
(LLM or Decision) and model-family capsules to combine filters; click a selected capsule
to remove it, or All to reset. The downloadable catalog contains LLMs and experimental
Laya, Kev, Bosun, and PPLX Decider Flash decision models; Jev remains a remote Decision Model. In New Models
or Edit Models, selecting an uninstalled Fritz or Ollaya model shows **Download**, which
installs that model directly with progress and cancellation. Installed models have no
Download button. Where Download appears, **Download to** shows its folder; **Choose…**
selects a different folder for that model. Fritz remembers the folder after installation
and uses it for discovery and loading across launches. Other models keep their own
locations; choosing a folder does not move previously downloaded files. The download
catalog shows the selected model’s license, download progress, and installation status.
While a model downloads, Fritz shows the transfer speed and estimated time
remaining. Cancel stops the transfer and keeps the partial download. Start the
same download again in the same folder to resume. Once the model is installed,
add or edit a **Fritz** provider in **Settings → Models** and select it. Installed
models then become available in the chat model picker. Removing a provider leaves
downloaded weights available for reuse.

Inkling 2 Mini is available for local text chat under the Inkling family. The
IQ4_NL download uses Ollama's 17.63 GB GGUF weights. Fritz recommends 24 GB of RAM. The weights are
licensed under Apache 2.0. When Metal has less than 20 GiB of working-set space
available, Fritz keeps the model's first six layers' expert weights in CPU
memory to make room for its attention and compute buffers. The catalog advises
an 8-bit chat KV cache for this variant on Macs with 24–32 GB of unified memory.
Actual fit depends on context size, available memory, and other running apps.

In **Local Models**, select a chat model and open **Set Up Model** to change
**8-bit Chat KV Cache**. Fritz saves this preference for the selected model
and applies it the next time that model starts in chat. The **KV Cache** column
shows the selected mode and any hardware recommendation. When both cache modes
have run in Automatic, the column's help shows the last measured fit for each.

If even the minimum Automatic context exceeds the memory budget, chat asks
before loading. **Use 8-bit KV Cache** appears when the runtime can prepare that
cache mode. It saves the choice for the model and retries the memory check.
**Load Anyway** allows this startup to try the minimum context if the estimate
still exceeds the budget. Loading can slow down your Mac or fail, and Fritz
still stops the local chat worker if memory pressure becomes critical.

## Compare models

**Local Models** includes the families from [Ollama Local](https://ollama.com/search?c=local).
Ollama Library listings appear alongside Fritz variants in a single list. A
matching Fritz variant takes the place of its Library listing and exposes it
through **Ollama Details** in the row’s context menu.
Choose **Ollama** for Library listings and Fritz builds downloaded from Ollama.
Choose **Local** for all Fritz-managed models, including builds sourced from
Ollama. Search by name, family,
description, or ID, or use the model type buttons above the list. To filter
Ollama results by capability, Control-click the table and choose **Filter
Models** → **Ollama Capability**. Click a column header to sort and click it again to
reverse the order.
Model Details shows the listing description and capabilities
from Ollama. For example, Ollama lists Vision for
Inkling 2 Mini, and Fritz uses its GGUF weights for local text chat.
Ollama Library rows show a local tag's download size and supported context.
Fritz uses `:latest` when it has a local download and otherwise uses the first
downloadable tag listed by Ollama. **Est. RAM** shows approximate weights plus
KV cache for the selected cache mode, rounded to the nearest half GiB. An
8-bit estimate has a `≅` prefix. Chat estimates use the Automatic target, or the model maximum
when no smaller target is set. Hover for the reference token count and available cache
estimates. Compute buffers and other runtime allocations add memory. Where
the catalog identifies weights read from disk on demand, the estimate uses
the remaining weight size. Other rows without cache data, including Ollama
Library listings, estimate weight memory from download size when available.
Double-click an **Ollama Library** listing to check whether the displayed variant
is installed in Ollama and to download it if needed. Use **Set Up Model** on a
Fritz variant to download it to Model Storage for native text inference.

**Qwen 4 35B-A3B** is available under **Local** for native text chat.
Fritz recommends 32 GB of unified memory for **IQ1_M** (20.42 GB) and
**IQ3_XXS** (27.92 GB). IQ1_M uses Qwen 4’s non-thinking chat mode.
IQ3_XXS includes an 11.52 GB lookup table that the runtime reads from SSD on
demand. Both start with an 8,192-token Automatic context target. Fritz recommends
64 GB for Ollama’s **Q4_K_M** build (36.08 GB).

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
`tests/local_inference.py` with those exact weights and catalog settings.
This checks text inference, not output quality or tool support.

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
available through the Ollama service. Existing pins stay available by their
original ID and checksum. Check the resulting diff and smoke-test representative
downloads on the bundled runtime.

To refresh missing or outdated KV cache estimates for pinned GGUFs, build the catalog estimator
on a Metal-capable Mac and run it against the catalog:

```sh
mise exec -- python3 scripts/build-cache.py sh -c '
  cmake -S native -B "$FRITZ_SWIFT_BUILD/kv-estimator" -DFRITZ_LLAMA_SOURCE="$FRITZ_LLAMA_SOURCE" \
    -DCMAKE_OSX_SYSROOT="$(xcrun --sdk macosx --show-sdk-path)" &&
  cmake --build "$FRITZ_SWIFT_BUILD/kv-estimator" --target fritz_cache_estimate --parallel &&
  python3 scripts/update-model-catalog.py --estimate-kv-cache "$FRITZ_SWIFT_BUILD/kv-estimator/fritz_cache_estimate"
'
```

The estimator reads bounded GGUF prefixes and uses llama.cpp's no-allocation
memory measurement. It uses the pinned engine and records an 8-bit endpoint
when the engine reports a smaller cache with that mode.

The website uses standard cache precision and shows estimated GiB rounded up
to a tenth. The RAM filter uses the underlying byte count. A dash means no
cache measurement is available for the default context. Ollama Library
listings have no fixed Fritz runtime context. Their download size is shown
separately.

**Runnable on This Mac** checks installed RAM against the catalog's recommendation
and checks for a Metal device for models that require it. It estimates fit on
the hardware. Memory in use and disk space can still affect loading or installation.

## Storage and runtime

Downloads are pinned to repository revisions or Ollama manifests, file sizes,
and SHA-256 hashes. Models run
inside the per-chat Rust harness using llama.cpp and Metal, without Ollama or a
local HTTP service. No API key is needed. Listing models or sending a chat never starts
a download. By default, weights live under `~/Models/` in both regular and Debug apps.
Fritz creates that folder only when you first download a model. Debug provider and
conversation databases remain separate. Fritz reports a storage error if it cannot
create or write the selected folder. `FRITZ_MODELS_DIR` overrides the default model
folder for tests or CLI use. A model's saved download folder takes precedence over that
default. Folder choices are stored in the profile's `model_locations.sqlite` database.
The resident chat model can reuse an exact token prefix on a follow-up. The
cache is in memory and is released when the chat model stops.

Chat GGUFs and decision artifacts are flat files in their selected folder. A model is
installed when its required files are present, regardless of size, checksum, or optional
metadata. Decision configuration uses the matching model filename with a `.json`
extension (for example, `laya-en.onnx` and `laya-en.json`). New downloads still validate
size and SHA-256 before atomic publication. Older model directories are not read or
migrated. The provider editor shows the installed model file's path and **Open in
Finder** reveals it. Download and local API actions sit beside their status information.
The native runtime's licenses ship in the app; each model's license is linked in the
download sheet. Memory recommendations are estimates. Local chat supports an 8,192-token
context and up to 2,048 output tokens per model turn.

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

Select an installed Fritz model, write a message, and click **Send**. Fritz loads
the model before sending the message. You can also use the play button to load
the model ahead of time. Any chat using that model can send through the same
loaded runtime. Each chat keeps its own history and project access.
**Stop Response** stops the turn and keeps the model loaded. The model’s **Stop**
control releases it. The next load uses the current Context Budget and KV
cache settings. If loading fails or you stop during startup, your draft stays in
the composer.

Fritz keeps one local language model loaded across chats and the app’s Local API.
Switching chats or projects and changing a chat’s model selection keep the
current allocation. **Start** and **Send** ask for confirmation if they need
to replace the running model. The confirmation names both models. Cancel
keeps the running model and the draft. Chat and the Local API reuse the same
allocation when using the same model.

## Run a local model API

Fritz starts one loopback-only local API when the app opens, including when no models
are installed. Its address and process ID are in **Settings → Service**. Open
a Fritz model in **Local Models** to access its installed path, download, and
startup controls. **Start** makes the model available through the API and loads
it if needed. **Stop** releases that model for Chat and the API, leaving the
listener available. The
**Status** column in **Local Models** shows **Running** while the API has loaded
the model.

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
