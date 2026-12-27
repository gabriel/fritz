# Native UI ownership

## User request

> How is our use of SwiftUI... Are there areas that are better suited to AppKit? If so, convert them. Typically SwiftUI is better for components and simple layout, but AppKit is better at higher level things and system integrations.
>
> After doing this evaluation. Create a skill when to use SwiftUI and when the use AppKit/UIKit.

## Delegated PR monitoring

> Monitor the ready PR for gabriel/fritz branch codex/native-ui-ownership in /Users/gabe/.codex/worktrees/4da9/Fritz. Check every automatic job including the Mac mini. Diagnose and fix change-related failures, coordinating with me before editing. Follow AGENTS.md, use Mac mini CI for tests, commit and push fixes, recheck every changed head until green, and report final SHA, checks and blockers. Do not merge or launch the app.

## Delegated follow-up after the native keyboard test failed

> Please fix Shift-Return in the mention composer. Read the modifiers on the delivered key using SwiftUI onKeyPress for Shift-Return on the focused field, and have MentionEditor perform the edit on its own current field editor, preserving marked text. Keep ordinary Return in the delegate. Remove the reliance on NSApp.currentEvent. Keep the existing test intact, run mise build and diff checks, commit, push and monitor the updated PR through completion. I will log this prompt alongside the original. Include the updated log in your commit.

## Delegated browser test follow-up

> Please fix the new browser test. Order the window and apply its content size before attaching the workspace, then capture the settled baseline. Compare the restored size to that baseline and the origin after collapse to the expanded origin, leaving the existing project column test intact. Run diff checks, commit with the prompt log I am updating, push and monitor the new head to completion.
