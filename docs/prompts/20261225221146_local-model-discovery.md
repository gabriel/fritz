# Discovering local models

## User request

> I see local models I'm not interested in because they are very recent. I'm more interested in the best models that can run on my hardware, not necessarily the most recent although more recent is usually good because of model progression.
>
> Also it would be nice to group models into families too. We could have normal list and then alternative grouped view as well (segmented controls?).
>
> But I also want to see and try out other random models too so don't hide completely.
>
> So there are a lot of competing interests. Especially in the default display.
>
> Also I want to show details in the row (expanded) when a model is selected in the lists UI instead of a dialog over. With download buttons, and if downloading the progress indicator. If collapsed and downloading it should update the progress indicator which would be smaller to fit in a single row.
>
> Investigate and research best methods to display and give access to all these different considerations in a single UI without making it look insane. Don't make mistakes.

## Delegated prompt for GPT-6 Luna

> Monitor the ready PR for gabriel/fritz branch codex/local-model-discovery in /Users/gabe/.codex/worktrees/4bc9/fritz using GPT-6 Luna. Check all automatic jobs on the latest head, including the Mac mini. Fix failures caused by the change, commit and push necessary corrections, and monitor any new head until green. Follow AGENTS.md and work only in this checkout. This prompt is already logged in docs/prompts/20261225221146_local-model-discovery.md. Do not merge, deploy, run local tests or access secrets. Report the final SHA, results and any blockers.

## Follow-up for GPT-6 Luna

> The shared browser changed after the green run on gabriel/fritz#403. Monitor the new head of codex/local-model-discovery in /Users/gabe/.codex/worktrees/4bc9/fritz using GPT-6 Luna. Recheck all automatic jobs, including the Mac mini. Fix failures caused by this change, commit and push necessary corrections, and monitor any new head until green. This follow-up is logged in docs/prompts/20261225221146_local-model-discovery.md. Follow AGENTS.md, work only here, and do not merge, deploy, run local tests or access secrets. Report the final SHA and results or blockers.

## User follow-up

> Merge all three PRs in dependency order, updating the pins as needed and making sure CI passes after each change.

## Follow-up for GPT-6 Luna

> Recheck every automatic job on the updated head of gabriel/fritz#403 as GPT-6 Luna, including the Mac mini. Work only in /Users/gabe/.codex/worktrees/4bc9/fritz and follow AGENTS.md. The user requested a dependency-ordered merge. I will merge and verify main after your green report. Fix failures caused by this change, commit and push any necessary corrections, and monitor the new head until green. Do not merge, deploy, run local tests or access secrets. Report the tested SHA and job results or blockers. This delegation is logged in docs/prompts/20261225221146_local-model-discovery.md.
