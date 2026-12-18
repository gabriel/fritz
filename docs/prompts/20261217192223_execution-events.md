# Persist versioned orchestration events and show worker timelines

## User request

> Review the architecture.. are there any improvements we could make... is this how you would design it from scratch?

> Save this review to refer to it later and then implement all 5 PRs

Part 2 of the [architecture review](../architecture-review.md).

## Delegated CI prompt

Monitor the five stacked orchestration PRs on codex/gabriel/{execution-contracts,execution-events,worker-data-policy,worker-model-registry,worker-verification} in gabriel/fritz as they appear. Check automatic PR CI including the Mac mini on each latest head. Diagnose failures and prepare targeted fixes in /tmp as patches for me to apply to the correct branch. Do not modify my working tree, commit, push, merge, or run tests locally. Report failures promptly and confirm final green heads for all five.

## Merge follow-up

> Merge all

Realign #356 with main following the squash merge of #355. Preserve the tested code tree.

### Delegated CI prompt

Monitor new heads on #356 through #359 in gabriel/fritz as I realign each PR with main after squash merges. Report each green head and any failure promptly. Prepare targeted fixes in /tmp for failures, without changing the checkout or running tests locally. Keep monitoring until all four updated heads have passed. Original heads start with 7dc6bef, d2a702b, ec69b8e and c48e915, respectively.
