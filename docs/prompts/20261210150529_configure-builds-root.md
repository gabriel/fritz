# Configure the build storage root

## User request

> Move the \~/Builds/  to the /Volumes/External drive. We'll need to modify all the scripts (in all the git repos in projects etc) using it.. perhaps they should all ready an env var that specifies "/Volumes/External/Builds/" instead of hardcoding.

## Delegated instruction

> Monitor the configurable build storage pull requests for REL and Fritz until checks finish. Diagnose failures and fix those caused by this change. Coordinate edits with the parent before changing a branch, log follow-up prompts, and recheck every changed head. Report the PR URLs, tested commit hashes, and final check status.

## Monitoring follow-up

> PRs are REL https://github.com/rel-me/rel/pull/934, head b4ec1163, and Fritz https://github.com/gabriel/fritz/pull/302, head fda372c. Worktrees are under ~/.codex/worktrees/configurable-builds-root/{rel,fritz}. The REL branch may need `git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push` for workflow scope. Keep the moved build tree untouched while I handle physical cutover and local smoke verification.
