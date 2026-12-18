---
name: macos-settings-ui
description: Design, implement, or review native macOS Settings windows using the Schnaps patterns for SwiftUI sidebar navigation, preference bindings, and AppKit window hosting. Use for an app's Settings or Preferences interface.
---

# macOS Settings UI

Use Schnaps as a reference for a native, sidebar-driven Settings window. Preserve the target app's existing navigation, preference keys, and window lifecycle where they already fit. Use the sidebar pattern when the app has several distinct settings categories. A short preferences form can work as a single pane.

For grouped inputs in a pane or dialog, use [swift-forms-ui](../swift-forms-ui/SKILL.md). Keep the form independent of sidebar navigation. Place links to other windows outside filled groups with a trailing `arrow.up.right` and a link accessibility trait.

## Apply the Schnaps look

- Compare the running target with the reference at similar sizes and in the same appearance. Check the sidebar row height and gutters, the divider between columns, and the edge and fill of each form group. A native split view and a grouped form can still look different when linked against different macOS SDKs.
- Use a compact, leading-aligned sidebar with approximately 28-point rows and a 190-point ideal width. Keep the system selection highlight and accent-tinted SF Symbols. Use compact headers only when additional panes benefit from grouping.
- Fill the detail column edge to edge with one continuous background. In dark appearance, a cool neutral can distinguish it from a slightly darker sidebar. Keep padding on the scrolling content and the track at the column edge. Reserve corner rounding for individual form groups.

Fritz keeps its shared unified window chrome and uses [Swift Settings UI](https://github.com/gabriel/swift-settings-ui) for the sidebar, detail layout, grouped forms, and popups.

## Organize panes

- Use `NavigationSplitView` with a sidebar-style `List(selection:)` and a scrollable grouped detail. Give each pane a short label, a recognizable SF Symbol, and a stable identifier. Let the selected sidebar label identify the pane. Start the detail with its controls, section heading, or status.
- Group by what people come to change. Schnaps has separate Screenshots, Tolerance, and Appearance panes, with smaller related groups such as Measurement and Aspect Ratio inside General. Combine closely related one-row sections when a shared heading makes sense.

## Persist preferences

Prefer changes that take effect immediately when the underlying feature supports them. Use `@AppStorage` or the app's existing preference model for durable values. Keep established keys and defaults when redesigning. Adapt stored values with a custom binding when one control represents multiple fields.

## Fit the window to the app

- Use the app's existing Settings entry point and share pane selection across menu commands and feature links that need to jump to a specific pane. Reopening Settings should bring the existing window forward.
- If the app manages its own AppKit windows, host the SwiftUI form with `NSHostingController` in a retained, resizable window. Give it a frame autosave name and retain the native window controls. Keep the window title hidden when the sidebar identifies the current pane and the app uses title-free chrome.
- Schnaps starts at 780 × 560 points with a 190-point ideal sidebar. Treat these as reference dimensions. Set the minimum size from the content, including long localized labels, and let the detail form scroll.

## Verify the result

Exercise Settings through its normal menu entry point and any pane-specific links. Check resizing, sidebar keyboard navigation, selection restoration, light and dark appearance, and localized pane labels. Verify that changed preferences take effect and persist across launches.
