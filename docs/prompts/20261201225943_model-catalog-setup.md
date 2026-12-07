- Decision UI in Settings, open local/remote models, open with decision filter set to true
- Install in Ollama is always showing even if installed.
- RAM in local models list is not RAM used but recommended needed.. Change it to estimated RAM used/needed.
- Change the remote models icon to cloud
- I want all the Ollama models that can be run in Fritz to be in the local models catalog.. like PPLX Decider Flash I want to run in Fritz\

## Delegated prompt

Monitor the ready PR for branch codex/model-catalog-setup through its required checks. Diagnose and fix failures caused by this change, commit and push focused fixes if needed, and verify the checks on the latest head. Report the check conclusions and any external blocker. Do not create another PR or modify unrelated changes.

ModelsFixture.nativeModelCatalog currently reads the entire production inventory, so snapshot order can change on catalog refreshes. If diffs show only production rows changed, consider a stable representative fixture scoped to testUnifiedModelDownload with relevant records, or use regenerated snapshots if needed to reflect intended observable behavior. Please report the observed differences and preserve the useful setup-state coverage.

## December 2 follow-up

Remove the Ollama models in the catalog where we have the same Fritz one available.

### Delegated prompt

Monitor the ready PR for branch codex/deduplicate-ollama-catalog through its required checks. Fix failures caused by this change, commit and push any focused fixes, and verify the checks on the latest head. Report the conclusions and any external blocker. Preserve unrelated edits.

## December 7 follow-up

Resolve conflicts and merge [https://github.com/gabriel/fritz/pull/249](https://github.com/gabriel/fritz/pull/249)

### Delegated prompt

Monitor Fritz PR #249 through CI on the new conflict-resolution head. Diagnose any failures, fix and push focused corrections for failures caused by this change, and monitor again after any correction. Preserve unrelated changes. Report the verified head and check conclusions or exact blockers. Leave the final merge to me.
