# User request

why does the model catalog show 8k all the time.. is this because the kv cache can only be that big?

## Follow-up

yeah remove the 8k cap and let Fritz figure out the largest safe context window based on available memory for each model

## Delegated prompt

Monitor the ready PR for codex/automatic-local-context in gabriel/fritz through completion using GPT-6 Luna. Investigate failures, fix regressions from this change, run affected checks, commit and push fixes, and monitor each new head until checks pass. Follow AGENTS.md, preserve unrelated changes and append any follow-up prompts to this change’s prompt log. Report the PR number, final commit, check results and exact blockers. Do not merge.
