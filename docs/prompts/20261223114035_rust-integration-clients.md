# Rust speech and language clients

## User requests

I think we should make rust crates (libraries) for each of the integrations.. what do you think?

Lets do it. Start with DeepL and Google Translate, then move the rest of the integrations into their own Rust crates.

## Delegated PR monitoring

Monitor the ready PR for gabriel/fritz branch codex/rust-integration-clients through completion of all checks including the Mac mini job. Diagnose and fix failures in this checkout, commit and push fixes, and monitor every new head again. Follow AGENTS.md, run tests only via runner-ci, keep credentials private, and report the final SHA, checks and exact blockers. Do not merge. The delegated prompt is already logged.

The restored-reference run failed `CloudflareSitesTests.testPublicDeploymentRequiresCurrentApprovalAndUsesReviewedBytes` because the fixture agent exited without returning its assertion details. Preserve the snapshot references; make fixture request errors visible in the agent protocol, then use the next runner-ci result to diagnose the integration failure.
