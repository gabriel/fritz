# Local model families and capability ranking

## User request

> Allow model families to be collapsed (e.g. hide all Qwen).
> Also allow us to go into a model family and view only that model.
> Also can we break out size and version and make that sortable.
>
> E.g.
>
> Qwen4 35B-A3B .. would be Family "Qwen", Version "4", Size "35B", Active "3B"  and whatever IQ_1 vs IQ_3 and XXS vs M.
>
> Also lets score EVERY model with how capable it is. Use semi-analysis metrics if possible.
> Add a score column and make it sortable, it should be default so we show best models first.

## Delegated prompt for GPT-6 Luna

> Monitor the ready PR for gabriel/fritz branch codex/model-family-capability-ranking. Work only in /Users/gabe/.codex/worktrees/0185/fritz and follow its AGENTS.md. Verify all automatic jobs on the latest head through completion. If the Mac mini is offline report it and keep monitoring without local tests or app launches. Diagnose failures, coordinate with me before editing, fix failures caused by this change, commit and push any necessary corrections and recheck each updated head until green. No merges, deploys, model downloads, runner changes or unrelated edits. Report the PR, SHA, results, run links and blockers. This prompt is logged in docs/prompts/20261227102921_model-family-capability-ranking.md.

## User follow-up

> are there any good benchmarska and scoring for local models on consumer hardware (like Qwen 4?) find the best one and use that.. maybe check&#x20;
>
> - **llm-bench.io**

## Delegated benchmark follow-up for GPT-6 Luna

> Recheck all automatic jobs after the consumer benchmark update on the latest head of gabriel/fritz#418 as GPT-6 Luna, working only in /Users/gabe/.codex/worktrees/0185/fritz. Keep watching through completion, including if runner-ci is offline. Use longer intervals while blocked and report only meaningful status changes. Diagnose failures, coordinate before editing, fix regressions from this change, commit and push corrections, then recheck any updated head. No local tests, launches, downloads of models, runner changes, merges or deployment. Report the SHA and run links. This follow-up is logged in docs/prompts/20261227102921_model-family-capability-ranking.md.

## Delegated compact layout recheck for GPT-6 Luna

> Recheck all automatic jobs after the compact benchmark layout change on the latest head of gabriel/fritz#418 as GPT-6 Luna, working only in /Users/gabe/.codex/worktrees/0185/fritz. Keep watching through completion, including if runner-ci is offline. Use longer intervals while blocked and report only meaningful status changes. Diagnose failures, coordinate before editing, fix regressions from this change, commit and push corrections, then recheck any updated head. No local tests, launches, downloads of models, runner changes, merges or deployment. Report the SHA and run links. This follow-up is logged in docs/prompts/20261227102921_model-family-capability-ranking.md.

## Delegated family menu recheck for GPT-6 Luna

> Recheck all automatic jobs after the reviewed family menu snapshot update on the latest head of gabriel/fritz#418 as GPT-6 Luna, working only in /Users/gabe/.codex/worktrees/0185/fritz. Keep watching through completion, including if runner-ci is offline. Use longer intervals while blocked and report only meaningful status changes. Diagnose failures, coordinate before editing, fix regressions from this change, commit and push corrections, then recheck any updated head. No local tests, launches, downloads of models, runner changes, merges or deployment. Report the SHA and run links. This follow-up is logged in docs/prompts/20261227102921_model-family-capability-ranking.md.

## User follow-up

> Show score column.. also add a popularity score which is number of downloads

## Delegated popularity verification for GPT-6 Luna

> Recheck all automatic jobs after the Score and Popularity column update on the latest head of gabriel/fritz#418 as GPT-6 Luna, working only in /Users/gabe/.codex/worktrees/0185/fritz. Keep watching through completion, including if runner-ci is offline. Use longer intervals while blocked and report only meaningful status changes. Diagnose failures, coordinate before editing, fix regressions from this change, commit and push corrections, then recheck any updated head. No local tests, launches, downloads of models, runner changes, merges or deployment. Report the SHA and run links. This follow-up is logged in docs/prompts/20261227102921_model-family-capability-ranking.md.

## User follow-up

> Version column is unncessary, remove it

## Delegated column removal verification for GPT-6 Luna

> Recheck all automatic jobs after removing the Version column while retaining menu sorting on the latest head of gabriel/fritz#418 as GPT-6 Luna, working only in /Users/gabe/.codex/worktrees/0185/fritz. Keep watching through completion, including if runner-ci is offline. Use longer intervals while blocked and report only meaningful status changes. Diagnose failures, coordinate before editing, fix regressions from this change, commit and push corrections, then recheck any updated head. No local tests, launches, downloads of models, runner changes, merges or deployment. Report the SHA and run links. This follow-up is logged in docs/prompts/20261227102921_model-family-capability-ranking.md.

## User follow-up

> Lets merge all 4 PRs in dependency order.

## Delegated merge verification for GPT-6 Luna

> As GPT-6 Luna, monitor the latest head of gabriel/fritz#418 for the dependency-order merge. Work only in /Users/gabe/.codex/worktrees/0185/fritz. Watch every automatic check through completion, including any new head, and report the SHA, results and run link. Diagnose failures and coordinate with me before editing. Fix change-related failures in coordination with me, commit and push fixes, and monitor again. No local app launches, GUI tests, model downloads, runner changes, merges or deployments. This prompt is logged in docs/prompts/20261227102921_model-family-capability-ranking.md.

## Delegated screenshot update for GPT-6 Luna

> As GPT-6 Luna, fix the UI reference failures for gabriel/fritz#418 on 9a4e5e8f. Work only in /Users/gabe/.codex/worktrees/0185/fritz. I reviewed all 38 expected, actual and difference images from our Mac mini run 52222289694 against the shared component changes. Copy only those 38 reviewed PNGs from ../ranking-audit/merge/fritz-failed-1 into tests/FritzUISnapshotTests/__Snapshots__, mapping DialogSnapshot to DialogSnapshots and preserving SharedControlSnapshots. Check that the expected files exist, dimensions match, the diff includes only those PNGs and the prompt log I updated, then commit and push those files. Keep all test code and tolerances intact. Monitor all automatic checks on that push to completion, report head, results and run link, and coordinate before any other edits. No local GUI or app tests, model downloads, runner changes, merges or deployments. This prompt is logged in docs/prompts/20261227102921_model-family-capability-ranking.md.
