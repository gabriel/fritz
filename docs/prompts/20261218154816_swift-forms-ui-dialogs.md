# Swift Forms UI skill and dialogs

## User request

> Update the macos-form-inputs skill to use swift-forms-ui in both this repo and swift-skills.
> Actually can we remove macos-form-inputs in favor of swift-forms-ui

## Follow-up

> Update other dialogs that use forms like model provider add or edit UIs to use swift-forms-ui

## Delegated CI prompt

Monitor automatic PR CI for gabriel/fritz branch codex/swift-forms-ui-skill on the Mac mini. Report the checked SHA and results. For expected UI snapshot differences, download the comparison artifacts to a temporary directory and send me the path for visual review. Diagnose and fix unexpected failures caused by this change, leaving visual changes, commits and pushes to me. Do not run tests locally or merge.

## Delegated CI after field layout adjustment

Monitor the next head of Fritz #363 after e5bcaed through completion. Download any snapshot comparison artifacts to a temporary directory and send me the path, SHA and results. Leave UI changes and commits to me, diagnose any unexpected failure, and do not run tests locally or merge.

## Delegated CI after snapshot review

Monitor the latest head of Fritz #363 after 7a472b7 through completion, including Mac mini checks and both browser builds. Report the checked SHA and results, diagnose any failures and fix unexpected regressions caused by the change. Do not edit snapshots, run tests locally, commit, push or merge.

## Follow-up on expandable rows

> This hide show form element is badly implemented... the row itself isn't clickable. Fix that but also perhaps it should be a different typ

The screenshot shows the collapsed Instructions row.

### Delegated CI for the regression check

Monitor the new CI run for Fritz #363 on codex/swift-forms-ui-skill after 96bdd43. This is a pre-fix regression check for the Instructions row. Report the SHA and exact results including the new click test. Do not fix the expected failure, edit files, run tests locally or merge.

### Delegated CI for the full-row button

Monitor the next Fritz #363 head after 4297256 through completion. Confirm testFormDisclosureRespondsAcrossTheRow and testAttachedRemoteModelAdvancedDisclosure on the Mac mini, report final SHA and checks, and diagnose failures. Download any comparison artifacts to a temporary directory for my review. Leave UI changes, commits and pushes to me. Do not run tests locally or merge.

## Follow-up on sharing the disclosure row

> Can we move this disclosure row into swift-forms-ui so other apps can use it too? Update the skill in both repos.

### Delegated CI after switching to the package

Monitor the next CI run for Fritz #363 on codex/swift-forms-ui-skill after 328fad2 through completion. Confirm the Advanced disclosure interaction and Mac mini checks. Diagnose and fix failures caused by this change, leaving commits, pushes and snapshot changes to me. Do not run tests locally or merge.
