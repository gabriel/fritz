# Stabilize chat selection

## User request

> when i click a chat or select the + button. it seems like it double selection

## Delegated prompt

> Monitor the ready Fritz PR for branch codex/chat-selection-stability in /Users/gabe/.codex/worktrees/7652/Fritz using GPT-6 Luna. Verify required checks for the current head and report the PR number, head SHA, and results. Diagnose and fix failures caused by this change, commit and push fixes on the same branch, and monitor the new head. Report unrelated blockers. Do not merge.

## Delegated follow-up

> Monitor the updated head of Fritz PR #233 using GPT-6 Luna. The new commit fixes the sidebar selection binding following native reproduction. Verify terminal CI results for the updated head. Diagnose and fix failures caused by this change, commit and push fixes on the same branch, and monitor each resulting head. Report unrelated blockers. Do not merge.

## Delegated follow-up

> Rerun the failed CI jobs once on the unchanged head and monitor to terminal status. If the Swift compiler crash recurs, report exact compiler/runner and failing primary file before changing code.

> Fix the recurring Swift compiler crash by spelling the Binding setter as `set: { id in workspace.selectFromSidebar(id) }` while preserving the synchronous call. Append this delegated prompt to the existing docs/prompts file, commit and push, then monitor the resulting head.
