# Fix Local Models inventory status

## User request

> local models stuck on Checking...

The attached screenshot shows configured models labeled Ready and catalog rows labeled Checking.

## Delegated prompt

> Monitor the ready PR for the Local Models inventory fix through its required checks. Diagnose and fix failures caused by this change, push focused fixes, and monitor each new head. Coordinate before editing or running local builds. If a required runner is offline, report the exact check state and evidence for the blocker. Leave merging to the parent.

## Follow-up request

> Remove the "On this Mac,..." footer text... is the quantize setting just 1 thing... or can there be quantize settings other than 8 bit?
>
> Also improve the UI for the installed at and stopped and status etc.

The attached screenshot shows the installed-model editor, including its memory advice footer, installation path, Start and Finder actions, and API status.

## Follow-up request

> should we add more quantize options to that setting? (no backwards compat needed)

## Follow-up request

> merge #190 since local checks passed and the Mac mini runner is offline

## Follow-up delegated prompt

> Check the final head of PR #190 after the merge-request log update. Confirm the diff from the locally tested head is documentation only, wait for the catalog and website check, and report the exact Mac mini check state. The user confirmed the runner is offline and authorized merging with local checks. Leave merging to the parent.
