# Configure KV cache per local chat model

## User request

> can you try it through the actual Fritz UI too, with the same 8k context and quantized KV cache, and see if it generates a reply there?

The staged Fritz app completed a short Inkling 2 Mini IQ4_NL chat on the 32 GB M2 Pro at 8,192 tokens with the 8-bit cache. On earlier attempts, memory pressure interrupted startup or generation.

## Follow-up request

> quantize kv cache shouldn't be a global setting... it should be set with the model... in the model catalog give hints about when quantized KV cache is needed to run on the system hardware.

## Follow-up request

> and all that remove old quantize setting and code supporting that... we don't need backwards compatibility

## Delegated prompt

> In GPT-6 Luna, monitor the ready per-model KV cache PR through its required checks. Diagnose and fix failures caused by this change, push focused fixes, and verify the replacement head. Use a separate checkout for any edits and coordinate before running local builds. Report the exact check results or runner blocker. Leave merging to the parent.

## Follow-up delegated prompt

> PR #188 conflicts with the newly merged #187. I will resolve the merge conflict after the current local test run exits. Continue monitoring and verify the new head after I push it.
