# Native orchestration monitor

## User request

> Can we put this in Orchestration UI... lets have the orchestration skill there instead of in Skills. Leave skills for other skills.
>
> And then after let's do the fifth PR.. add a native UI to monitor orchestration and worker agents in Fritz.

The Settings change is in #351. This change adds the monitor.

## Delegated prompts

> Please let me know as soon as Mac mini tests on #351 finish so I can switch branches.

Monitor the native orchestration and worker monitor PR on the current branch through completion. Use Mac mini PR CI for tests. Diagnose and fix failures, commit and push fixes, and monitor each updated head. Follow AGENTS.md, preserve unrelated changes, and report checks, final head and blockers.

> Monitor the new head of #352 after the activity metadata fix. The older run may be cancelled. Continue through final CI and handle failures as before.

## Follow-up request

> merge this PR into here and close it.. [https://github.com/gabriel/fritz/pull/346](https://github.com/gabriel/fritz/pull/346)
>
> Instead of "Decision" icon, it should be Orchestration icon.

## Delegated prompt

Monitor PR #352 through completion after integrating #346 and the Orchestration shortcuts. Use Mac mini PR CI for tests, including picker snapshots. Diagnose and fix failures, commit and push fixes, and monitor each updated head. Follow AGENTS.md, preserve unrelated changes, and report checks, final head and blockers. Do not merge.

## Follow-up request

> Let's merge all five PRs into main in order. Then use the new orchestration layer... let's use OpenAI provider and a modern capable local decision model.

## Delegated prompt

Also monitor PR #352 on GitHub for the updated head with #351 integrated. Use Mac mini PR CI, report each PR as it finishes and flag failures before editing. Do not switch branches or merge.

## Delegated prompt

The preceding PR was squash-merged into main to comply with linear history. Monitor the newly retargeted PR #352 at its latest head through Mac mini CI, report checks and any failures, and do not switch branches or merge.
