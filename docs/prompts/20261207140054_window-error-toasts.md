# Window error toasts

## User request

> Create a way to handle errors... use the way we do it in REL with toast for it's parent window\... create a separate swift framework for it in a new public repo... gabriel/swift-toast but also make it look liquid glass and if there are multiple toasts have them offset slightly like they are in 3d space... use swift-settings-ui as a recent guide on how to create new repo

The attached screenshot shows the Inbox error “This chat is no longer available.” and serves as a visual reference.

## Delegated prompts

> Monitor the ready Fritz pull request for branch `codex/window-error-toasts` and the ready swift-toast pull request for branch `codex/window-toasts`. Wait for checks on each current head, diagnose failures, and make focused fixes in the corresponding checkout if needed. Commit and push any fix, then monitor that PR again. Report final check names, status, and any blockers. Do not merge either PR or move a published tag. Notify the parent promptly of any swift-toast package fix so it can publish a new tag and repin Fritz.

### Visual verification follow-up

> I found a visual issue in native verification and am fixing the package now. Keep monitoring package PR #1 and verify the new head after I push. I will tell you when it is pushed. Fritz is still being prepared.

### CI snapshot diagnosis and repair follow-up

> Diagnose the Mac mini failures from CI evidence, check whether the same snapshots failed on the exact base commit, and investigate the separate Libraries, app, and runtime job failure. Compare baseline, PR, and tracked images and review toolchain provenance. Refresh only the affected references if the differences are rendering-only, update the reference provenance in UI verification docs, commit and push the focused repair, and monitor the updated PR head. Do not merge the PR or change package tags.

## Settings debug follow-up

> In Settings Debug view add a way to add toasts for testing, have different content so we can see them all

### Delegated prompt

> Monitor Fritz PR #270 after the Settings Debug test-toast change. Verify all checks on its new head, diagnose and fix failures in scope, and monitor any replacement head through completion. Coordinate with the parent before editing the shared checkout. Do not merge the PR.
