# Liquid Glass buttons in the project editor

## User request

All buttons should be liquid

The screenshot shows Advanced…, Cancel and Save in the Project Settings footer.

## Delegated verification

Monitor the ready PR for gabriel/fritz on codex/project-liquid-buttons through completion, including Mac mini tests and builds. Follow AGENTS.md and use runner-ci for tests. Investigate and fix failures caused by this change, commit and push fixes, and monitor each new head through completion. Report the final SHA, checks and any blockers. This prompt is logged. Do not merge.

## Delegated follow-up

Please apply the exact CI repair from PR #369 as a separate commit on #371, limited to the net changes to .github/workflows/public-ci.yml, scripts/build-cache.py and docs/agents/runtime-verification.md. Exclude release changes. If the fix is already merged into main, integrate main instead. Log this follow-up in docs/prompts/20261221144505_project-liquid-buttons.md, review, push and monitor the new head through completion.
