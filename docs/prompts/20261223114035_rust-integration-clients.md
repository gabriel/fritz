# Rust speech and language clients

## User requests

I think we should make rust crates (libraries) for each of the integrations.. what do you think?

Lets do it. Start with DeepL and Google Translate, then move the rest of the integrations into their own Rust crates.

## Delegated PR monitoring

Monitor the ready PR for gabriel/fritz branch codex/rust-integration-clients through completion of all checks including the Mac mini job. Diagnose and fix failures in this checkout, commit and push fixes, and monitor every new head again. Follow AGENTS.md, run tests only via runner-ci, keep credentials private, and report the final SHA, checks and exact blockers. Do not merge. The delegated prompt is already logged.

## 2026-12-23 13:31:32 local — Monitor new PR head and fix snapshot failures

Delegated prompt: Monitor PR #386 at its new head through completion of all checks, including the Mac mini job. Diagnose and fix failures in this checkout, commit and push fixes and monitor any updated head. Follow AGENTS.md. Use runner-ci for tests, never use personal keys, do not merge, and report final SHA, checks and blockers. The delegated prompt is logged.

The Mac mini run failed `FritzUISnapshotTests.SharedControlSnapshots.testModelPickerEmpty` in light and dark mode. Update the two model-empty references using the CI-generated snapshot artifacts, push a focused fix and monitor the updated head.
