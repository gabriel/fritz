# User request

make beta publishing more resilient for both Fritz and Hancho so GitHub timeouts and new commits to main during notarization don't block future betas or require manual intervention

## Delegated prompt (GPT-6 Luna)

Monitor the new gabriel/fritz PR on codex/resilient-beta-publication in /tmp/fritz-beta-1231 through CI completion. Fix CI failures on this branch only, commit and push if needed, and monitor the new head again. Follow repository instructions and use only docs/prompts/20261231142452_resilient-beta-publication.md for this change. Do not merge, deploy or publish. Report final head and checks.

## Follow-up prompt

Fix CI: update the mocked publisher in `tests/test_release_tasks.py` to accept the new `access_checked` keyword passed by the pinned macos-release tool. Commit and push the focused fix, then monitor CI on the new head.
