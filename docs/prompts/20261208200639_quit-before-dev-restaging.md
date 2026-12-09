# Quit Fritz before replacing the Debug bundle

> how to avoid this while testing

The attached screenshot showed Finder reporting that `FritzDebug2dcd2846` was no longer open.

> Can you make `make dev-open` quit the running debug app and wait for it to exit before replacing the bundle, so I don’t have to quit it manually each time?

## Delegated PR monitoring prompt

> Monitor the ready PR for the current branch through completion using GitHub checks and CI logs. If this PR causes a failure, diagnose it, make a focused fix in this checkout, verify it locally, commit and push, and monitor the updated head through completion. Report the latest head SHA, all required check results, and any exact blockers. Keep the PR open and do not merge it. The parent is running the local restart test and repository checks.

> Please preserve `make dev-open` as the user explicitly asked for that entry point, using a minimal compatibility target if main deleted it, alongside the new mise task. Send me a message as soon as edits are stable so I can rerun the focused app check and repository checks while you monitor CI.
