# Shared Mac mini CI for Fritz

## User request

> Can you also update Fritz to use the shared runner-ci setup from macos-release? And rel too.

## Delegated prompt (GPT-6 Luna)

Monitor the ready PR for gabriel/fritz on codex/shared-mac-runner as GPT-6 Luna in /Users/gabe/.codex/worktrees/cbd4/fritz. Verify the latest head through completion including catalog, both macOS Debug editions, Rust, Swift, snapshots, runtime and the final check. Follow Fritz AGENTS.md. Run tests only via the Mac mini as runner-ci. Diagnose and fix failures caused by this change in Fritz, commit and push those fixes and monitor the new head. Report shared tooling, preexisting or host issues to me. Do not merge, publish, change the host, use personal credentials, run local tests or launch a local app. Keep private internals out of this public repo. The user request and this prompt are logged in docs/prompts/20261226214209_shared-mac-runner.md. Report the tested commit and outcomes.

## Delegated follow-up (GPT-6 Luna)

Fritz main changed during the migration. I cancelled my obsolete queued dispatch 52065427890 and am merging main into the branch myself. Please monitor the updated PR #414 head and its automatic CI once pushed, following the same instructions. No action needed on the cancelled dispatch.

## Delegated follow-up (GPT-6 Luna)

I updated Fritz PR #414 to the shared queued-run fix. I am dropping the superseded queued job if it is still waiting. Monitor the latest PR head through completion and ignore obsolete runs, including the aggregate check on a cancelled run. Follow the same scope and test rules. This message is logged.

## Delegated follow-up (GPT-6 Luna)

I have added a real WebKit Debug smoke launch with fresh data under the shared session and disposable Keychain in Fritz PR #414. Please monitor the new head and verify launch, shutdown, component previews and the full check suite. Follow the original monitoring and runner-only instructions. If the new launch fails, send me the relevant logs before making any code change. This follow-up is logged.

## Delegated follow-up (GPT-6 Luna)

Please recheck gabriel/fritz PR #414 as GPT-6 Luna after I repin it to the shared monitor change at 3995cf9. Verify the final commit passes both macOS builds, the actual smoke launch, Swift, Rust and snapshot tests, gallery previews and the required gate. Follow Fritz AGENTS.md and run tests only on the Mac mini as runner-ci. Fix any newly introduced Fritz failures, commit and push fixes and recheck. Do not merge, publish, change the host or launch a local GUI. Prefer the GitHub connector and allow at least a minute between polls. This prompt is logged.

## User follow-up

> Go ahead and merge all four in the order you recommended and make sure CI stays green.

## Delegated follow-up (GPT-6 Luna)

As GPT-6 Luna, monitor gabriel/fritz #414 after I push the final prompt-log update. Verify the new PR head and then the exact main commit after I merge, including both Debug builds, the smoke launch, Swift and Rust checks, previews and required gate. Report each completed stage or failure promptly, diagnose and fix any failure on the open PR branch and recheck. Leave merging and post-merge changes to me. Follow Fritz instructions, use only runner-ci for tests, and do not launch apps locally, change the host or publish. Allow at least a minute between polls. This prompt is logged.
