# Swift component catalog

## User request

> Move all the shared Fritz swift UI into a swift component catalog and into a new public repository (github.com/gabriel/.. Then create an app in there which shows all the elements being used.
>
> Update Fritz and Hancho to use the new libraries in the new location.

## Delegated prompt for GPT-6 Luna

> Monitor the ready PR for gabriel/fritz branch codex/swift-component-catalog in /Users/gabe/.codex/worktrees/cc1a/Fritz. Use gh to verify all automatic checks on the latest head through completion. Diagnose failures, notify the parent before editing, fix any caused by this change in this checkout only, commit and push necessary fixes, and monitor each updated head until green. Preserve unrelated changes and follow repository guidance. Do not merge, deploy, publish releases, run local tests, launch apps locally, use credentials for testing or change the other repositories. Report the PR link, latest SHA, checks, run links and any blockers. This delegation is logged in docs/prompts/20261226142224_swift-component-catalog.md.

## Website and CI follow-up

> The Dev section in website/public/index.html still lists the moved libraries under Fritz. website/site.test.mjs requires a link to https://github.com/gabriel/swift-component-catalog and the FritzModelsRuntime product. Please fix that page now, list all seven shared products in their new repository, keep the host products separate, and preserve the test. Append this follow-up to the existing prompt log in your commit. Push and monitor the new head. Let me know the SHA for Hancho.

## Further CI monitoring

> Continue monitoring gabriel/fritz PR #413 on codex/swift-component-catalog through completion. Remain active while any check is running, including the aggregate job. Fix failures in this checkout as previously instructed and monitor updated heads. Report the final results and run URL only after all checks finish or if a concrete blocker requires help.

> Continue monitoring PR #413. A merge from main is in progress here to pick up the new shared thread sidebar. If you see a failure, report it and wait for me before editing or committing anything.

## Monitoring after moving the inline sidebar and remaining shared controls

> Monitor the updated head of gabriel/fritz PR #413 through completion, including the aggregate job. I canceled the previous run after XCTest stopped producing output. Check the full logs if the Mac mini run fails or stalls. Let me know before editing and defer changes to catalog code to me. Otherwise fix failures caused by this migration as previously instructed and monitor each updated head. Report the PR, head SHA, run links and final checks.

## Native window verification

> Monitor the updated gabriel/fritz PR #413 after its native gallery test fix. Check all jobs including the aggregate through completion, report the latest SHA, checks and run URL. Notify me if a catalog test fails and leave catalog fixes to me. Keep all other original monitoring instructions in effect.

## Diagnose the catalog test timeout

> Monitor gabriel/fritz PR #413 on the updated branch through completion. This run collects a bounded main-thread sample only from the stuck CatalogTests child of this run. Report all results and let me handle the gallery failure. Do not edit this checkout during diagnosis.

## Check the shared transcript update

> Monitor the new head of gabriel/fritz PR #413 with the updated chat scrolling behavior in the catalog. Verify all jobs through completion, including the aggregate, and report SHA, checks and run URL. Notify me of any gallery failure and leave catalog fixes to me. Keep the other original instructions in effect.

## Check the upstream model changes and native gallery

> Monitor gabriel/fritz PR #413 on the updated head incorporating the shared local model memory checks and gallery changes. Verify every automatic check through completion, including the aggregate. Send the latest SHA, run URL and results. Leave catalog fixes to me and notify me before editing this checkout.

## Native mention editor and browser changes

> Monitor the latest head of gabriel/fritz PR #413 with the native mention editor and the gallery capture changes. Check every job including the aggregate until complete and report the SHA and run URL. Alert me to failures. Leave changes to the catalog to me and notify me before editing this checkout.

## Monitor the split-pane preview verification

> Monitor the new head of gabriel/fritz PR #413 with the catalog’s split-pane preview check. Verify every job through completion, report the head SHA, run link, any blockers and preview artifact availability. Keep the original instructions in effect.

## Integrate the AppKit workspace from Fritz #411

> Monitor the latest head of gabriel/fritz PR #413 after integrating merged PR #411 and the shared project sidebar. Verify all jobs and preview artifact availability through completion. Report the head SHA, CI link and blockers. Keep the original instructions in effect.

## Verify the catalog’s initial split layout

> Monitor the newest head of gabriel/fritz PR #413 after the initial split layout fix in the catalog. Verify all jobs through completion, including the preview artifact, and report the head SHA and CI URL. Keep the original instructions in effect.

## User follow-up

> merge all

## Merge verification with GPT-6 Luna

> Monitor the updated head of gabriel/fritz PR #413 to completion after the merge request log update. Also verify the automatic main-branch checks for the merge commits of gabriel/swift-component-catalog #1, gabriel/fritz #413 and gabriel/hancho #22 as they land. Report PR readiness to me promptly so I can merge, then continue through the main checks. Investigate failures and fix any caused by the change, coordinating with me before editing. Keep the original testing and repository constraints in effect. Do not merge, deploy, release or run local tests. Report each result, run URL and any blockers.
