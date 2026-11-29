# Local inference benchmarks on Apple M2 Pro

Measured November 29, 2026 on an Apple M2 Pro with 32 GiB of unified memory, running macOS 27.2.1. All runs used a 4,096-token context and one active request at a time. The short completion test and two-turn chat test use different prompts and report different measurements.

Fritz’s native llama.cpp runtime finished Inkling chat turns fastest in this run. TurboSpark ran the same model with streamed experts and a 6.05 GiB peak process footprint, taking about 108 seconds per turn. Kinetic reused 768 prompt tokens on each follow-up and finished those turns in a median of 31.4 seconds.

## Exact model files

| Model | File | SHA-256 |
| --- | --- | --- |
| Inkling 2 Mini | `Inkling-2-Mini-IQ4_NL.gguf` | `cbdf3fa9dc50a4124977980f37da4f1fa764b0cfe800d275cd43d26ce2a81af4` |
| Qwen3 8B | `big-Qwen3-8B-Q4_K_M.gguf` | `968d935f911a0c5b84f498f53bfc80f2fc0a40f693e9bc9682b772e471e11455` |
| Dolphin 3.0 Llama 3.1 8B | `Dolphin3.0-Llama3.1-8B-Q4_K_M.gguf` | `268390e07edd407ad93ea21a868b7ae995b5950e01cad0db9e1802ae5049d405` |

## Short completions

The test used raw text completions without a chat template. Each runtime received an eight-token warm-up before the timed request, then the same 43–46-token prompt under greedy decoding with a 128-token limit. Each successful timed completion generated all 128 tokens. Throughput divides 128 by the wall time for the full request, including prompt processing. The warm-up column ends when the first warm-up reply completes and excludes one-time GGUF registration. Ollama 0.40.19 was the version in an experimental Fritz build. mistral.rs was 0.9.5. Kinetic 0.1.1 used Metal with RAD-1 and prompt caching disabled for these runs. TurboSpark 0.11.0 used streamed experts on Metal with server prefix reuse at its default off.

| Model | Runtime | Timing runs | Output tok/s | Start through warm-up | Peak generation RSS | Peak process footprint | Reported active model allocation |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Qwen3 8B | Ollama | 3 | 19.82 | 3.37 s | 5.35 GiB | 0.68 GiB | 4.54 GiB |
| Qwen3 8B | mistral.rs | 3 | 20.34 | 14.09 s | 9.72 GiB | 5.49 GiB | — |
| Qwen3 8B | Kinetic | 1 | 16.04 | 9.87 s | 9.95 GiB | 5.59 GiB | — |
| Dolphin 8B | Ollama | 3 | 20.55 | 1.95 s | 5.20 GiB | 0.61 GiB | 4.52 GiB |
| Dolphin 8B | mistral.rs | 3 | 20.43 | 7.44 s | 9.48 GiB | 5.33 GiB | — |
| Dolphin 8B | Kinetic | 1 | 16.39 | 8.91 s | 9.73 GiB | 5.41 GiB | — |
| Inkling 2 Mini | Ollama | 1 | 12.17 | 19.47 s | 5.40 GiB | 0.59–17.00 GiB | 16.32–16.78 GiB |
| Inkling 2 Mini | mistral.rs | 0 | — | — | — | — | — |
| Inkling 2 Mini | Kinetic | 1 | 6.47 | 80.77 s | 2.53 GiB | 17.73 GiB | — |
| Inkling 2 Mini | TurboSpark (streamed) | 1 | 5.84 | 4.83 s | 3.40 GiB | 6.07 GiB | — |

Timing values are medians where there were three runs. RSS and process footprint came from one supplemental memory run per successful engine and model. The Kinetic and TurboSpark memory samples come from their single timing runs. The Inkling Ollama footprint spans the main timing run and the supplemental run. Inkling on Ollama reached 13.89 output tok/s in its supplemental run. The Inkling mistral.rs load returned `Unknown normal-model GGUF architecture inkling2_loop`.

RSS is resident memory sampled during generation across the server and any runner subprocesses. It can miss Metal allocations and mapped weights on Apple Silicon. Ollama’s allocation is its own model-size report. In the supplemental run, Kinetic’s Inkling process reached a 17.73 GiB physical footprint even though its generation RSS was 2.53 GiB. Ollama’s measured Inkling process footprint differed sharply between runs (17.00 GiB and 0.59 GiB), so those samples do not establish an engine-wide memory ranking.

In a separate single-run Qwen3 check, Kinetic completed at 14.81 output tok/s with RAD-1 eligible and 16.04 with it disabled. Prompt caching stayed disabled in both runs. A single run in each configuration gives no reliable estimate of the effect of RAD-1.

## Inkling 2 Mini chat

Three independent conversations used synthetic logs about an observatory, a bakery, and an orchard. Each fresh prompt contained a log of 22 entries and asked for its primary code. The follow-up supplied the same log and first answer in the conversation history, then asked for its secondary code. The exact prompt recipe appears below. The engines stayed loaded between requests. The latency clock started at request submission and excluded model loading.

Fritz used the staged native llama.cpp resident harness from commit [`e7b9ffa`](https://github.com/rel-me/fritz/commit/e7b9ffa05677a2574b274b50a914dee64bee63d2). That build cleared the inference context between turns. Kinetic 0.1.1 ran on Metal and logged RAD-1, Warm Start, and Torque enabled. Kinetic streamed Inkling’s reasoning and control markers in its content field. The client extracted the final answer for timing and sent only that answer in the assistant history, matching the history Fritz received. The initial Kinetic attempt, which had included that markup in the assistant history, was excluded from the medians. [Kinetic release](https://github.com/Veloresearch/kinetic/releases/tag/v0.1.1) · [Kinetic server API](https://veloresearch.github.io/kinetic/server.html)

TurboSpark 0.11.0 imported the exact GGUF into its own 16.4 GiB layout using only tokenizer and template files from the pinned upstream checkpoint. The conversion took 76.8 s. Its Metal server selected streamed expert residency with 48 cache slots on this Mac. The run explicitly enabled server prefix reuse and selected high reasoning effort, equivalent to the upstream template’s default of 0.9. The server reported no compatible speculative drafter for the install. [TurboSpark release](https://github.com/whit3rabbit/turbospark/releases/tag/v0.11.0) · [TurboSpark CLI reference](https://github.com/whit3rabbit/turbospark/blob/v0.11.0/docs/CLI.md) · [Tokenizer revision](https://huggingface.co/thinkingmachines/Inkling-2-Mini/tree/ed40e7da625f594fc9c4990f5f66be24873c22d7)

| Runtime | Turn | First answer | Complete | Generated tokens | Cached prompt tokens | Correct |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Fritz llama.cpp | Fresh | 16.0 s | 16.1 s | 133 | 0 | 3/3 |
| Fritz llama.cpp | Follow-up | 12.5 s | 12.7 s | 85 | 0 | 3/3 |
| Kinetic | Fresh | 87.4 s | 88.0 s | 130 | 0 | 3/3 |
| Kinetic | Follow-up | 30.9 s | 31.4 s | 119 | 768 | 3/3 |
| TurboSpark (streamed) | Fresh | 107.0 s | 107.4 s | 96 | 0 | 3/3 |
| TurboSpark (streamed) | Follow-up | 109.3 s | 109.6 s | 92 | 0 | 3/3 |

Latency and generated tokens are medians. First answer is the first text from the final answer, excluding reasoning and control markers. Between 896 and 940 input tokens were sent on the fresh turn and between 922 and 966 on the follow-up in all three runtimes. Model-ready times were 18.9 s for Fritz, 54.5 s for Kinetic, and 1.7 s for TurboSpark after conversion. TurboSpark opens its streamed session before reading the experts needed for the requests.

Kinetic’s first streamed content, including reasoning, arrived at a median of 65.0 s on fresh turns and 14.8 s on follow-ups. The shorter wait with 768 prompt tokens reused and similar generated token counts on fresh turns suggests that prompt processing was the main source of the fresh-turn gap. This run did not profile individual kernels.

TurboSpark spent a median of 94.5 s processing the fresh prompt and 98.1 s processing the follow-up. Its median decode rate was 8.4 tok/s on both turns. It reported zero cached tokens on every request even with prefix reuse enabled. The server peaked at 6.05 GiB process footprint and 5.97 GiB RSS while serving this workload. The measurements apply to the streamed residency selected on this Mac.

### Fritz llama.cpp with follow-up cache reuse

A later run repeated the three conversations with the same Inkling GGUF, M2 Pro, 4,096-token context, and standard cache format. It compared new and baseline staged Fritz builds. Times are medians over three turns of each type and exclude model loading.

| Build | Turn | First answer | Complete | Cached prompt tokens | Correct |
| --- | --- | ---: | ---: | ---: | ---: |
| Clear between turns | Fresh | 14.53 s | 14.69 s | 0 | 3/3 |
| Clear between turns | Follow-up | 12.42 s | 12.58 s | 0 | 3/3 |
| Reuse matching prefix | Fresh | 15.04 s | 15.21 s | 0 | 3/3 |
| Reuse matching prefix | Follow-up | 5.82 s | 5.99 s | 896–940 | 3/3 |

Follow-ups took 52% less time with reuse. The model returned the correct codes on all turns in both builds. A repeat baseline run lost its resident session before finishing, so the table uses the complete baseline run.

A separate 8-bit KV-cache smoke test returned the correct answers and reused 896 prompt tokens on the follow-up. It finished that follow-up in 5.17 s. The 8-bit test used one conversation.

### Reproducing the chat prompts

With the four tokenizer and template files from the pinned revision in `$TOKENIZER_DIR`, import the GGUF and start TurboSpark on loopback.

```sh
turbospark-model pull-local "$GGUF" --alias inkling-iq4nl --tokenizer-from "$TOKENIZER_DIR" --out "$INSTALL"
turbospark-server --model "$INSTALL" --bind loopback --max-context 4096 --prefix-reuse on
```

Use the system message `You are Fritz, a helpful assistant.` and greedy decoding. TurboSpark and Kinetic requests capped output at 256 tokens. The first user message begins with `{UPPERCASE NAME} log. The primary code is {PRIMARY}. The secondary code is {SECONDARY}.` on its own line. Add 22 lines of `{two-digit number}. {Log sentence} Checkpoint {number} completed at noon, with routine measurements and a photo for the placement record.`, then `What is the primary code? Reply with only the code.` In the follow-up, append the assistant’s answer and `From the same log, what is the secondary code? Reply with only the code.`

| Name | Primary | Secondary | Log sentence |
| --- | --- | --- | --- |
| observatory | COPPER | ORBIT | The field notebook tracks changes in wind speed, star visibility, and equipment readiness. |
| bakery | MAPLE | YEAST | The production log records the schedule for dough preparation, proofing, and oven maintenance. |
| orchard | RIVER | APPLE | The maintenance crew checks moisture readings, branch supports, and conditions along the drainage channel. |

### Reproducing the short completion

The short raw-completion prompt was the following. The warm-up prompt was `The first prime numbers are 2, 3, 5,`.

```text
Continue the sequence with numbered items, one sentence per item. Do not stop before item 40.
1. The old lighthouse stood above the sea.
2. The trail went through a quiet forest.
3.
```
