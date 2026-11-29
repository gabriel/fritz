# Local models

[Back to README](../README.md)

## Download and install

Click the download icon at the top of **Settings → Models**, or choose **New Local
Model** from the **+** or **File** menu, to download a Fritz model from a selectable
list with Name, Type, Size / Status, and Hardware Requirements columns. Use the type
(LLM or Decision) and model-family capsules to combine filters; click a selected capsule
to remove it, or All to reset. The downloadable catalog contains LLMs and experimental
Laya, Kev and Bosun decision models; Jev remains a remote Decision Model. In New Models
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
licensed under Apache 2.0. The catalog advises
an 8-bit chat KV cache for this variant on Macs with 24–32 GB of unified memory.
Actual fit depends on context size, available memory, and other running apps.

In **Local Models**, select a chat model and open **Set Up Model** to change
**8-bit Chat KV Cache**. Fritz saves this preference for the selected model
and applies it the next time that model starts in chat. The **KV Cache** column
shows the selected mode and any hardware recommendation. When both cache modes
have run in Automatic, the column's help shows the last measured fit for each.

## Compare models

**Local Models** includes the families from [Ollama Local](https://ollama.com/search?c=local).
Ollama Library listings appear in model-family folders alongside any Fritz
variants. Search by name, family, description, or ID, or use the **Ollama
Capability** filter. The Description and Capabilities columns show information
from Ollama. For example, Ollama lists Vision for
Inkling 2 Mini, and Fritz uses its GGUF weights for local text chat.
Ollama Library rows show a local tag's download size and supported context.
Fritz uses `:latest` when it has a local download and otherwise uses the first
downloadable tag listed by Ollama. The RAM column estimates the model weights
from that tag's download size. Additional memory depends on Ollama's runtime and
context settings. Ollama manages its own KV cache.
Double-click an **Ollama Library** listing to see the model details and the
**Open on Ollama** action. Chat listings can be downloaded and selected from
the details sheet. Use **Set Up Model** on a Fritz variant to download its GGUF
to Model Storage.

Run `python3 scripts/update-model-catalog.py --ollama` to refresh the listings.

Click the **Score** column in Local Models or Download Local Model to sort by the
[Artificial Analysis Intelligence Index v5.0.1](https://artificialanalysis.ai/methodology/intelligence-benchmarking).
This independent index combines nine evaluations across knowledge, reasoning,
coding, and multi-step work. It uses some private test material, which limits
direct practice on those items. Scores are published results for the evaluated
model configurations. The downloadable GGUFs can perform differently due to
quantization, runtime, and context limits.

The catalog snapshot on November 21, 2026 includes
[Inkling 2 Mini (20)](https://artificialanalysis.ai/models/inkling-2-mini) and
[Qwen3.8 27B in non-reasoning mode (10)](https://artificialanalysis.ai/models/qwen3-8-27b).
Models without comparable results show a dash and stay below scored models
when sorting. Use the **Score** filter to show scored or unscored models, or
set a minimum score. New scores should use the same index version and identify
the tested configuration.

**Runnable on This Mac** checks installed RAM against the catalog's recommendation
and checks for a Metal device for models that require it. It estimates fit on
the hardware. Memory in use and disk space can still affect loading or installation.

## Storage and runtime

Fritz runs local chat through the Ollama helper staged inside the macOS app.
The helper starts on demand, binds to loopback, and disables Ollama cloud
features. The app's chat harness owns the helper for the selected chat model.
Fritz's Local API can also own a helper while it serves a loaded model.

Existing chat model IDs and saved files are preserved. On first use Fritz
registers their bytes with the helper from disk. This creates a local copy in
Ollama's content-addressed store under the Fritz profile, so first use may need
additional free disk space. The runtime reuses locally registered bytes on
subsequent starts. New **Import GGUF…** files use the same registration path.
Selecting, listing, or starting an installed model never pulls it from the network.

Fritz's own downloadable GGUFs and decision artifacts keep their existing
storage settings and checksum-verified downloads. The default is `~/Models/`.
`FRITZ_MODELS_DIR` can override this for the CLI or tests. A saved model folder
takes precedence. A user-imported GGUF stays in the folder where it was
selected. Library tags instead download directly into the profile's Ollama store.
Decision runtimes and their artifacts keep their existing format and storage.

In a folder-attached thread, a downloaded Fritz model can use the current folder actions
if its GGUF chat template and checkpoint support structured tool calls. The same action
and turn limits apply as for remote providers. In a conversation without a folder, local
models answer without actions.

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
current allocation. Starting a different model or handing it off between chat
and the Local API releases the previous allocation before loading.

## Run a local model API

Fritz starts one loopback-only local API when the app opens, including when no models
are installed. Its address and process ID are in **Settings → Service**. Open
a Fritz model in **Local Models** to access its installed path, download, and
startup controls. **Start** loads and retains the model's weights in the shared
API. **Stop** releases those weights while leaving the API available. The
**Status** column in **Local Models** shows **Running** while the API has loaded
the model.

Local Models displays the last successful chat model inventory while checking
for changes. If an inventory check times out after ten seconds, make sure the
model storage folder is accessible and click **Retry** in Local Models.

Use **Start** to load a model for the Local API. The app's API returns HTTP 503
for inference requests to an unloaded model.

Fritz unloads the API model and stops its listener when it quits. Changing or
deleting a connection unloads its previous API model. Chat and decision inference
use their own harnesses.

For command-line use, `fritz local-models serve` listens on `127.0.0.1:11435` until
interrupted. Pass `--port` to choose another port or `--model MODEL_ID` to expose only
one installed model. The API supports `GET /api/tags`, `POST /api/chat`, and `POST
/api/generate`. Chat and generate accept text, `stream: false` for one JSON response, or
the default incremental NDJSON stream. `format: "json"` and `options.num_ctx` /
`num_predict` are supported up to 8,192 context tokens; temperature is fixed at zero.
Raw prompts, tool calls, and images are unsupported by this optional API. The listener
binds only to this Mac's loopback interface. Standalone CLI listeners load on request
and retain one model between requests.
