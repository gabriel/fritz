# GitHub integration

> /goal Add deep github integration.. it should be able to know about Organizations (and pick one or many), different repositories, PRs assigned or owned PRs, failing CI builds etc.
>
> We want Fritz to be able to manage all the github things for a user and have an agent resolve issues in PRs or CI etc. Also we want PRs to go into the Inbox when assigned to a user and things like that.

## Delegated PR monitoring

> Monitor the ready PR for codex/github-integration until the checks reach a terminal state. Diagnose failures and fix regressions caused by this change in the shared checkout, then commit, push, and monitor the updated PR again. Keep unrelated changes intact. Report the exact check results or any infrastructure blocker. Do not merge.
