# Introduce typed orchestration plans, task lifecycles and shared budgets

## User request

> Review the architecture.. are there any improvements we could make... is this how you would design it from scratch?

> Save this review to refer to it later and then implement all 5 PRs

Part 1 of the [architecture review](../architecture-review.md).

## Delegated CI prompt

Monitor the five stacked orchestration PRs on codex/gabriel/{execution-contracts,execution-events,worker-data-policy,worker-model-registry,worker-verification} in gabriel/fritz as they appear. Check automatic PR CI including the Mac mini on each latest head. Diagnose failures and prepare targeted fixes in /tmp as patches for me to apply to the correct branch. Do not modify my working tree, commit, push, merge, or run tests locally. Report failures promptly and confirm final green heads for all five.
