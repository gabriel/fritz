## User request

gh doesn't work when I am running from different machine

> Wrote 1 new update, updated 3 existing updates, and removed 1 old update in appcast.xml
>
> Moved 1 old update file to old_updates
>
> Prepared signed beta appcast in dist/updates/appcast.xml
>
> GitHub release publication failed: gh: No server is currently available to service your request. Sorry about that. Please try resubmitting your request and contact us if the problem persists. (HTTP 503)
>
> [beta] ERROR task failed
>
> make: *** [beta] Error 1

## Delegated verification

Monitor the ready PR for codex/gabriel/retry-github-release on gabriel/fritz through completion, including the runner-ci Mac mini tests and both builds. Follow AGENTS.md. Investigate and fix failures, commit and push any needed fixes, and monitor each new head until green. Keep tests off the local desktop. Do not merge or publish releases. Report the checked SHA, checks and any blockers.
