# Stable WebKit debug identity

> Because permssions are ongoing issue perhaps we should keep the FritzDebug app name so we only have to accept once not for every FritzDebug123 FritzDebug124 etc

> Can we keep the same bundle id but have the app name display be different?

> Yes, implement that. Keep the WebKit debug bundle ID and signing identity stable, show the PR number in the app name, and keep each worktree’s data separate. Then rerun the tab watch and verify the notification arrives exactly once.

## Delegated prompt

> Monitor the stable WebKit debug identity PR until checks finish. Fix failures caused by this change, push any fixes and monitor the updated head. Report results and blockers.
