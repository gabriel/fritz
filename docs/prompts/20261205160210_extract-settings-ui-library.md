# Extract the Settings UI library

## User request

> Create a generic swift library for the settings UI... then make Fritz app the first consumer of this framework.
> Put the framework as a public github repository in github.com/gabriel/.

## Delegated monitoring

> Monitor PR #261 after Fritz starts consuming the public swift-settings-ui package. Diagnose and fix failures caused by the change, then verify all checks on the final head.

## User follow-up

> Font size for Settings UI is too small

The screenshot shows smaller form labels and values beside the standard-size sidebar text.

## Delegated monitoring

> Monitor PR #261 after Fritz pins the Swift Settings UI release with regular-size form controls. Diagnose failures and verify the final head.

## User follow-up

> Also the section titles like "Interface" "Downloads" "Maintenace" don't need to be bold. For footnotes it should be smaller font size.

The screenshot shows the explanatory footer below the Harness context and reply controls.

## Delegated monitoring

> Monitor PR #261 after Fritz updates to the release with regular-weight section headings and smaller footnotes. Diagnose failures and verify the final head.

## User follow-up

> Don't allow buttons like this they should be links with arrow up/right diagonal without the container?

The screenshot shows the two Decision Settings actions that open Local Models and Remote Models.

## Delegated monitoring

> Monitor PR #261 after the catalog links replace the boxed Settings buttons. Diagnose failures and verify the final head.

## User follow-up

> Remove table for memory list.. just use a list UI for that.

The screenshot shows the Memory pane with an empty table and a column header.

## Delegated monitoring

> Monitor PR #261 after Memory switches to a native list. Diagnose failures and verify the final head.

## User follow-up

> Increase font size 1 for the text

The screenshot shows the Appearance and menu bar rows in General Settings.

## Delegated monitoring

> Monitor PR #261 for the one-point increase in Settings row text. Diagnose failures caused by the change and verify the final head.

> Monitor the updated head after applying the row font directly to the popup choices. Inheriting the font enlarged the labels, and the staged check caught the unchanged popup value size.

## User follow-up

> make section title like "Downlods" bold (again)

## Delegated monitoring

> Monitor PR #261 after Fritz adopts the shared package release that restores bold section headings. Diagnose failures and verify the final head.
