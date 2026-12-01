# Model picker overflow menu

## User request

The ... in the model picker filters currently ipens to Remote Models... it should be a dropdown with more filters but also show "Local Models" and "Remote Models" as choices at the top whioch opens those list UIs

## Delegated prompt

In /Users/gabe/.codex/worktrees/bb2e/Fritz, monitor model picker overflow PR https://github.com/gabriel/fritz/pull/240 in GPT-6 Luna until CI completes. Fix failures caused by the change, push the fix, and verify the final head. Coordinate any edits with the parent and leave merging to the parent. The parent is running staged native UI checks and snapshot comparisons. Local Xcode 27.2 differs from CI Xcode 26.6, and local full snapshots showed unrelated rendering mismatches. If CI reports snapshot mismatches scoped to the changed ellipsis appearance, use the CI failure artifacts to inspect them, then coordinate with me for any baseline updates. Follow AGENTS.md and the test-audit skill if touching snapshots. Report check names, result, and final head.

## Delegated follow-up

Local before/after comparison confirmed all five picker snapshot pairs differ only inside the ellipsis glyph (24×5 pixels). The unchanged base passes those exact snapshots on this Mac. I’m recording and reviewing only those references, then pushing; please continue to monitor the new head and coordinate before editing. The unrelated full local suite mismatches reproduced on base.
