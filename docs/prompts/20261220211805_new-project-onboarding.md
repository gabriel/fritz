# New Project onboarding

## User request

Why not show the onboarding view for new project. We want to do that.

The attached screenshot shows the compact New Project sheet.

## Delegated verification

Monitor PR #368 again for the New Project onboarding update. Check the latest pushed head including the Mac mini tests and both builds. Investigate and fix failures, commit and push any fixes, then monitor each new head until green. Follow AGENTS.md, keep tests off the local desktop, and do not merge. Report the checked SHA, results and blockers.

## Delegated follow-up

Please include bounded diagnostics of the app’s own offscreen controls if the search fails again, so we can tell whether the UI is exposing the controls. SwiftUI can expose Objective-C accessibility selectors without formal NSAccessibilityProtocol conformance. Append this follow-up to the same prompt log.
