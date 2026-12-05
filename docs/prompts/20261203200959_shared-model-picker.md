# Shared model picker

## User request

> For model selector always use the model picker

The attachment shows the Default model dropdown in Inbox → New Request.

## Delegated prompt

> Monitor the ready PR from `codex/shared-model-picker` until every GitHub check finishes on its current head. Diagnose failures and fix any caused by this change, then commit, push, and monitor the new head. The local Xcode/Swift versions differ from the reference renderer. If CI reports the intended local provider editor snapshot changes, inspect the CI images and update only the affected references from the CI artifacts. Keep unrelated snapshots unchanged. Report the final commit and check results, with exact blockers for unrelated failures.

## Delegated follow-up

> The unchanged checkout reproduced all 22 local snapshot mismatches. A pixel comparison found changes only in the six light/dark images for the Fritz editor, the available Fritz editor, and the Ollaya editor. If CI confirms those changes, include this prompt log alongside the six reviewed reference updates.

## User follow-up on 2026-12-05

> Review github.com/gabriel/fritz PR 260 (codex/shared-model-picker -> main) and make the smallest safe fix for the attached failing CI.
>
> Use gh to inspect the failing CI and make the smallest safe fix. Once everything is fixed, commit and push it.

The reported checks were the canceled Mac mini job and the aggregate Libraries, app, and runtime failure.

## Delegated monitoring follow-up

> Monitor the unchanged PR head and the main workflow on the same runner. Use `--repo github.com/gabriel/fritz` with GitHub CLI PR and workflow commands. Check whether the stale checkout lock clears, then monitor the retry and identify any actionable failures. Continue monitoring the new PR head once the package authorization fix is pushed.
