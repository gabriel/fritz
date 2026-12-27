# AppKit main window and project split

## User requests

> What about the main window, sidebar and toolbar? Would those be better suited to AppKit?

> Let's convert the main window and split view to AppKit as you suggested. Keep the sidebar contents, toolbar and chat in SwiftUI.

## Delegated PR monitoring

> Monitor the ready PR for gabriel/fritz branch codex/appkit-workspace in /Users/gabe/.codex/worktrees/4da9/Fritz. Check every automatic job including the Mac mini. Diagnose and fix change-related failures, coordinating with me before editing. Follow AGENTS.md, use Mac mini CI for tests, commit and push fixes, recheck every changed head until green, and report final SHA, checks and blockers. Do not merge or launch the app.

## Delegated sizing fix

> Please fix the main-window sizing failure on #411. Make ProjectsSplitView accept the finite proposed workspace size via NSViewControllerRepresentable.sizeThatFits, so its preferred 240-point sidebar can shrink inside a 540-point window. Keep native sidebar holding priority above the detail but below required container sizing. Keep the 540-point, 320-point chat and visibility checks intact. For the toggle round trip use an explicitly positioned divider at the final wide size, wait for completed native collapse and expansion, and include actual frame diagnostics in case that still fails. Use your judgment on the details. Run mise build and git diff --check, include my updated prompt log in your fix commit, push and monitor the changed head to completion. Coordinate any additional fixes with me.

## Merge follow-up

> merge all and move the skill into swift-skills repo but install it here too

## Delegated CI verification after retargeting to main

> Monitor gabriel/fritz PR #411 on the refreshed codex/appkit-workspace branch after the move to main. Check all automatic jobs, including the Mac mini. Diagnose and fix any change-related failures, coordinating with me before editing or pushing. Recheck each changed head. Report the final SHA and checks. Do not merge or launch the app.

## Delegated sidebar transition verification

> Please fix the #411 sidebar test race. The size and isCollapsed can reach their target while the native animation is still running. Await AppKit animation completion around each real actions.toggleSidebar() (NSAnimationContext.runAnimationGroup with completion), and verify the sidebar has actually hidden or detached before reopening and is visible again after the second toggle. Retain the frame, width, draft and browser assertions. Avoid fixed delays, retries and production workarounds. Use the test-audit skill. Run mise build and git diff --check, include the updated workspace prompt log I am writing in the commit, push, and monitor every check on the new head to completion. Coordinate if the failure persists.

## Collapsed chat width check

> Please restore the original collapsed chat width guard in toggleSidebarAndWait. When collapsed require both chatPane.frame.width >= split.bounds.width - 1 and (sidebar.isHiddenOrHasHiddenAncestor || sidebar.window == nil). Keep the new animation completion and expanded-width checks intact. Include the prompt log update I’m writing. Commit, push and monitor the new head.
