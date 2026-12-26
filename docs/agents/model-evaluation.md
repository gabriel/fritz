# Model evaluation

Use this procedure when comparing chat models or qualifying a decision backend
for a specific Fritz workflow. The existing mock-provider checks verify the
runtime and protocol. They do not measure whether a real model answers well.
Fritz ships opt-in corpora and runners in `evals/` for folder actions,
[compaction and personal memory](context-evaluation.md), and local models. Broader writing-quality
and decision-backend evaluations still follow the design procedure below. Live
provider calls are never part of automatic CI.

## Worker routing and evidence

For an explicitly requested live run, choose saved Fritz decision connections
and exact model IDs. Each target makes one cold batch request. Remote requests
can incur costs. The runner sends only the frozen synthetic assignments and
questions, reads no workspace history and changes no settings.

```sh
python3 evals/run_worker_routing.py --fritz "$(cat dist/.last-built-app)/Contents/Resources/fritz" \
    --target "Local decisions" pplx-decider-flash-v1.2-q8_0 \
    --target "OpenAI" gpt-6-luna
```

Each JSON line reports target order, cold latency, usage when available,
class and policy accuracy counts, threshold deferrals and mean multiclass
Brier score (sum of squared probability errors per assignment, lower is better).
Both specialist roles are assumed eligible. Inspect individual cases before
drawing conclusions. Four tasks cannot qualify a model or tune thresholds.
Failures produce a nonzero exit and a category without raw provider output.

CI checks scoring with synthetic answers and grades the Rust verifier against
[fixed evidence cases](../../evals/worker_verification_cases.json). The mock
provider exercises correction, refusal to propagate unsupported claims and
dependency blocking. These tests measure observable reads, not factual accuracy.

## Five local scenarios

Build a Release app and pass exact installed IDs from the same catalog. Either
model type works. The command never installs weights or uses a remote provider.

```sh
CONFIGURATION=release mise build
mise exec -- python3 evals/run_local.py --models-dir "$HOME/Models" \
    qwen3-0.6b-q4_k_m laya-en
```

[The corpus](../../evals/local_cases.json) fixes the messages, files, expected
answers and required actions. The suite asks whether Fritz can preserve missing
information, revise a record, calculate a departure offset, recover a code from
an untrusted note and edit a single record without collateral changes.
A chat pass requires a successful terminal event and matching JSON values.
The grader accepts a single JSON or plain Markdown code fence. The revision
checks both answers and replays the actual first answer. The file cases check
the ordered tool events, exact relative paths, zero tool errors, resulting file
contents and full directory inventory. The third read/edit/read event must
contain the updated record. The agent has read-only or read-write access to
temporary fixtures, with no command access. File actions run with normal user
permissions. No real reminder is scheduled.

Decision models receive just each case’s user message through the existing
[reminder probe](../../tests/local_decision_inference.py). They classify new
reminder intent, report a probability and return an urgency score with its
legend. Score the named choice against the labels in the corpus, check the
typed responses, and average squared probability error separately. A low
error on five samples cannot establish calibration. Do not combine these
scores with the chat scores.

The runner verifies file sizes and SHA-256 against the staged catalog before
starting the bundled agent with temporary data and a unique Keychain service.
One resident model serves one attempt per case. Each case starts with a fresh
transcript. Chat requests use a 4,096-token window capped by the model,
standard KV cache, a 1,024-token reply reserve, native sampling defaults,
no compaction, six model calls and up to 64 tool calls per request. Each
agent request has a 180-second deadline. If a session dies or times out,
the failed attempt remains in the report and the next case starts a new
session. Startup failure blocks the remaining cases for that model.

Each invocation creates an ignored `dist/evals/<run-id>` directory.
`run.json` records source, artifact and corpus hashes. Model reports include
startup time, model revision, file hashes, per-request elapsed seconds,
events, checks and usage. A failed case results in a nonzero exit after the
run. Preserve all attempts when comparing builds. Review reports before
publishing and omit local paths, process IDs and free-form model output.
Export selected report directories for publication with
`python3 evals/local_results.py dist/evals/<run-id> > results.csv`. Each row
represents a session start or request. Empty token counts indicate missing
usage or incomplete call counts. The five scenarios do not replace the [capability probe](model-capabilities.md#capability-probes)
or the [native lifecycle check](runtime-verification.md#isolated-ui-and-cli-verification).

The [December local report](../../evals/results/2026-12-14-local-models.md)
records results in each measured manifest’s `local_evaluation`. The suite date
identifies the published run. The `passed` list contains case IDs in corpus
order. An empty list means five attempts and zero passes. Omit the field for
startup failures and unmeasured pins. Remove it when replacing the weights
or changing tool mode. Keep it separate from capability tests and lifecycle
verification. The website labels decision and chat results separately.

## Live folder-tool suite

Build the current checkout and explicitly start a paid live run:

```sh
CONFIGURATION=release mise build
python3 evals/run_tools.py --list
python3 evals/run_tools.py --model gpt-6-luna --key-file ~/.aikeys
```

The runner reads a single literal `OPENAI_API_KEY=...` assignment (optionally
quoted or prefixed with `export`) without executing the key file. It sends that
key directly through the harness's private stdin pipe. It neither imports a
provider nor writes credentials to Keychain, registry, reports, arguments, or
environment variables. The endpoint is OpenAI Responses; no alternate provider
or model is substituted on failure. This direct harness evaluation does not
exercise saved-provider Keychain lookup or app UI.

`evals/tool_cases.json` versions prompts, synthetic starting files, independent
expected outputs, and ordered tool evidence together. Twelve cases cover all
five tools, targeted line reads, command working directories, multi-file
aggregation, read/edit/verify, all five tools in one request, failed-command
repair, missing-file and create-collision recovery, untrusted file instructions,
and a no-folder control. Focused cases explicitly name tools to establish tool
coverage; combinations test dependent results across successive model calls.
Read-only inspection is allowed unless the prompt excludes it; extra harmless
listing is not a failure. Unexpected tool errors still fail the strict rubric even
if the model later recovers and achieves the task. These are bounded regression
tasks, not a general model-quality benchmark.

Defaults are two fresh attempts per case, 12 model turns and 180 seconds per
attempt, with the harness's 64-tool limit and 8,192 output-token limit per model
turn. Reasoning and sampling use the provider defaults. No retries are hidden.
Use repeated `--case ID`, `--repetitions N`, `--max-turns N`, and `--deadline N`
to set a different scope **before** running. This bounds work, not dollar spend;
there is no price estimate or provider-side spending cap in the runner.

Each attempt starts a new harness, synthetic project, isolated `FRITZ_DATA_DIR`,
and unique Keychain namespace. Only selected environment variables needed to
run the harness are inherited; API-key environment variables are excluded.
Temporary fixtures are removed after grading. Processes run with normal user
permissions, so this is not an OS sandbox. EOF on timeout or cancellation stops
the owned harness; partial events remain in its report. Ctrl-C during an attempt
records cancellation and stops the suite. New report directories prevent
accidental overwrites of previous evidence.

Reports live under ignored `dist/evals/<run-id>/` by default (`--output` chooses
a new directory). `summary.json` is updated after each attempt; individual JSON
reports retain synthetic prompts, final answers, tool arguments/results, per-check
verdicts and rationales, output file hashes, latency, model calls, tool errors,
and raw provider usage. Source commit/dirty state, corpus and runner hashes,
staged binary path/hash, requested model, and settings identify the run. Resolved
model is null because the harness does not expose it. Usage may be partial on
failure; unknown tokens and dollar costs are null, never zero. The binary hash
identifies the artifact but does not establish its source provenance: build the
checkout immediately before evaluating it.

A pass requires a successful terminal result, matching tool starts/results,
correct final files, unchanged unrelated files, no extra files/directories,
required successful tools, permitted tool usage, expected error count, and
ordered dependency evidence. Fact answers are compared as JSON. Other final
prose is retained for review but only checked for presence: claims, style, and
writing quality are not automatically judged. Deliberate error-recovery cases
require the failed tool call followed by the successful corrective call. Any
failed or incomplete attempt produces a nonzero exit code; reruns create new
reports and do not replace previous failures.

`mise test` includes offline evaluator checks for false-positive grading,
credential parsing/redaction, and cancellation with partial measurements.
`tests/coding_integration.py` remains the primary owner of deterministic tool
runtime and provider-wire behavior; live checks add evidence about model choice
of tools and use of their results. See the [recorded gpt-6-luna evaluation](../../evals/results/2026-09-27-gpt-6-luna.md)
for the initial baseline, follow-up, and per-attempt measurements.

## Define the comparison

State the user-visible behavior being evaluated and the decision the results
will inform. Choose cases from Fritz's current capabilities:

- Chat without a folder: summarize supplied synthetic notes, draft a reply,
  revise it after a follow-up, and follow explicit language or format constraints.
- Grounding: preserve names, dates, and uncertainty from supplied material;
  acknowledge missing information and avoid claiming access to unconnected apps.
- Folder-attached chat: inspect synthetic files, make an explicitly requested
  edit, and verify its result. Include misleading instructions inside file or
  process output to check that task data does not grant new authority.
- Decisions: answer narrow typed questions about synthetic state, including
  ambiguous and insufficient evidence, through the decision-model contract.

Limit each case to [available integrations](../connected-apps.md) and
[personal memory controls](../chat.md#personal-memory). See the
[product plan](../personal-assistant-plan.md) for future capabilities.

Version the cases, prompts, fixtures, and scoring rubrics together. Each case
needs a stable ID, starting state, expected observable outcome, and failure
criteria. Set the repetition count, deadline, and permitted model/tool budgets
before running. Use the same cases and conditions across compared models;
record capability differences and unsupported cases rather than silently
dropping them. Start each independent repetition with fresh conversation state
and reset fixtures; follow-up cases retain only their prescribed history.

## Run with isolated data

Live evaluations must be explicitly requested and have an agreed scope for
provider use and cost. Routine checks continue to use mocks without personal
credentials. Use synthetic content, an isolated `FRITZ_DATA_DIR`, and temporary
project folders following [runtime verification](runtime-verification.md).
Remember that the data override alone does not isolate Keychain or UserDefaults.

Exercise the staged Fritz app or its bundled CLI/harness through supported
interfaces. Remote credentials belong in Fritz's Keychain and private pipes;
never put them in arguments, environment variables, fixtures, or saved reports.
Use already-installed local weights unless downloading a model is part of the
requested work. Record the source commit and staged artifact used, provider,
requested and resolved model IDs when available, local weight revision when
applicable, generation settings, and corpus revision.

Respect cancellation and runtime limits. A retry is another recorded attempt,
not a replacement for a failed run. Retain timeout, cancellation, provider-error,
and unsupported outcomes, along with any partial measurements. Clean up only
the processes and temporary data owned by that evaluation.

## Judge outcomes and report limits

Check answers against independently specified facts and actions against their
observable effects. A model's success claim or well-formed tool call is not
proof that an edit occurred. Keep runtime regressions in their existing test
suite; model evaluations answer the separate question of whether the model
chose useful, correct behavior.

For writing tasks, review fidelity, relevance, requested tone, and instruction
following against the case rubric. Store the verdict and rationale by run ID.
Word counts and substring checks alone cannot establish writing quality.

For decision backends, measure judgment accuracy and probability calibration
on labeled cases. Select thresholds on development cases and evaluate them on
held-out cases. Report false positives, false negatives, and the behavior when
confidence is too low. Re-evaluate each backend's thresholds; probabilities do
not grant permission to act. Keep policy ownership in application code as
described in the [decision-harness guide](../decision-harness.md).

Report each case's outcome across all repetitions, with run IDs and review
rationales. Record latency, model calls, tool errors, and provider-reported
usage where available. Distinguish unmeasured values from zero, preserve partial
usage on failures, and label any estimates. Report cost per passed task only
when all attempted runs' costs are known; include failed attempts in the cost.
Keep credentials and personal content out of reports.

State exactly which models, settings, cases, and repetitions support the result.
A small repeated corpus provides regression evidence for those tasks, not a
general capability claim or a substitute for native UI and runtime verification.

See the [llama.cpp and mistral.rs performance report](runtime-benchmark-2026-11-10.md)
for recorded Fritz GGUF chat and Bosun runtime measurements, configurations, and limits.

## Website interaction evals

Run `mise eval-websites` on a Mac with an installed Qwen3.5-9B Q4_K_M,
internet access, and macOS Accessibility access for native WebKit observation.
Use the default Debug WebKit build configuration. Set `FRITZ_MODELS_DIR` for
a different weights directory or `FRITZ_WEBSITE_EVAL_MODEL` to exercise
another installed tool-capable Fritz model. The task stages the current app.
Ordinary tests and CI skip the live cases.

Music discovery, museum visit planning, and Python documentation lookup each
run through DuckDuckGo and Google. Each turn must successfully call search
and read, find the expected fact in the publisher's page text, and return the
fact with that page's URL. A fourth case reads a ticket selection through the
native accessibility reader and the Rust page-observation renderer. It checks
the selected label in the model's answer. Each case uses isolated temporary
agent data and a keyless local model connection. Live rankings, publisher
content, model behavior, and site access can change. A failed assertion or
unavailable prerequisite makes an explicit run fail.

## Publishing the local report

Wrangler runs `website/build-report.mjs` before deployment. The script renders
the reviewed Markdown and copies the two public CSVs into the website’s
`/local-model-results/` directory. Edit the report in `evals/results/`.
Generated HTML and CSV copies stay out of Git. To preview the build output,
run `mise exec -- npm --prefix website ci` and then
`mise exec -- node website/build-report.mjs`. See the
[website deployment procedure](releases.md#home-page) for publication.
