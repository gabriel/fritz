# Decision tool and local model status

## User request

Change the Settings Decision section to have "Enable Decision Tool" and if enabled have the picker. If not enabled don't include the decision tool.
If we do run a decision model locally, we should include that in the status top right overlay

## Delegated verification

Monitor the PR for the Settings decision tool switch and local model status on the pushed branch through completion. Pass --repo github.com/gabriel/fritz to all GitHub CLI commands. Follow AGENTS.md and use runner-ci for tests. Fix failures introduced by this change with minimal edits, commit and push any necessary fixes, then monitor each new head until green. Report the head, checks and blockers. This prompt is logged. Do not merge.
