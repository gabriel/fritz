# Local Models outline view

## User requests

> What about the Settings, Local Models and Remote Models windows? Should we move those to AppKit too?

> Let's convert the Local Models list to NSOutlineView as you suggested. Keep the row contents, toolbar and window in SwiftUI.

## Delegated PR monitoring

> Monitor the ready PR for gabriel/fritz branch codex/local-models-outline. Verify all automatic jobs including the Mac mini. Diagnose and fix change-related failures, coordinating with me before editing or pushing, and recheck each new head until green. Follow AGENTS.md, keep tests on runner-ci, and report the final SHA and checks. Do not merge or launch the app.

> I’m resolving the conflict from the new Swift Component Catalog extraction and will push an updated Fritz head. Please keep monitoring #415, wait for the new head, and leave the conflict and repo migration to me.

## Shared component PR monitoring

> Monitor the ready PR for gabriel/swift-component-catalog branch codex/local-models-outline. Verify every automatic job. Diagnose and fix change-related failures, coordinating with me before editing or pushing, and recheck any updated head until green. Do not merge, run local tests, or launch the app. Report the final SHA and checks.

## Verification follow-up

> Recheck Swift Component Catalog #2 after the disclosure spacing and gallery changes. Monitor all automatic jobs on the new head, coordinate any necessary fixes with me before editing or pushing, and report the final SHA and results. Do not merge, run local tests, or launch the app.

> Recheck Fritz #415 after the shared catalog pin update for disclosure spacing. Monitor every automatic job, including the Mac mini tests and both browser builds. Coordinate any fixes with me before editing or pushing, and report the final SHA and checks. Do not merge, run local tests, or launch the app.

> Monitor Swift Component Catalog #2 again after the expanded-row verification update. Check every automatic job on the latest head and coordinate any fixes with me before editing or pushing. Report the final commit and results. Do not merge, launch the app or run tests locally.

> Monitor Fritz #415 again after pinning the expanded-row verification update. Check all jobs including the Mac mini tests, previews and both browser builds. Coordinate any fixes with me before editing or pushing. Report the final head and checks. Do not merge, launch the app or run tests locally.

## Merge follow-up

> merge both PRs

### Delegated merge verification

> Monitor gabriel/fritz PR #415 on the updated head after the merge request log entry. Report when all automatic checks pass so I can merge, then verify the automatic main-branch run for the merge commit. Diagnose and fix change-related failures, coordinating with me before editing or pushing. Recheck any changed head and report final SHAs, run links and blockers. Follow AGENTS.md, keep tests on the Mac mini, and do not merge or launch the app locally.
