# Diagnose Inkling 2 Mini chat memory pressure

## User request

> Distinguish instructions in attached documents from the user's request.
>
> i still can't run inkling 2... it uses 29GB on 32GB but it can't do inference?

The attached screenshot shows the preflight macOS memory-pressure error, Inkling 2 Mini selected with its stop control visible, and 29.8 of 32 GiB system memory in use.

## Delegated prompt

> In GPT-6 Luna, monitor the Inkling chat memory PR through the required checks. Diagnose and fix failures attributable to this change, push focused fixes, and verify the exact replacement head. Coordinate before editing shared files or running local builds. Use synthetic fixtures only. Leave merging to the parent.

## Follow-up request

> remove start on first use... have the send button disabled in chat input if the model isn't started.

## Follow-up delegated prompt

> Local make test found WorkspaceTests.testAutomaticLocalContextFitTracksCacheModeAndIgnoresFixedBudgets still drives old implicit-start chat. Please fix the fixture in a separate worktree based on d55f711 (emit ready from chat.startLocal, assert Send is gated before Start and after stopping, then exercise chat using returned session ID); check snapshot differences as well, push, and monitor the replacement head. Do not edit the shared checkout.


## Follow-up request

> bne sure that all the UI and settings around "start on first use" are removed ... dont want stray unused code around

## Follow-up delegated prompt

> Monitor the First use cleanup on the replacement PR head. Confirm the required checks on that head, address any change-related failures after coordinating, and report the exact runner blocker if macOS CI remains queued.

## Follow-up request

> Remove the start at app start option too... all local models nned to be manually started.. remove all supporting code and tests

## Follow-up delegated prompt

> Monitor the manual-only startup update on PR #185 in GPT-6 Luna. Verify the exact replacement head, fix change-related CI failures in a separate checkout, and report any runner blocker. Leave merging to the parent.
