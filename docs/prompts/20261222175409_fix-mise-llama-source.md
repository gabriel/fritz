# Repair local environment setup

## User request

Fix this project's local environment setup.

The original worktree setup failed before its thread could start. Do not continue the original user request. Start a one-off repair task in this new worktree without running the broken setup automatically. Paths in the failure output refer to the original source or failed worktree, so edit the corresponding files in this current repair worktree. Inspect the selected local environment config and related setup files, reproduce the failure manually if useful, make the smallest source-controlled fix, verify the setup succeeds, and leave the proposed fix here for user review before they retry the original task. If the fix should not be made automatically, explain exactly what the user should change.

The selected `.codex/environments/environment.toml` ran `mise setup` with mise 2026.8.8. It exited with code 1 because `path` was undefined in `{{ tools['llama-cpp'].path }}`.

## Delegated verification

Monitor the ready gabriel/fritz PR on codex/fix-mise-llama-source through completion using the automatic CI run, including runner-ci. Follow AGENTS.md. Fix failures caused by this repair, commit and push any fixes, and monitor each new head. Report the final SHA, check results and any blockers. Do not merge or resume the original task. This delegated prompt is already logged.
