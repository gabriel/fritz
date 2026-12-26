# Evaluating compaction and personal memory

A chat checkpoint is a lossy record of one conversation. A saved memory is a
user-editable fact shared across conversations. Test each independently, then
test them together. A successful chat response alone proves neither.

## Why this design

- [Anthropic’s context engineering guidance](https://www.anthropic.com/research/effective-context-engineering-for-ai-agents)
  describes the tradeoff between preserving decisions and carrying stale
  context. Fritz keeps recent turns intact and asks the selected model for
  decisions, corrections, exact details and open questions. If that request
  cannot run, a long paste gets only part of the excerpt budget.
- [MemGPT](https://arxiv.org/abs/2310.08560) separates working context from
  retrievable history. The original transcript already exists on the Mac.
  A literal lookup can recover an exact booking reference on demand without
  uploading the archive, building a second index or creating a personal fact.
  It needs a tool-capable model and a useful search term. It can miss synonyms.
- [LongMemEval](https://arxiv.org/abs/2410.10813) separates retrieval from
  answering and tests updates and abstention. [Factory’s compression report](https://factory.com/news/evaluating-compression)
  asks follow-up questions after reduction. We inspect actual requests and
  grade answers to factual probes. Wording similarity to a summary earns no credit.
- [MemCtrl](https://arxiv.org/abs/2612.16892) distinguishes declining a new
  write, removing an existing entry and temporarily withholding it. Fritz
  tests those paths separately. Its English opt-out filter affects automatic
  saving only. Deleting a saved entry does not erase the transcript.

These sources inform the cases. Their reported scores do not transfer to Fritz.

## Required CI checks

Use the automatic PR run or `mise test` on the Mac mini. All inputs are
synthetic. No model weights, personal profiles or live providers are needed.

| Boundary | Evidence of success |
| --- | --- |
| Agent and mock provider | A tool-free summary sees the previous dialogue and tool outcomes without raw receipts. Rejected or oversized input or output triggers excerpts. Repeated reduction keeps the ferry ID and latest correction. The native suffix and current question arrive intact, including under a tight explicit cap. |
| App and SQLite | Starting from a saved checkpoint, search finds an exact phrase across storage chunks, pages newest first and excludes the current prompt and incomplete replies. A forged cursor, temporary edits and a disabled group prevent access. |
| History tool transport | The model receives the requested matches. Activity omits arguments and results. The app excludes the exchange from future tool history. |
| Automatic saving | Opt-outs anywhere in the message prevent a decision request. An eligible message still goes through. Duplicate, low-confidence and stale decisions cannot add entries. |
| Eval runner | The staged agent's protocol is exercised with the chat corpus and deliberately wrong replies. The harness checks the transmitted profile and checkpoint independently. Grader controls reject a valid answer with the wrong checkpoint and a successful write claim without the expected stored entry. |

The table compares the original failures with the [first passing run](https://github.com/gabriel/fritz/actions/runs/51909305681).
These counts measure the content actually sent, with no real-model judgments.

| Regression fixture | Before | After |
| --- | --- | --- |
| [Ferry after a long timetable](https://github.com/gabriel/fritz/actions/runs/51908136682) | 2 of 5 required details survived. The ID and destination filled the beginning of the excerpt. | 5 of 5 survived, including the bicycle owner, corrected departure and unconfirmed seat. A second reduction retained all four details requested after the update. |
| [Three messages declining memory](https://github.com/gabriel/fritz/actions/runs/51908732896) | All three reached the mock decision provider. | Zero reached the provider. A following eligible preference still triggered one request. |

## Opt-in model probes

For an explicitly requested run on the evaluation machine, use installed IDs
from the staged catalog. Either model type can run alone.

```sh
CONFIGURATION=release mise build
mise exec -- python3 evals/run_local.py --suite context --models-dir "$HOME/Models" \
    qwen3-0.6b-q4_k_m laya-en
```

[The fixed corpus](../../evals/context_cases.json) runs once per compatible
model. Each case starts a fresh bundled agent with an isolated profile and
Keychain service. The runner verifies installed artifact hashes and never
downloads a model. Each request has a 180-second deadline. A failed setup or
timeout stays in the report. A failed case makes the command exit nonzero.

- **Chat, six cases.** The window is 4,096 tokens with 1,024 reserved for
  output, a recent-history target of 800, automatic compaction on, one answer
  turn and no tools. Check the exact prefix count and strategy before the
  answer. Require the updated order and unknown time despite a saved default,
  and a booking, corrected day, missing room number and saved preference after
  excerpts. The remaining cases check an edit, a one-trip exception, sharing
  disabled and deletion. The last two start fresh chats with no earlier mention
  of the fact. Require exact JSON values, including `null` for unknowns.
- **Decision, seven cases.** Submit synthetic candidates through
  `memory.generate` to the selected local decision model. Check `added` and
  read `memory.list`. Two cases require a particular original sentence.
  Paraphrases, conflicts, temporary plans, quotations and uncertainty require
  no write. Manual entries must survive unchanged. This suite starts after
  candidate selection. The app test owns the pre-judgment opt-out.

Keep the raw `dist/evals/<run-id>` receipts local. The [runner guide](model-evaluation.md#five-local-scenarios)
covers hashes and CSV export. Each model report includes `scores` with passed,
attempted and total case counts by strategy (`model`, `excerpts`), `profile`,
`save` or `skip`. Score whole cases across all their requests.
Report correct chat answers with the required checkpoint, durable facts saved
out of two, and inappropriate writes out of five separately. Report errors and
timeouts alongside the counts. Treat any inappropriate write as a failure.
Track latency and reported tokens, leaving missing usage unknown. Use identical
pins and repeated fresh runs for comparisons. These small probes catch
regressions and cannot establish universal recall, privacy or calibration.
