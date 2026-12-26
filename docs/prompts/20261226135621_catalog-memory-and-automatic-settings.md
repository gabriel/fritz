# Catalog memory estimates and automatic chat settings

## User request

> The catalog says a 32GB est. RAM model "Likely fits" but this sin't true.. I think only 75% of memory is available to it and then other programs might take some space too. Also it shows "Auto" for context everywhere and has checkbox for 8bit chat KV Cache but we want it all to be automatic. So remove those both.
> Fix catalog.

## Delegated prompt for GPT-6 Luna

> Monitor the ready pull request on gabriel/fritz branch codex/catalog-memory-and-automatic-settings using GPT-6 Luna. Work only in /Users/gabe/.codex/worktrees/39e3/fritz. Check every automatic job on the latest head, including the Mac mini tests, catalog, and aggregate checks. Fix failures caused by this change, commit and push necessary corrections, and monitor the new head until green. Follow AGENTS.md and use the Mac mini for tests. Do not merge, deploy, launch apps, download models or access secrets. Report the final SHA, job results and any blockers. This prompt is logged in docs/prompts/20261226135621_catalog-memory-and-automatic-settings.md.

## Follow-up after merging the catalog refresh

> Monitor gabriel/fritz PR #410 again on GPT-6 Luna after integrating the upstream catalog refresh into the previously green PR. Work only in /Users/gabe/.codex/worktrees/39e3/fritz. Check every automatic job on the new latest head, including the Mac mini tests, catalog and aggregate checks. Fix failures caused by this change, commit and push necessary corrections, and monitor until green. Follow AGENTS.md and use the Mac mini for tests. Do not merge, deploy, launch apps, download models or access secrets. Report the final SHA, job results and any blockers. This prompt is logged in docs/prompts/20261226135621_catalog-memory-and-automatic-settings.md.

## User follow-up

> fix/merge both

## Delegated prompt for the merge

> Monitor gabriel/fritz PR #410 on GPT-6 Luna after the latest main branch was integrated for the requested merge. Work only in /Users/gabe/.codex/worktrees/39e3/fritz. Check all jobs on the newest head, including the Mac mini tests and aggregate result. Follow AGENTS.md and use the Mac mini for tests. Fix any failures caused by the PR, commit and push necessary corrections, and keep monitoring until all jobs pass. Do not merge, deploy, launch apps, download models or access secrets. Report the final SHA, checks and any blockers. This prompt is logged in docs/prompts/20261226135621_catalog-memory-and-automatic-settings.md.
