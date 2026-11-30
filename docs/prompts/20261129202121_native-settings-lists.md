# Native Settings lists

## User request

> improve the UI of the settings sectioons..
>
>
>
> - Licenses isn't fully clickable and looks bad UX
> - Memories list has weird padding and non glass buttons (should look similar to models lists UI)
> - Buttons in rounded cells look bad
> - Scrollbar not right aligned and it's cut off
>
>
>
> The list ui with rounded cells might not be the ideal container. Perhaps use a native swiftui library for better lists UI? investigate a well used and native looking UI library for this

## Library evaluation

[Sindre Sorhus’s Settings](https://github.com/sindresorhus/Settings) provides an AppKit preferences window controller and SwiftUI pane layout helpers. [SwiftUI Introspect](https://github.com/siteline/swiftui-introspect) exposes the AppKit views underneath existing controls. Fritz uses the [native SwiftUI List](https://developer.apple.com/documentation/swiftui/list) in plain style and the same [SwiftUI Table](https://developer.apple.com/documentation/swiftui/table) and toolbar APIs as the Models windows. These cover the row, selection, and scrolling requirements without a new dependency.

## Delegated prompt — GPT-6 Luna

> Monitor the ready PR for the current codex/settings-native-lists branch with gh until its checks settle. If a check fails, inspect its logs and fix failures caused by this change, then commit and push a focused fix and monitor the new head. Coordinate with me before editing if the failure is unrelated or its cause is unclear. Do not merge. Send me the PR number, verified head SHA, check results, and any exact blockers.

## Follow-up user request

> that settings library is really old and bad.. don't use that

## Follow-up delegated prompt

> The rebuilt app showed the last license label partly hidden at the scroll endpoint. I will make a small viewport adjustment and push it; keep monitoring the latest head. I am editing FritzManagementHeader.swift for this specific fix.
