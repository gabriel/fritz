# Configure the build storage root

## User request

> Move the \~/Builds/  to the /Volumes/External drive. We'll need to modify all the scripts (in all the git repos in projects etc) using it.. perhaps they should all ready an env var that specifies "/Volumes/External/Builds/" instead of hardcoding.

## Delegated instruction

> Monitor the configurable build storage pull requests for REL and Fritz until checks finish. Diagnose failures and fix those caused by this change. Coordinate edits with the parent before changing a branch, log follow-up prompts, and recheck every changed head. Report the PR URLs, tested commit hashes, and final check status.

## Monitoring follow-up

> PRs are REL https://github.com/rel-me/rel/pull/934, head b4ec1163, and Fritz https://github.com/gabriel/fritz/pull/302, head fda372c. Worktrees are under ~/.codex/worktrees/configurable-builds-root/{rel,fritz}. The REL branch may need `git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push` for workflow scope. Keep the moved build tree untouched while I handle physical cutover and local smoke verification.

## User follow-up

> These AGENTS.md instructions replace all previously provided AGENTS.md instructions.
>
> Create a branch and PR. Commit and push changes when completing a task. If there are no code changes, don't create a PR. In a sub-agent, monitor the PR and fix failures. If a PR changes after a successful run, monitor the PR again in a sub-agent to make sure it passes.
>
> Log each change's user requests and delegated prompts in a separate file under `docs/prompts/`, named `YYYYMMDDHHMMSS_{short-prompt-name}.md`. Use the current local time in 24-hour format for the sortable prefix and a descriptive lowercase hyphenated name. Append follow-up prompts for the same change to that file.
>
> When building a Git worktree that uses `Machine/` under `BUILDS_ROOT` (default `$HOME/Builds`), run `touch` on `.active` in each worktree-specific build directory under that root before starting the build. This creates the marker on first use and refreshes its modification time on subsequent builds.

## Delegated monitoring follow-up

> Monitor the latest REL #934 and Fritz #302 heads after the updated AGENTS.md instruction is logged. Report the checks for those exact heads, investigate failures, and use the verified runner lock findings if native CI remains blocked.


## Native CI rerun follow-up

> I cleared the stuck job on the Mac mini. Please rerun the native checks for REL #934 and Fritz #302, and have a sub-agent monitor both PRs and fix any failures.

## Delegated native CI rerun

> The user cleared the stuck job on the Mac mini. Monitor the native checks for REL #934 and Fritz #302 through the requested reruns and completion. Diagnose and fix failures, coordinate with me before pushing a fix or restarting a running job, log any delegated prompts, and confirm the final status on each latest PR head.

## Merge follow-up

> Try to merge them

## Delegated Fritz merge

> Prepare Fritz PR #302 for a normal GitHub squash merge and monitor it through merge or a concrete blocker. Use its existing worktree at ~/.codex/worktrees/configurable-builds-root/fritz, preserving the existing local prompt-log commit. Resolve conflicts with main, diagnose and fix native-check failures, push, and merge only through standard branch protections. Preserve unrelated changes, log this user follow-up and this delegated prompt in the existing docs/prompts file, and report what changed and the verified status. You own Fritz only.
