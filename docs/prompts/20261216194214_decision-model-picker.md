# Decision model picker

## User request

Also we need to have to choose a decision model... I think add a button which shows the current decision model and it selecting opens up a model picker with decision models filtered.

## Delegated CI monitoring

Monitor the open PR on codex/decision-model-picker through completion. Follow AGENTS.md and use runner-ci for tests. Diagnose and fix any failures caused by this change, commit and push necessary fixes, and monitor each new head until green. Report checks, head SHA and any blockers. This prompt is already logged. Do not merge.

## User follow-up

we need better UX here... 1 button/display for models... I think we need a segmented control at the top.. the "main" model and the "decision" model.. maybe use "LLM" instead of "main".

The 1 display should be "{LLM} + {Decision}" with the short name for Decision... create short names for every model in the catalog... "Kev 1.0" is a short name.. "Astra 6.3", "Deepseek 4.1".. if it is a version/fork of the model, use a unique symbol for it after.. be creative.

## Delegated follow-up

Monitor PR #341 again through completion for the unified model picker and catalog short names on the new head. Follow AGENTS.md, use runner-ci for tests, fix any failures caused by the change, commit and push necessary fixes, and monitor each new head until green. Report checks, head SHA and any blockers. The prompt is already logged. Do not merge.
