# Simplify orchestration

## User requests

What are worker agents in orchestration? do we need them?

Explain the routing.. don't we start with planning, then use decision model to choose worker or fast model for each task (if many)?

Let's simplify it like that. Keep just Enable Orchestration and the four model roles. Remove the separate toggles.

## Delegated verification

Monitor the ready PR on codex/gabriel/simplify-orchestration through completion, including Mac mini tests and both app builds. Follow AGENTS.md and keep tests off the local desktop. Investigate and fix any failures, commit and push fixes, then monitor each updated head until green. Report the checked SHA, results and blockers. Do not merge.

## Follow-up

Merge in this PR [https://github.com/gabriel/fritz/pull/376](https://github.com/gabriel/fritz/pull/376) and close it

## Delegated verification after integration

Monitor PR #377 again after the merge of #376 into codex/gabriel/simplify-orchestration. Verify the updated head through completion, including the Mac mini suite and both app builds. Follow AGENTS.md and keep tests off the local desktop. Investigate and fix failures, commit and push any fixes and monitor each updated head until green. Report the checked SHA, results and any blockers. Do not merge or close either PR.
