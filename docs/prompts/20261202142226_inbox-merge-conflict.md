# Inbox merge conflict

> Review github.com/gabriel/fritz PR 247 (codex/global-inbox -> main) and resolve the attached merge conflict blocker with the smallest safe changes.
> Locate the repository and checkout for the selected pull request before making changes. Pass --repo github.com/gabriel/fritz to GitHub CLI commands.
> Start from the attached merge conflict context. Then use gh pr view and local git state to confirm the current merge blocker before changing code.
> Fetch the latest base branch, merge or rebase as appropriate for this repository, resolve the conflicts, and avoid unrelated refactors.
> Use apply_patch for manual edits to conflicted text files so the changes appear as inline diffs. Continue using Git for merge/rebase operations and the repository's prescribed tools for generated files.
> After resolving conflicts, run the narrowest relevant verification, commit and push the resolution, and summarize the conflict and result.
> Resolve the PR merge conflicts, then commit and push the fix.

## Delegated PR monitoring

> Monitor PR #247 after the merge-conflict resolution push. Pass --repo github.com/gabriel/fritz to all GitHub CLI commands. Verify the new exact head and CI outcome. Dispatch the existing CI workflow if the automatic run does not appear, and coordinate any fixes with me before editing.
