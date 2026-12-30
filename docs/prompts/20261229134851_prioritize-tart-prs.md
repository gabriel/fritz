# Prioritize pull requests on Tart

## User request

The Tart CI seems very slow and stuff is queued for long waits

"The [last Hancho run](https://github.com/gabriel/hancho/actions/runs/52616743625) waited **10m 35s** before the Mac job started, then ran for **3m 07s**. [Fritz](https://github.com/gabriel/fritz/actions/runs/52615587516) waited **12m 54s** and ran for **6m 26s**. The largest delay was waiting for a runner. I’d prioritize PRs over repeat builds of `main` and batch dependency updates to reduce reruns."

## Delegated CI monitoring

Monitor the open PR on codex/prioritize-tart-prs in gabriel/fritz from ~/projects/fritz-tart-ci until all CI checks on the latest head finish. Check the job routing and report results with links and queue and execution times. If CI fails, investigate and fix failures caused by this change in this worktree, commit, push and monitor again. Preserve unrelated changes and services. Do not merge, cancel active jobs, rerun unrelated builds, or launch local app tests. If there is a blocker, report the evidence. Follow AGENTS.md and use a 60 second polling interval.

## Follow-up requests

Should we add more CPU and memory to the VM? Can we have the VM share CPU amd memory with system instead of partitioning and taking it?

Also "They’re still waiting behind earlier builds." Why is this... I think we need to fix the serial blocking.
