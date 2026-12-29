# Publish one catalog score for both websites and apps

## User requests

> when a PR is merged does it update everywhere, website, apps, etc?

> Yeah let's centralize scoring in the catalog so the websites and apps all use the same score. Fix the publishing issue too and make sure future merges update everything automatically.

## Follow-up on automatic publishing

> i want it to be as automatic as possible

## Delegated PR monitoring

> Monitor every automatic check on the open gabriel/fritz PR for codex/catalog-scores until completion using GitHub CLI. Work only in /Users/local/projects/fritz-catalog-scores. Diagnose failures and coordinate with me before editing. Fix change-related failures, commit and push any necessary fixes and recheck each updated head until green. Preserve access controls, CI coverage and unrelated work. Do not merge, deploy, publish, change runners, launch apps or run GUI tests locally. Clean up any processes you start. Report the verified head, checks and run links. This prompt is logged in docs/prompts/20261228221129_publish-catalog-scores.md.

## Merge request

> merge all

### Delegated checks before merging

> Monitor the updated PR gabriel/fritz #432 with GitHub CLI until all automatic checks on the updated head finish. Report the exact SHA and run link. Diagnose any failures and coordinate with me before editing. Fix related failures in /Users/local/projects/fritz-catalog-scores, commit, push and recheck any changed heads. Do not merge, deploy, change runners or launch apps. Clean up your processes.

### Delegated checks for merged dependencies

> Recheck gabriel/fritz #432 after pinning the merged catalog and shared component. Monitor the new head with GitHub CLI until all PR checks finish. Diagnose failures and coordinate with me before editing. Fix related failures in /Users/local/projects/fritz-catalog-scores, commit, push and recheck as needed. Do not merge, deploy, change runners or launch apps. Clean up your processes and report the head and run link.
