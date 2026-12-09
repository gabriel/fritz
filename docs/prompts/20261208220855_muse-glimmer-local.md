# Muse Glimmer in native Local Models

## User requests

> Are Muse models open source, can we include them in catalog?

> Add Muse Glimmer 30B to the native Local Models catalog using Meta’s official Q4_K_M GGUF, and verify that it runs in Fritz before opening the PR.

> maybe we should run from /Volumes/Storage/Models

> Try /Volumes/Storage/Models again i created it

> I’ll provide another path

> Try /Volumes/Storage/Models again. It should be mounted on the Mac mini now. Verify Muse Glimmer runs in Fritz before opening the PR.

## Verification

Meta’s pinned file size and SHA-256 match the Hugging Face manifest. The GGUF header reports the `muse-glimmer` architecture, a 131,072-token context, and an embedded ATEM chat template. The catalog version check and all 16 website tests passed.

On the first attempt, the Mac mini had about 3 GiB of free disk space and did not see a mounted `/Volumes/Storage` volume. The mount was still absent on retry, but the internal volume had 74 GiB free. The isolated model and profile directories were in this checkout.

The signed release build listed the new native entry. Fritz verified the complete 16,756,683,904-byte download and installed it. The bundled agent loaded the official GGUF with a fixed 4,096-token context and streamed two complete `PEBBLE` replies. The follow-up reused 45 input tokens from the resident session. The agent exited cleanly after the smoke check.

The initial one-shot check stopped at macOS critical memory pressure. A resident check with a 256-token reply reserve loaded the model but reached that reply limit. The successful resident check used a 1,536-token reply reserve. `mise test`, `mise check`, and the signed release build passed.

## Delegated prompt

> Monitor the ready Fritz PR for `codex/muse-glimmer-local` until its required CI checks finish on the latest head. Diagnose and fix failures attributable to this change, commit and push any repair, and monitor the replacement head. Preserve the verified model pin and coordinate with me before any code edit that would invalidate native inference verification. Do not merge. Report the verified head and check outcomes or exact blocker.

## Follow-up delegated prompts

> Proceed with the focused snapshot refresh. Apply test-audit before changing snapshots, refresh the worktree `.active` marker before builds/tests, and verify the changed references against the rendered dialogs. Keep the verified runtime/catalog pin intact. Please monitor the updated head through all checks.

> Please append the snapshot-refresh delegation to this change’s docs/prompts/20261208220855_muse-glimmer-local.md in the same commit. Record the preceding message and this instruction as follow-up delegated prompts.

The download dialog snapshots render the bundled catalog, so the Muse row changes the available, installed, and error references in light and dark mode. Reviewed the before and after images and recorded only those six references. Each matched the corresponding CI-rendered image byte for byte.
