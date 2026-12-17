# Show the selected model first in Recent

## User request

> The selected model should be top of Recents instead of lower in Installed.
> Also remove the scroll bar.

## Delegated verification

Monitor all checks on the ready PR for codex/gabriel/selected-model-first in gabriel/fritz through completion. Use runner-ci for tests and follow AGENTS.md. Fix failures caused by the change, commit and push scoped fixes, and monitor every new head until green. Expect intentional model-populated and model-wrapped snapshot differences. Download the CI comparison artifacts, inspect expected, actual and diff images, and use only reviewed actuals for the affected baselines. Share their paths for my review. Never enable recording in CI or loosen tolerances. Report the final head SHA, checks and blockers. Do not merge. This prompt is already logged.

## Follow-up request

> Next to local, remote model icons in top right.. add a decision model icon (arrow with different paths).. also add this icon to the top middle of window next to the icons there as well.. that opens to a decision UI (which is window with same content as settings).

## Delegated verification

Monitor PR #346 again for the new Decision Model window and buttons, including every subsequent push, until all checks pass. Follow AGENTS.md and use runner-ci for tests. Review the expected populated picker light and dark snapshot mismatches using the CI comparison artifacts. Share the image paths, inspect expected, actual and diff, and update only the reviewed affected references with the CI actuals. Fix any failures caused by this change, commit and push scoped fixes, and monitor the new head. Do not merge or enable recording in CI. Report the final head, checks and blockers. This prompt is already logged.
