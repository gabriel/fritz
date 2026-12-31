# Using decision models

[Back to README](../README.md)

## Decisions in chat

Open **Settings → Tools** for the chat decision tool.
In a project, click the memory percentage at the top right and choose
**Orchestration** to open [**Project Settings**](chat.md#projects). When Orchestration is off,
the branching arrow in the model picker opens the same form.
[Automatic memories](chat.md#automatic-memories)
remain a separate preference.

In **Settings → Tools**, turn on **Enable Decision Tool** to show the **Chat Decision Model** picker. The tool starts
off. Turning it off keeps your
model choice and removes the tool from subsequent chat requests. The Decision
Model switch in Chat Context controls the same setting.

Once you enable the tool and install a local model or configure a remote
decision provider with a key, tool-capable chat models can call
`evaluate_decision` for a probability, a choice among named options, or a score
over ordered levels.

In **Settings → Tools**, leave **Automatic** selected to use the running
local decision model first, then the smallest installed local decision model,
then the first dedicated remote decision connection. Shared OpenAI chat
connections require explicit selection. Remote decision providers
receive the evidence supplied to the tool.

The picker lists all supported decision models. Choose an installed local model
or a configured remote connection to use it immediately. A download icon opens
local setup, and a plus icon opens remote setup. Completing setup selects the
model. Canceling leaves your previous choice in place. If a selected model
becomes unavailable, set it up again, choose another model, or switch back to
Automatic.

The same selection applies to [automatic memories](chat.md#automatic-memories)
when enabled in **Settings → Memory**. Fritz sends candidate sentences and
saved memories to the decision model after a successful reply. This works
even when the chat tool is off.

You can also download a decision model from **Local Models** or add a decision
provider in **Remote Models**. Both catalogs have a **Decision Models** filter.

To keep local weights loaded, open the installed decision model in **Local
Models** and click **Start**. A local chat model and one local decision model can
run side by side. Stop the decision model before starting another one. A
different explicit remote selection can still be used while local decision
weights are loaded. With no local decision model running, a selected local
model loads for the duration of each judgment. Open **Model Status** at the
top right to see local decision models alongside local chat models. A model
loaded for one judgment disappears when its process exits.

## Worker routing

In **New Project** or **Project Settings**, expand **Models** to change the
Plan, Worker, Fast and Decision models. With Orchestration enabled, click
the model names in the composer to open the four pickers directly. Choosing
a Decision Model for routing leaves the chat decision tool unchanged.

Use **Preset** in either form or the composer’s **Orchestration Models**
sheet to fill the roles. Choose **Custom** to keep the current choices and
edit them individually. In New Project and Project Settings, **Custom** shows
the **Provider** picker. In the composer, choose a provider through **Plan Model**.

Provider presets suggest these models.

| Provider | Plan | Worker | Fast |
| --- | --- | --- | --- |
| OpenAI | GPT-6.3 Astra | GPT-6.2 Sol | GPT-6 Luna |
| Anthropic or OpenRouter | Claude Opus 5.6 | Claude Sonnet 5.6 | Claude Sonnet 5.6 |
| Google (Gemini) | Gemini 4 Carbon | Gemini Helium | Gemini 3.8 Flash |

If a connection or the bundled catalog doesn't list Claude Opus 5.6 or Sonnet 5.6,
Fritz suggests the 5.5 version.

Fritz previews these defaults before setup. Once connected, Worker and Fast
suggestions use the same connection as Plan. If a suggested Worker is
unavailable, Fritz uses Plan. If Fast is unavailable, it shares Worker.
For other providers, Fritz suggests Plan for Worker and can suggest a
tool-capable Fast model based on available catalog pricing.

For standard OpenAI connections, Luna handles decisions through OpenAI
Decisions and Fast tasks through the chat API. Other providers can use
a compatible local or remote Decision Model. Review the selection before
saving the project.

For the following presets, install a chat model in **Local Models** first.

| Preset | Plan | Worker | Fast | Decision |
| --- | --- | --- | --- | --- |
| Muse Glimmer | Installed Muse Glimmer | Same as Plan | Off | Off |
| Qwen4 | Installed Qwen4 | Same as Plan | Off | Off |
| Local | Local chat model | Same as Plan | Off | Off |
| Local with Routing | Local chat model | Same as Plan | Smallest installed chat model | Installed local router |
| Remote Plan + Local Workers | Connected remote model | Local chat model | Local when routing | Local when installed |

Fritz keeps the selected local Plan or Worker when it fits the preset. Otherwise it
suggests an installed Muse Glimmer for Worker, then Qwen4, then the largest
installed chat model. With several versions of one installed, it suggests the
largest and skips abliterated versions. For a remote Plan, Fritz prefers the current connection and its recommended planning
model. The remote provider receives your messages, shared context and worker
reports and writes the final answer. Complex delegated tasks stay with the
local Worker. Local-only sources still require a local Plan.

**Local with Routing** requires a local Decision Model. The mixed preset
uses one fixed local worker if no local Decision Model is available. When
routing, Fritz prefers an installed PPLX Decider Flash and selects Fast by
download size. Fast can share Worker. A distinct Fast model may require
additional memory while the local Plan model is loaded.

Review the editable choices before saving. Applying a preset keeps source
restrictions. **Create Project** or **Save** applies the preset and enables
delegation when the required models are available. If a selected worker fails, Fritz reports the failure
without retrying it on the remote planner.

| Role | Responsibility |
| --- | --- |
| Plan Model | Plans the work, handles complex checks and writes the final answer |
| Decision Model | Classifies delegated tasks in one batch per plan |
| Worker Model | Handles general or uncertain tasks and tasks without an eligible specialist |
| Fast Model | Handles routine lookups, extraction, formatting and short summaries |

Changing **Plan Model** in **Project Settings** updates the project’s current and future chats.
With **Enable Orchestration** on, saving the project applies planning,
routing and worker access together. Fast can share the Worker Model.
If the required models are missing, planning remains available. Finish
model setup and save again to enable delegation. The chat decision tool
can stay off or use a different connection.

Existing projects keep their saved behavior until edited. Saving with
orchestration enabled replaces a separate complex-task model with the
Plan Model and uses automatic routing when available.

For example, ask Fritz to delegate extracting dates from notes and comparing
the dates for conflicts. The original chat model plans the tasks and writes
the answer. Expand activity to see which model handled each worker. A direct
reply skips the routing call.

With routing on, one judgment per plan receives the first 768 UTF-8 bytes of each
assignment, a truncation marker if needed, its source category and its
dependency count. Assignments can contain private details. The selected worker
providers receive the full assignments, declared dependency reports and data
from each worker’s enabled source. Extra requests can increase latency and cost.
A local router classifies on this Mac. Fast can use a local or remote chat
model. A matching local worker reuses the resident chat model. **Advanced → Include Local Chats** is required for any routing in a
Fritz-managed local chat. If the selected local model is already running,
Fritz reuses it. Stop a different running decision model before routing locally.

Fritz checks the default and alternatives for location, known text and tool
support and estimated input size. A task with no eligible specialist uses the
default directly. An ineligible default stops the plan. Custom endpoints with
unknown capabilities can still fail during execution. Hover over a
task in the monitor to see why Fritz selected its model.

New projects use a 75% threshold for both Fast and complex tasks. Both the
probability of the chosen class and the Decision Model’s confidence must
meet the threshold. Otherwise Fritz uses Worker. Existing projects retain
their saved routing thresholds.

Actual classification accuracy can vary. A missing connection or a failed
judgment stops delegation. Choose an available model in **Models** and save
the project to restore routing. See the
[synthetic routing comparison](../evals/results/2026-12-17-worker-routing.md)
for examples of low confidence and role selection.

## OpenAI Decisions

In **Remote Models**, set up **OpenAI** once. Choose **GPT-6 Luna**
(`gpt-6-luna`) in **Settings → Tools** for the Decision Tool or **Project Settings** for worker routing.
Fritz uses the same Keychain entry for chat and the beta Decisions API.
Your account needs access to Decisions. Choosing Luna for decisions leaves
the chat model unchanged. Only standard OpenAI connections at
`https://api.openai.com/v1` share credentials. Existing standalone OpenAI
Decisions connections remain available with their original keys and selections.

`decisions.evaluate` and
`fritz decide --connection <name-or-id>` use the existing typed state/questions
contract: Noul maps to a predicate probability, Choice to named options, and Score to
ordered levels. A refused question fails the request explicitly.
Fritz supplies JSON state as text evidence; this adapter does
not accept image attachments. See the [decision-harness guide](decision-harness.md) for
mappings and limits.

## TypeSafe

In **Remote Models**, click **+**, filter **Provider** by **System1**, and add
**TypeSafe** with a TypeSafe API key. **Jev** (`jev-latest`) is its decision model.
Fritz stores the key in Keychain and shows TypeSafe alongside LLM providers; Jev never
appears in the chat model picker or becomes the default chat provider. Its separate
private-pipe harness accepts Choice, Score, and Noul questions and returns validated
answers with probabilities. The agent exposes this runtime through `decisions.evaluate`.

## Experimental local models

For offline decisions, open **Local Models**, filter **Model Type** to **Decision Models**,
and download **Laya English (Experimental)** (about 850 MB) or
**Kev 1.0 4B (Experimental)** (9.49 GB, 32 GB RAM recommended). Fritz bundles the Ollaya Rust runtime and runs Laya and Kev on CPU
inside its decision harness; no Ollaya installation or server is needed. The same local
provider also includes **Bosun 3.1 0.6B F16 (Experimental)**, a 1.21 GB download using
Fritz's bundled llama.cpp Metal runtime. Bosun returns learned decision-slot
probabilities with a 2,048-token rendered-prompt limit; it does not generate chat
replies. Its catalog RAM floor is provisional, and workflow quality and 24 GB pairing
remain unqualified. Weights download only when explicitly requested. File presence
determines installation; new downloads are checked before publication. Local decisions
are separate from chat, with a 120-second request limit and explicit errors for state
exceeding the model context.

**PPLX Decider Flash v1.2 (Q8_0)** is a 5.16 GB download from Perplexity's pinned
GGUF release. Fritz uses Metal for local text-only Noul, Choice, and Score
judgments with a 4,096-token combined state and question budget. Install it in
**Local Models**, then choose it in **Settings → Tools**. **Start** keeps it
loaded for successive judgments. The catalog recommends 12 GiB of system RAM.

## CLI

The CLI uses the same provider and harness:

```sh
fritz decision-models list
fritz decision-models install laya-en
fritz add-provider --name 'Local decisions' --provider ollaya --model laya-en
fritz decide --connection 'Local decisions' request.json
```

`request.json` contains `model`, `state`, and typed `questions`, for example:

```json
{"model":"laya-en","state":{"message":"Remind me tomorrow to call Sam"},"questions":{"reminder":{"type":"noul","instructions":"Is the user asking to create a reminder?"}}}
```

Use `-` (the default filename) to read JSON from stdin. The model is loaded for each
request; expect seconds of cold-start latency. The initial reminder-routing quality gate
did **not** pass; use this experimental backend for explicit evaluation, not automatic
reminder actions. See the [evaluation results](agents/local-decision-evaluation.md)
before designing a policy around its probabilities. The [local model
comparison](local-browser-pairing.md) records frozen selection measurements and their
limits. See [decision-harness architecture](decision-harness.md) and the [personal
assistant plan](personal-assistant-plan.md).

## Resident worker

Hosts can explicitly start the bundled `fritz-decision-harness resident` for serial
Laya, Kev, or PPLX Decider Flash decisions using a versioned private pipe. It reuses weights with fresh request
state, has bounded lifetime and requires host-owned process-group cleanup. It does not
change the standalone `fritz decide` command. The app manages its own resident
worker and loads weights before reporting readiness. See [messages and
lifecycle](decision-harness.md#explicit-resident-local-worker).

To install the compact experimental engine explicitly, use `fritz decision-models
install bosun-v3.1-0.6b-f16`, then add an Ollaya connection with that model ID. It
remains separate from the default chat provider.
