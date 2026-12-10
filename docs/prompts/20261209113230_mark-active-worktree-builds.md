# Mark active worktree builds

## User request

> For all projects using \~/Builds/Machine/.. if building a worktree put a .active file in the dir to help denote that it is in active use. If it exists, then touch it to make sure it's modified date gets updated.

## Follow-up

> These AGENTS.md instructions replace all previously provided AGENTS.md instructions.
>
> Create a branch and PR. Commit and push changes when completing a task. If there are no code changes, don't create a PR. In a sub-agent, monitor the PR and fix failures. If a PR changes after a successful run, monitor the PR again in a sub-agent to make sure it passes.
>
> Log each change's user requests and delegated prompts in a separate file under `docs/prompts/`, named `YYYYMMDDHHMMSS_{short-prompt-name}.md`. Use the current local time in 24-hour format for the sortable prefix and a descriptive lowercase hyphenated name. Append follow-up prompts for the same change to that file.
>
> When building a Git worktree that uses `~/Builds/Machine/`, run `touch` on `.active` in each worktree-specific build directory under that root before starting the build. This creates the marker on first use and refreshes its modification time on subsequent builds.

## Delegated prompt

> Monitor the Fritz and REL pull requests for worktree .active markers after I send the PR numbers. Watch checks to completion for the current heads. Diagnose failures and fix regressions caused by this change on the relevant branch, then push and monitor the new head. Report unrelated failures with evidence and report final check status for each PR. Follow the .active convention for any worktree builds and append any further delegated prompts to the change log.

## Follow-up

> [https://github.com/gabriel/fritz/pulls](https://github.com/gabriel/fritz/pulls)
> Fix and merge these PRs

## Delegated prompt

> Own PR #290 end to end including fixing, updating to main, verifying, pushing, monitoring CI and merging when green. Use an isolated worktree, log this delegated prompt and user request. Report outcome. Coordinate if needed.
