# Orchestration onboarding and controls

## User request

Setup the orchestration as part of the onboarding flow.
Make the orechstration window nicer UI... remove the open models list links etc.
Have a simple (default) interface and then an advanced setup with all the options configurable.

The simple interface is whether orchestration is enabled or not. And maybe some basic config.

## Delegated verification

Monitor the ready PR for gabriel/fritz branch codex/gabriel/orchestration-onboarding through completion, including the Mac mini checks. Follow AGENTS.md. Diagnose and fix failures caused by this change in the shared checkout, commit and push needed fixes, and monitor each new head. Report the final checked SHA, results and blockers. Do not run tests locally or merge.

## Follow-up requests

I think we should have Plan Model (best model), Decision Model (evaluate decisions model), Worker Model (good model), Monitor Model (cheapest model). Does this fit in with our orchestration skill at all? or should we have decision model pick the model to do any task?

Yeah let's do that. Update the orchestration skill, onboarding and UI to use those four roles and have the Decision Model route tasks. Default to Balanced.

## Delegated verification

Monitor PR #364 again for the new four-role routing commit on codex/gabriel/orchestration-onboarding. Follow AGENTS.md and use runner-ci. Diagnose and fix any failures caused by this change in the shared checkout, commit and push necessary fixes, and monitor each new head through completion. Report the final checked SHA, results and blockers. Do not run tests locally or merge.
