# Liquid Glass buttons in the project editor

## User request

All buttons should be liquid

The screenshot shows Advanced…, Cancel and Save in the Project Settings footer.

## Delegated verification

Monitor the ready PR for gabriel/fritz on codex/project-liquid-buttons through completion, including Mac mini tests and builds. Follow AGENTS.md and use runner-ci for tests. Investigate and fix failures caused by this change, commit and push fixes, and monitor each new head through completion. Report the final SHA, checks and any blockers. This prompt is logged. Do not merge.

## Delegated follow-up

Please apply the exact CI repair from PR #369 as a separate commit on #371, limited to the net changes to .github/workflows/public-ci.yml, scripts/build-cache.py and docs/agents/runtime-verification.md. Exclude release changes. If the fix is already merged into main, integrate main instead. Log this follow-up in docs/prompts/20261221144505_project-liquid-buttons.md, review, push and monitor the new head through completion.

## Follow-up request

Can we use a button component that enforces this style correctly. This makes it easy to track correct usage of the style. Same with other components that you think would benefit too.

## Delegated verification

Monitor PR #371 again for the shared button and icon components on the latest pushed head. Follow AGENTS.md, use runner-ci for tests, investigate failures and fix any caused by this change. Commit and push fixes and monitor each new head until green. Report the final SHA, checks and blockers. This prompt is logged. Do not merge.

## Delegated follow-up

Monitor the latest head of PR #371 including the documentation correction to the component search. Keep the same verification and failure-fix instructions. This prompt is logged.
