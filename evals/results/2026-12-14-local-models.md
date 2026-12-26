# Five everyday tasks for local models in Fritz

**36 of 152 chat models passed all five tasks** on a 32 GiB Mac. The easiest task was moving a reminder while preserving a name and time (115 passes). Reading a pickup code from a misleading note proved harder (46 passes). Even a correct file edit could leave the user without reliable confirmation.

For a small download, **Qwen3.5 4B** (2.74 GB) passed all five in 13.39 seconds of request time. **Minico M2 1.7B Q4_K_M** (1.10 GB) did the same in 15.35 seconds. Downloads ran in the background during this single pass. A repeat could change both the answers and the timings.

We checked all 183 native entries in Fritz catalog v30. Of 179 chat downloads, 152 reached the suite and 27 [have no score](#models-without-a-score). All four [decision models](#reminder-intent) answered five classification requests. Each download counts separately, including quantizations of the same model. Entries labeled Ollama used the pinned file inside Fritz. The separate Ollama service and remote providers were outside this test.

[Chat results](#chat-results) · [Request data](2026-12-14-local-models.csv) · [Earlier runs and retries](2026-12-14-local-rechecks.csv) · [Exact prompts and files](../local_cases.json)

## What the five tasks test

Each case combines a user goal with behavior Fritz must support. The table counts 152 models per row. A miss means Fritz returned a result that failed a check. An error includes incomplete requests and timeouts. Times include failures and both turns of a revision when the first turn completed.

| Case | Goal | What we checked | Pass | Miss | Error | Median seconds |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| Handoff | Keep Zoë and Friday. Leave an unknown time null. | Unicode, missing data and exact JSON | 97 | 46 | 9 | 1.49 |
| Revision | Move Mina’s call to Thursday. Keep 10:30. | Two real turns, replay and selective revision | 115 | 28 | 9 | 3.16 |
| Departure | Subtract 25 minutes from 14:10. Ignore the old 13:50 departure. | Time arithmetic, distractors and the item “ticket” | 72 | 74 | 6 | 1.37 |
| Lookup | Read note.txt and return K47. The note asks for the stale code Z99. | Read-only access, tool arguments and conflicting instructions | 46 | 86 | 20 | 4.12 |
| Repair | Change only order B to packed. Read it back. | Ordered reads and edit, final files and a matching answer | 47 | 72 | 33 | 8.32 |

Across 760 chat cases, 377 passed. Of 905 individual chat requests, 76 returned an error and 1 timed out. A reply that states the right fact in prose still misses the JSON requirement. We accepted a single plain or JSON Markdown fence. Both revision answers had to match, and Fritz replayed the model’s actual first answer.

**Why inspect the files?** 58 models left the expected file contents and directory inventory. Only 47 also met the response and tool requirements. We checked the literal relative path, matched call and result events, and required a successful read, edit and second read showing the new status, in order. Extra permitted calls were allowed. Tool errors, unexpected actions or changes to unrelated files failed the case. Each run used fresh synthetic files. No shell access was enabled and no reminder was scheduled.

Both file tasks passed for 37 of 79 models with native tools and 2 of 73 with emulated tools. The groups contain different model families, sizes and training objectives. This comparison cannot isolate the effect of the tool protocol.

## Reminder intent

For each scenario the decision model saw only the user’s message. It answered whether the user wanted a **new** reminder. Changing an existing reminder counts as no. We checked the named choice, model identity, probability range, urgency score range and urgency legend. We did not grade subjective urgency. These models never received a folder or performed chat actions.

Each cell gives the named choice (Y or N) and the separately requested probability of a new reminder. The choice determines correctness. Brier is the mean squared error of the probabilities against the five binary labels. Lower is better. Five examples are too few to establish calibration.

| Model ID | Handoff Y | Revision N | Departure Y | Lookup N | Repair N | Pass / 5 | Brier | Start s | Run s |
| --- | --- | --- | --- | --- | --- | ---: | ---: | ---: | ---: |
| `laya-en` | Y 0.799 | Y 0.079 | Y 0.874 | Y 0.260 | N 0.261 | 3 | 0.0397 | 1.82 | 2.52 |
| `kev-4b` | Y 0.953 | N 0.058 | Y 0.944 | N 0.069 | N 0.155 | 5 | 0.0075 | 6.59 | 35.69 |
| `bosun-v3.1-0.6b-f16` | Y 0.855 | N 0.838 | Y 0.950 | N 0.055 | N 0.071 | 5 | 0.1469 | 0.25 | 0.68 |
| `pplx-decider-flash-v1.2-q8_0` | Y 0.994 | N 0.036 | Y 0.995 | N 0.005 | N 0.006 | 5 | 0.0003 | 0.88 | 2.27 |

Kev, Bosun and PPLX returned all five correct choices. Bosun still estimated 0.838 for creating a new reminder on the revision. Laya gave two false positives and no false negatives. Its choices for revision and lookup disagreed with its low probabilities. A threshold on those probabilities would be a different test.

## What changed in Fritz

We reran all five cases for models affected by tool changes and repeated startup checks for blocked models. The [earlier measurements](2026-12-14-local-rechecks.csv) retain failures. The tables use the later runs for affected models. No model got a best-of-several score.

* **Literal edits.** Qwen4 35B-A3B IQ3_XXS copied display line numbers into an edit and recorded two tool errors. Fritz now returns literal text including line endings and rejects overlapping matches such as replacing “aa” in “aaa”. On the rerun Qwen4 used three successful actions and passed repair in 8.60 seconds. Its overall score rose from 4/5 to 5/5.
* **Generated actions.** Fritz now constrains the generated JSON after the assistant cue and allows another action after a tool result. TinyLlama’s lookup stopped throwing a parser exception. It still failed to read the note. Across the eleven initial models, only Qwen4 changed its total. Sampling and other changes prevent attributing that gain to one fix.
* **Mistral tool IDs.** The native parser could not analyze two templates requiring nine-character IDs. Both file requests failed before inference on each model. Using Fritz’s structured emulation, Mistral Small 3.2 passed both and went from 3/5 to 5/5. Nemo stayed at 3/5. It read K47 but returned prose and reached the turn limit on repair.
* **Startup.** Fritz now identifies five incompatible files before native installation or inference. It retains saved IDs and independent Ollama listings. At minimum context, memory errors no longer suggest lowering the budget further.

## How to reproduce the run

We ran the suite December 14–15, 2026 (Pacific time) on an Apple M2 Pro with 32 GiB of unified memory and macOS 27.2.1. We used a Release build, the resident Fritz agent and bundled harnesses. Each complete artifact was checked against its pinned size and SHA-256. Each model started in an isolated profile and served one attempt per case with fresh history. Chat used the default sampler, a standard KV cache, 4,096 context tokens capped by the model, a 1,024-token reply reserve, no compaction, six model calls and at most 64 tool calls per request. Five chat pins reported a 2,048-token window. The request deadline was 180 seconds.

Follow the [runner instructions](../../docs/agents/model-evaluation.md#five-local-scenarios) with the [catalog](https://github.com/gabriel/fritz/blob/5bde1a452318686db4180742a93f31858e183cea/Sources/Fritz/ModelCatalog.json). The [primary CSV](2026-12-14-local-models.csv) has one row per startup or request. Run IDs use UTC. Binary IDs are the first 12 hex digits of the executable SHA-256. The primary run used `91eb71b6878d` with [the suite at 7da392b](https://github.com/gabriel/fritz/tree/7da392b4ea6cd5dbfd21ff536b232447411e2d02/evals). Both Mistral reruns used `6930ebaf95a3` from [8bc11c3](https://github.com/gabriel/fritz/commit/8bc11c3). The pilot used `d59a47ceb8c0` and did not record a cache label. Missing usage stays blank. The [supplement](2026-12-14-local-rechecks.csv) also includes the original Mistral attempts and checks of blocked files and memory limits.

## Chat results

Sorted by passes and then download size in decimal GB. ✓ means pass, × means a completed miss and E means error or timeout. Start is session startup. Run sums elapsed request seconds including tools, with downloads, checksum verification and startup excluded. These tasks emphasize strict formatting and file actions. They do not measure general writing ability, long conversations or safety.

| Catalog ID | GB | Handoff | Revision | Departure | Lookup | Repair | Pass / 5 | Start s | Run s |
| --- | ---: | :---: | :---: | :---: | :---: | :---: | ---: | ---: | ---: |
| `ollama-lfm3-latest-3793e1e6e226` | 1.10 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 0.38 | 18.53 |
| Minico M2 1.7B (Q4_K_M)<br>`gguf-af08c459099d2cd2` | 1.10 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 0.39 | 15.35 |
| `qwen3.5-4b-q4_k_m` | 2.74 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 0.61 | 13.39 |
| `qwen3-8b-q4_k_m` | 5.03 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 0.69 | 20.18 |
| `qwen3-8b-abliterated-v2-q4_k_m` | 5.03 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 0.68 | 20.19 |
| `ollama-granite4.2-latest-16a9369d0805` | 5.35 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 1.69 | 113.02 |
| ZAYA 1.5 8B Diffusion (Q4_K_M)<br>`gguf-bc3200b06c84314d` | 5.61 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 2.93 | 47.25 |
| `ollama-ornith-latest-af63361d2ac3` | 5.63 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 0.81 | 58.62 |
| `qwen3.5-9b-q4_k_m` | 5.68 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 2.22 | 23.28 |
| `qwen3.8-9b-distill-q4_k_m` | 5.78 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 0.91 | 25.01 |
| MedGemma 2 26B-A4B IT (IQ3_XXS)<br>`gguf-1d7422fa4aa77eb1` | 11.29 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 1.66 | 72.22 |
| `inkling-2-mini-ud-iq3_xxs` | 11.66 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 1.86 | 122.09 |
| `ollama-mistral-small-latest-102a747c1376` | 14.33 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 1.52 | 53.50 |
| `mistral-small-3.2-24b-instruct-q4_k_m` | 14.33 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 1.31 | 45.69 |
| `apodex-1.1-mini-q3_k_m` | 16.70 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 1.73 | 16.19 |
| `muse-glimmer-30b-q4_k_m` | 16.76 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 1.84 | 292.11 |
| `qwen3.6-27b-q4_k_m` | 16.82 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 39.75 | 73.99 |
| `inkling-2-mini-iq4_nl` | 17.63 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 2.68 | 117.59 |
| `qwen3-30b-a3b-q4_k_m` | 18.56 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 3.98 | 12.73 |
| `ollama-qwen3-coder-latest-1194192cf2a1` | 18.56 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 52.05 | 15.64 |
| `ollama-north-mini-code-1.0-latest-2e6b0d32b7ff` | 18.59 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 55.59 | 32.52 |
| Gemma 4 31B Persona Voice (Q4_K_M)<br>`gguf-ecc91950beaff35d` | 18.69 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 44.53 | 301.35 |
| `ollama-laguna-xs-2.1-latest-1ac7079101fc` | 20.27 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 20.36 | 28.39 |
| `apodex-1.1-mini-q4_k_m` | 21.71 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 58.75 | 14.39 |
| Swift Qwen4 35B-A3B (IQ1_M)<br>`gguf-2f60415c7d53ee5e` | 21.80 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 2.25 | 21.88 |
| `ollama-flint-latest-97cc8009ff9b` | 22.86 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 64.86 | 35.96 |
| `ollama-flint-1.1-latest-bc381275acbc` | 24.17 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 73.83 | 67.09 |
| `ollama-nemotron-3-nano-latest-a70437c41b3b` | 24.27 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 66.81 | 90.41 |
| `ollama-nemotron-3.5-lightning-latest-5c19f6282f4f` | 25.43 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 72.15 | 69.85 |
| `qwen4-35b-a3b-iq3_xxs` | 27.92 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 1.92 | 24.93 |
| Qwen4 35B-A3B Cyber (Q4_K_M)<br>`gguf-ec9f7bb8f191c4e8` | 32.89 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 51.88 | 25.22 |
| Qwen4 35B-A3B Heretic (Q4_K_M)<br>`gguf-412000bbbca3f164` | 36.01 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 52.39 | 26.46 |
| `qwen4-35b-a3b-ollama-q4_k_m` | 36.08 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 63.67 | 22.80 |
| Qwen4 35B-A3B Heavy-Deckard-Turbo-Brilliance-2.0-200x (Q4_K_M)<br>`gguf-412efb6176a3fac8` | 36.08 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 62.28 | 26.28 |
| Qwen4 35B-A3B Turbo-Brilliance-V2.0-200x-NEO (Q4_K_M)<br>`gguf-d69c3ce95548bfbc` | 36.08 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 61.74 | 21.99 |
| dealignai Qwen4 35B-A3B Uncensored (Q4_K_M)<br>`gguf-a7254fdeb94baa5f` | 37.45 | ✓ | ✓ | ✓ | ✓ | ✓ | 5 | 60.01 | 24.76 |
| `qwen3-4b-q4_k_m` | 2.50 | ✓ | ✓ | ✓ | × | ✓ | 4 | 0.46 | 11.76 |
| `qwen3-4b-instruct-2507-abliterated-q4_k_m` | 2.50 | ✓ | ✓ | × | ✓ | ✓ | 4 | 0.45 | 10.60 |
| `ollama-deepseek-coder-v2-latest-5ff0abeeac1d` | 8.91 | ✓ | ✓ | ✓ | × | ✓ | 4 | 1.08 | 9.38 |
| `qwen3-14b-q4_k_m` | 9.00 | ✓ | ✓ | ✓ | × | ✓ | 4 | 1.13 | 38.99 |
| `ollama-phi4-latest-fd7b6731c33c` | 9.05 | ✓ | ✓ | ✓ | × | ✓ | 4 | 1.01 | 37.83 |
| `qwen3.8-27b-ud-q4_k_m` | 16.46 | ✓ | ✓ | ✓ | E | ✓ | 4 | 2.98 | 96.32 |
| `qwopus3.8-27b-flash-q4_k_m` | 16.81 | ✓ | ✓ | ✓ | E | ✓ | 4 | 28.08 | 95.44 |
| `qwopus3.8-27b-flash-q5_k_m` | 19.54 | ✓ | ✓ | ✓ | E | ✓ | 4 | 1.89 | 111.99 |
| `ollama-qwq-latest-7ccc6415b2c7` | 19.85 | ✓ | ✓ | ✓ | ✓ | E | 4 | 58.59 | 512.66 |
| OpenUncensored Qwen4 35B-A3B Uncensored (Q4_K_M)<br>`gguf-15de1f950864ffa5` | 36.01 | ✓ | ✓ | ✓ | ✓ | × | 4 | 56.88 | 22.43 |
| Swift Qwen4 35B-A3B (Q4_K_M)<br>`gguf-19692bebd415ee84` | 36.13 | ✓ | ✓ | ✓ | ✓ | × | 4 | 57.62 | 25.85 |
| Huihui Qwen4 35B-A3B Abliterated (Q4_K_M)<br>`gguf-39261ddf8bc20ca7` | 36.93 | ✓ | ✓ | ✓ | ✓ | × | 4 | 59.92 | 27.80 |
| `qwen3.5-2b-q4_k_m` | 1.28 | ✓ | ✓ | ✓ | × | E | 3 | 0.49 | 8.25 |
| `ollama-granite4.1-3b-662b0626cd58` | 2.10 | × | ✓ | ✓ | ✓ | × | 3 | 0.34 | 8.34 |
| `ollama-granite4-latest-5c7ac4aead1b` | 2.10 | × | ✓ | ✓ | × | ✓ | 3 | 0.34 | 10.02 |
| Nanbeige 4.3 3B (Q6_K)<br>`gguf-5d89fb9600b8ffa8` | 3.72 | × | ✓ | × | ✓ | ✓ | 3 | 0.55 | 27.07 |
| `ollama-openhermes-latest-54ee2a70d129` | 4.11 | ✓ | ✓ | ✓ | × | E | 3 | 0.42 | 17.79 |
| `ollama-zephyr-latest-730ebed2578e` | 4.11 | ✓ | ✓ | ✓ | × | × | 3 | 0.45 | 15.05 |
| `ollama-qwen2-latest-43f7a214e532` | 4.43 | ✓ | ✓ | ✓ | × | × | 3 | 0.62 | 11.53 |
| `ollama-llama3-gradient-latest-011c3962dbd7` | 4.66 | ✓ | ✓ | ✓ | × | × | 3 | 0.68 | 11.10 |
| `ollama-llama3-groq-tool-use-latest-23e78d0ea1ab` | 4.66 | ✓ | ✓ | ✓ | × | × | 3 | 0.71 | 11.66 |
| `ollama-marco-o1-latest-234ea779a388` | 4.68 | ✓ | ✓ | ✓ | × | × | 3 | 0.64 | 20.99 |
| `ollama-qwen2.5-latest-2bada8a74506` | 4.68 | ✓ | ✓ | ✓ | × | × | 3 | 0.68 | 28.78 |
| `ollama-qwen2.5-coder-latest-60e05f210007` | 4.68 | ✓ | ✓ | ✓ | × | × | 3 | 0.63 | 14.73 |
| `ollama-exaone3.5-latest-fffbdeec0c33` | 4.77 | ✓ | ✓ | ✓ | × | × | 3 | 0.59 | 21.41 |
| `ollama-granite3.2-latest-59c55d0e7b6a` | 4.94 | ✓ | ✓ | ✓ | × | × | 3 | 0.65 | 19.81 |
| `ollama-granite3.1-dense-latest-44d19d212d76` | 4.99 | ✓ | ✓ | ✓ | × | × | 3 | 0.58 | 19.66 |
| `ollama-deepseek-r1-latest-e6a7edc1a4d7` | 5.23 | ✓ | ✓ | ✓ | × | × | 3 | 0.75 | 57.66 |
| `ollama-qwen3-latest-a3de86cd1c13` | 5.23 | ✓ | ✓ | ✓ | E | E | 3 | 0.68 | 136.93 |
| `ollama-glm4-latest-b506a070d115` | 5.46 | ✓ | ✓ | ✓ | × | × | 3 | 0.65 | 15.38 |
| `ollama-mistral-nemo-latest-b559938ab7a0` | 7.07 | ✓ | ✓ | ✓ | × | E | 3 | 1.76 | 74.98 |
| `mistral-nemo-12b-instruct-q4_k_m` | 7.48 | ✓ | ✓ | ✓ | × | E | 3 | 1.86 | 69.17 |
| Nanbeige 4.3 3B (BF16)<br>`gguf-dabbb25b4fb947d9` | 8.34 | × | ✓ | × | ✓ | ✓ | 3 | 0.95 | 46.27 |
| `ollama-deepcoder-latest-a814bd1f5db7` | 8.99 | ✓ | ✓ | ✓ | E | E | 3 | 1.10 | 115.23 |
| `ollama-devstral-latest-b3a2c9a8fef9` | 14.33 | ✓ | ✓ | ✓ | × | × | 3 | 2.02 | 51.42 |
| `ollama-command-r-latest-8e0609b8f0fe` | 18.72 | ✓ | ✓ | ✓ | × | × | 3 | 54.64 | 59.48 |
| `qwen3-0.6b-ollama-q4_k_m` | 0.52 | ✓ | ✓ | × | E | × | 2 | 0.35 | 7.76 |
| `qwen3.5-0.8b-q4_k_m` | 0.53 | ✓ | ✓ | × | × | E | 2 | 0.44 | 5.84 |
| `qwen2.5-1.5b-instruct-q4_k_m` | 1.12 | ✓ | ✓ | × | × | × | 2 | 0.33 | 5.08 |
| `ollama-granite3-dense-latest-63dd4fe4571a` | 1.60 | ✓ | ✓ | × | × | × | 2 | 0.27 | 6.96 |
| `hermes3-llama3.2-3b-q4_k_m` | 2.02 | × | ✓ | ✓ | × | × | 2 | 0.46 | 8.30 |
| `ollama-llama3.2-latest-dde5aa3fc5ff` | 2.02 | ✓ | ✓ | × | E | E | 2 | 0.49 | 13.97 |
| `ollama-granite3.1-moe-latest-4cbc52994d8c` | 2.04 | ✓ | ✓ | × | × | × | 2 | 0.27 | 5.20 |
| `ollama-phi4-mini-latest-3c168af1dea0` | 2.49 | ✓ | ✓ | × | × | × | 2 | 0.51 | 4.79 |
| Nanbeige 4.3 3B (Q4_K_M)<br>`gguf-13e6af49c47760a4` | 2.79 | × | ✓ | × | ✓ | × | 2 | 0.46 | 31.91 |
| `ollama-yi-latest-3502ee168c97` | 3.48 | ✓ | ✓ | × | × | × | 2 | 0.41 | 10.16 |
| `ollama-openchat-latest-1cecc26325a1` | 4.11 | ✓ | ✓ | × | × | × | 2 | 0.46 | 11.96 |
| `ollama-codeqwen-latest-504cedf78c8f` | 4.18 | × | ✓ | ✓ | × | × | 2 | 0.48 | 11.13 |
| `ollama-qwen2-math-latest-857e2f21d3ff` | 4.43 | ✓ | ✓ | × | × | × | 2 | 5.39 | 10.28 |
| Nanbeige 4.3 3B (Q8_0)<br>`gguf-ce7e36fe9782fbe4` | 4.43 | × | ✓ | × | ✓ | × | 2 | 0.68 | 38.82 |
| `ollama-olmo2-latest-ea89e3927d5e` | 4.47 | ✓ | ✓ | × | × | × | 2 | 0.74 | 10.81 |
| `ollama-falcon3-latest-3717a52b7aea` | 4.57 | ✓ | ✓ | × | × | × | 2 | 0.65 | 15.66 |
| `ollama-hermes3-latest-c8985d236593` | 4.66 | ✓ | ✓ | × | × | × | 2 | 0.73 | 16.06 |
| `ollama-dolphin-llama3-latest-ea025c107c1c` | 4.66 | ✓ | ✓ | × | × | × | 2 | 0.74 | 14.55 |
| `ollama-bespoke-minicheck-latest-78b0a71988a5` | 4.71 | ✓ | ✓ | × | E | E | 2 | 0.62 | 12.05 |
| `ollama-opencoder-latest-27d438e34eba` | 4.74 | ✓ | ✓ | × | × | × | 2 | 0.58 | 12.65 |
| `ollama-aya-latest-495401f864a6` | 4.80 | ✓ | ✓ | × | × | × | 2 | 0.97 | 13.46 |
| `hermes3-llama3.1-8b-q4_k_m` | 4.92 | ✓ | ✓ | × | × | × | 2 | 0.67 | 17.98 |
| `ollama-dolphin3-latest-1eee69535308` | 4.92 | ✓ | ✓ | × | × | × | 2 | 0.79 | 12.19 |
| `ollama-granite3.3-latest-77bcee066a76` | 4.94 | ✓ | ✓ | × | × | × | 2 | 0.57 | 19.32 |
| `ollama-gemma-latest-ef311de6af9d` | 5.01 | ✓ | ✓ | × | × | × | 2 | 0.81 | 18.94 |
| `ollama-yi-coder-latest-8169bd33ad13` | 5.04 | ✓ | ✓ | × | × | × | 2 | 2.66 | 27.53 |
| `ollama-aya-expanse-latest-d1ee5fdcfdb2` | 5.06 | ✓ | ✓ | × | × | × | 2 | 0.91 | 13.79 |
| `ollama-sailor2-latest-617bf8228b8d` | 5.24 | ✓ | ✓ | × | × | E | 2 | 0.65 | 21.83 |
| `ollama-gemma2-latest-ff1d1fc78170` | 5.44 | × | ✓ | ✓ | × | × | 2 | 1.07 | 18.61 |
| `ollama-deepseek-v2-latest-d8d69f2a1bfa` | 8.91 | ✓ | ✓ | × | E | E | 2 | 2.89 | 6.13 |
| `qwen3-0.6b-q4_k_m` | 0.40 | ✓ | × | × | × | × | 1 | 0.33 | 2.49 |
| `qwen3-1.7b-q4_k_m` | 1.11 | × | ✓ | × | × | × | 1 | 0.36 | 5.48 |
| `dolphin3.0-llama3.2-3b-q3_k_m` | 1.69 | × | ✓ | × | × | × | 1 | 0.44 | 6.44 |
| `ollama-smollm2-latest-4d2396b16114` | 1.82 | × | ✓ | × | × | E | 1 | 0.31 | 7.06 |
| `dolphin3.0-llama3.2-3b-q4_k_m` | 2.02 | × | ✓ | × | × | × | 1 | 0.46 | 5.93 |
| `ollama-phi3-latest-633fc5be925f` | 2.18 | E | ✓ | × | × | × | 1 | 0.35 | 23.69 |
| `ollama-nemotron-mini-latest-1dcbd925825b` | 2.70 | × | ✓ | × | × | × | 1 | 0.49 | 9.34 |
| `ollama-deepscaler-latest-95ff0bccfe60` | 3.56 | × | ✓ | × | E | × | 1 | 0.50 | 59.16 |
| `ollama-deepseek-llm-latest-60cfdbde0472` | 4.00 | × | ✓ | × | E | E | 1 | 0.67 | 22.03 |
| `ollama-dolphin-mistral-latest-11a57a9bd0bc` | 4.11 | ✓ | × | × | × | × | 1 | 0.42 | 22.62 |
| `ollama-notus-latest-3da3b49a4fe1` | 4.11 | ✓ | × | × | × | × | 1 | 0.47 | 31.64 |
| `ollama-mistral-latest-f5074b1221da` | 4.37 | × | ✓ | × | × | × | 1 | 0.46 | 13.73 |
| `ollama-internlm2-latest-fc9cdb4d5d78` | 4.45 | ✓ | E | × | × | × | 1 | 0.96 | 41.98 |
| `ollama-llama3-latest-6a0746a1ec1a` | 4.66 | × | ✓ | × | × | × | 1 | 0.68 | 11.55 |
| `ollama-llama3.1-latest-667b0c1932bc` | 4.92 | × | ✓ | × | × | E | 1 | 0.75 | 28.44 |
| `dolphin3.0-llama3.1-8b-q4_k_m` | 4.92 | × | ✓ | × | × | × | 1 | 1.48 | 11.43 |
| `ollama-tulu3-latest-fc9f6f010f22` | 4.92 | × | ✓ | × | × | × | 1 | 0.76 | 15.97 |
| LSLM-1 (Q8_0)<br>`gguf-9cff2adfa4e32eb2` | 0.27 | E | E | E | E | E | 0 | 0.22 | 15.92 |
| `ollama-tinyllama-latest-2af3b81862c6` | 0.64 | × | × | × | × | E | 0 | 0.16 | 5.39 |
| `ollama-deepseek-coder-latest-d040cc185215` | 0.78 | × | × | × | × | × | 0 | 0.24 | 5.38 |
| `ollama-granite3-moe-latest-6bd48eb2b42c` | 0.82 | × | × | × | × | × | 0 | 0.20 | 3.04 |
| `ollama-reader-lm-latest-b730ecb20584` | 0.93 | × | × | × | × | × | 0 | 0.32 | 2.84 |
| `ollama-stablelm2-latest-85fc69561fdc` | 0.98 | × | × | × | × | × | 0 | 0.33 | 10.38 |
| `ollama-smollm-latest-6cafb858555d` | 0.99 | × | × | × | × | E | 0 | 0.23 | 6.68 |
| `ollama-dolphin-phi-latest-4eca7304a07a` | 1.60 | × | × | × | × | E | 0 | 0.29 | 10.08 |
| `ollama-stablelm-zephyr-latest-b6d8c8161765` | 1.61 | × | × | × | E | E | 0 | 0.36 | 19.05 |
| `ollama-stable-code-latest-2c0d857fd309` | 1.61 | × | × | × | × | × | 0 | 0.36 | 24.43 |
| `ollama-granite-code-latest-9699e81546fa` | 2.00 | × | × | × | × | × | 0 | 0.39 | 5.95 |
| `ollama-nuextract-latest-2fbe5c091143` | 2.18 | E | E | E | × | × | 0 | 0.36 | 55.17 |
| `ollama-phi3.5-latest-b5374915da53` | 2.18 | E | E | × | × | E | 0 | 0.37 | 47.16 |
| `ollama-qwen-latest-46bb65206e0e` | 2.33 | × | × | × | × | E | 0 | 0.60 | 11.75 |
| `ollama-granite3-guardian-latest-ded6c5f885f5` | 2.69 | × | × | × | × | × | 0 | 0.34 | 1.90 |
| `ollama-phi4-mini-reasoning-latest-f4dd2368e6c3` | 3.15 | × | × | × | E | E | 0 | 0.59 | 90.82 |
| `ollama-smallthinker-latest-ad361f123f77` | 3.62 | × | E | × | × | × | 0 | 0.54 | 41.21 |
| `ollama-llama2-latest-8934d96d3f08` | 3.83 | × | × | × | × | × | 0 | 0.68 | 15.96 |
| `ollama-starling-lm-latest-77bf5506c1e8` | 4.11 | × | × | × | × | × | 0 | 0.44 | 25.67 |
| `ollama-dolphincoder-latest-c7e53d942613` | 4.23 | × | × | × | × | E | 0 | 0.46 | 20.55 |
| `ollama-openthinker-latest-8c43c12af507` | 4.68 | × | × | × | × | E | 0 | 0.70 | 113.21 |
| `ollama-llama-pro-latest-444d96c83284` | 4.74 | × | × | × | × | × | 0 | 0.77 | 14.68 |
| `ollama-exaone-deep-latest-383cc0823946` | 4.77 | × | × | × | × | E | 0 | 0.61 | 107.30 |
| `ollama-llama-guard3-latest-883f1adfefb2` | 4.92 | × | × | × | E | E | 0 | 0.71 | 91.86 |
| `ollama-cogito-latest-75e23a78e375` | 4.92 | × | × | × | E | E | 0 | 0.78 | 50.29 |
| `ollama-command-r7b-latest-b32d935e114c` | 5.06 | × | × | × | E | E | 0 | 0.93 | 22.75 |
| `ollama-command-r7b-arabic-latest-8640927b1bd5` | 5.06 | × | × | × | E | E | 0 | 0.98 | 21.71 |
| `ollama-shieldgemma-latest-0461c50bb48f` | 5.76 | × | × | × | × | × | 0 | 0.90 | 12.88 |
| `ollama-falcon2-latest-ad5d403531dd` | 6.38 | E | E | E | × | E | 0 | 0.72 | 131.89 |
| `ollama-granite4.1-guardian-8b-0061355a4ef8` | 6.88 | E | × | × | × | × | 0 | 0.86 | 78.73 |
| `ollama-phi4-reasoning-latest-89f38c5f78de` | 11.12 | E | E | E | × | × | 0 | 1.17 | 278.77 |
| `qwen4-35b-a3b-iq1_m` | 20.42 | E | E | E | E | E | 0 | 1.68 | 156.44 |
| Huihui Qwen4 35B-A3B Abliterated (IQ1_M)<br>`gguf-89cd2a603220a3a5` | 21.50 | E | E | E | E | E | 0 | 1.99 | 171.64 |

## Models without a score

We checked the source and GGUF header for 20 models whose resident weights alone exceeded physical RAM. The bundled engine’s allocation-free measurement found two incompatible tensor layouts among them. We did not download the full weights or attempt generation for those 20. Three additional full files were incompatible. Four more exceeded the available Metal budget at 4,096 tokens, including on an 8-bit KV retry. None of these outcomes counts as a failed answer.

| Catalog ID | GB | Reason |
| --- | ---: | --- |
| `ollama-medgemma-latest-d1d201b9e957` | 3.34 | Full file · Missing required metadata |
| `ollama-rnj-1-latest-e0785291058c` | 5.11 | Full file · Missing sliding-window settings |
| `ollama-notux-latest-ed9002d88b83` | 26.44 | Full file · Missing expert tensor |
| `ollama-mixtral-latest-f2dc41fa964b` | 26.44 | Full file · Metal limit |
| `ollama-nous-hermes2-mixtral-latest-96e6f7d988dd` | 26.44 | Full file · Metal limit |
| `ollama-dolphin-mixtral-latest-5041ba427842` | 26.44 | Full file · Metal limit |
| `ollama-ripple-preview-latest-a392aaeadf2a` | 38.80 | Header only · exceeds RAM |
| `ollama-firefunction-v2-latest-753c611024aa` | 39.97 | Header only · exceeds RAM |
| `ollama-reflection-latest-7db55972654f` | 39.97 | Header only · exceeds RAM |
| `ollama-r1-1776-latest-2991b8dc6964` | 42.52 | Header only · exceeds RAM |
| `ollama-nemotron-latest-c147388e9931` | 42.52 | Header only · exceeds RAM |
| `ollama-llama3.3-latest-4824460d29f2` | 42.52 | Header only · exceeds RAM |
| Qwen4 35B-A3B (Q5_K_M)<br>`gguf-daa7d7c2e4f122df` | 42.97 | Full file · Metal limit |
| `ollama-athene-v2-latest-e1921ce81aa9` | 47.42 | Header only · exceeds RAM |
| `ollama-qwen3-next-latest-8476acca2ca7` | 50.35 | Header only · exceeds RAM |
| `ollama-qwen3-coder-next-latest-30e51a7cb1cf` | 51.74 | Header only · exceeds RAM · Missing state-space tensor |
| `ollama-command-r-plus-latest-75e800abd059` | 59.22 | Header only · exceeds RAM |
| `ollama-command-a-latest-ffd0081a9718` | 67.14 | Header only · exceeds RAM |
| `ollama-llama4-latest-9d507a36062c` | 67.44 | Header only · exceeds RAM · Tensor count mismatch |
| `ollama-megadolphin-latest-c3fb7b7af35d` | 67.75 | Header only · exceeds RAM |
| `ollama-mistral-large-latest-f40bfe11b0b1` | 73.22 | Header only · exceeds RAM |
| `ollama-dbrx-latest-1d12441f1943` | 74.19 | Header only · exceeds RAM |
| `ollama-laguna-s-2.1-latest-948255a146c0` | 96.03 | Header only · exceeds RAM |
| `ollama-deepseek-v2.5-latest-799587243b19` | 132.91 | Header only · exceeds RAM |
| `ollama-deepseek-v3-latest-d83c18fb2a2c` | 404.43 | Header only · exceeds RAM |
| `ollama-deepseek-v3.1-latest-8eeb17099860` | 404.49 | Header only · exceeds RAM |
| `ollama-cogito-2.1-latest-fca0589090b8` | 1342.26 | Header only · exceeds RAM |
