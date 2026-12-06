---
name: macos-settings-ui
description: Design, implement, or review native macOS Settings windows using the Schnaps patterns for SwiftUI sidebar navigation, grouped forms, preference bindings, and AppKit window hosting. Use for an app's Settings or Preferences interface.
---

# macOS Settings UI

Use Schnaps as a reference for a native, sidebar-driven Settings window. Preserve the target app's existing navigation, preference keys, and window lifecycle where they already fit. Use the sidebar pattern when the app has several distinct settings categories. A short preferences form can work as a single pane.

## Apply the Schnaps look

- Compare the running target with the reference at similar sizes and in the same appearance. Check the sidebar row height and gutters, the divider between columns, and the edge and fill of each form group. A native split view and a grouped form can still look different when linked against different macOS SDKs.
- Use a compact, leading-aligned sidebar with approximately 28-point rows and a 190-point ideal width. Keep the system selection highlight and accent-tinted SF Symbols. Use compact headers only when additional panes benefit from grouping.
- Fill the detail column edge to edge with one continuous background. In dark appearance, a cool neutral can distinguish it from a slightly darker sidebar. Keep padding on the scrolling content and the track at the column edge. Reserve corner rounding for individual form groups.
- Keep groups close to the form surface. Separate adjacent rows with a single low-contrast hairline, inset to match the row labels and controls. Use one display pixel of thickness and primary color at 10% opacity. Set a 42-point minimum height for every row, including single-row groups. Center its content vertically with at least 9 points of padding above and below. Allow tall controls and multiline content to expand the row. A single-row group needs only its fill and padding. Use a low-contrast fill with roughly 6–8-point corners, no perimeter stroke, and about 10 points of horizontal row padding. Add a bold group heading where it helps identify the controls. Use regular-size controls and match the typography of trailing values to their row labels. Use trailing popup pickers and switches to keep value columns visually aligned. Use system text and focus colors in both appearances.
- Start with the native grouped Form. If the current SDK renders heavier cards than the reference, supply the group layout with SwiftUI sections in a scroll view while retaining native controls, labels, bindings, and keyboard focus. Check the result on the current SDK. Keep any SDK or appearance settings for the rest of the app intact.

Fritz keeps its shared unified window chrome and uses [Swift Settings UI](https://github.com/gabriel/swift-settings-ui) for the sidebar, detail layout, grouped forms, and popups.

### SwiftUI example

Set the background on the full detail column. `SettingsForm` supplies the inset dividers, group fill, and row padding.

```swift
// Detail closure of a NavigationSplitView with a native sidebar.
SettingsForm {
    Section("Interface") {
        Toggle("Show in Menu Bar", isOn: $showsMenuBar)
        Toggle("Start at Login", isOn: $startsAtLogin)
    }
}
.background(Color(nsColor: .windowBackgroundColor))
```

## Organize panes and rows

- Use `NavigationSplitView` with a sidebar-style `List(selection:)` and a scrollable grouped detail. Give each pane a short label, a recognizable SF Symbol, and a stable identifier. Let the selected sidebar label identify the pane. Start the detail with its controls, section heading, or status.
- Group by what people come to change. Schnaps has separate Screenshots, Tolerance, and Appearance panes, with smaller related groups such as Measurement and Aspect Ratio inside General. Combine closely related one-row sections when a shared heading makes sense.
- Use native controls and let the form align them. Use `Toggle` for on/off behavior, `Picker` for a fixed choice, and `LabeledContent` for a value or action such as choosing an export folder. Put read-only shortcut keys on the trailing side and group them by where they work.
- Put links that open another window or an external destination outside the filled form groups. Use a plain link treatment with a trailing `arrow.up.right`. For an AppKit or SwiftUI window action, use a link-styled button with a link accessibility trait.
- Place previews beside the setting they demonstrate. Use concise footers in the smaller system footnote font for behavior that needs explaining, such as a capture modifier or a pending system approval. Put one-time actions and scoped resets near the settings they affect.

## Bind controls to the right state

- Prefer changes that take effect immediately when the underlying feature supports them. Use `@AppStorage` or the app's existing preference model for durable values. Keep established keys and defaults when redesigning. Adapt stored values with a custom binding when one control represents multiple fields.
- Keep dependent rows visible and disabled when that clarifies what a parent setting governs. Preserve their values so they are available when re-enabled. Schnaps does this with its copy and save sound pickers and their preview buttons.
- Pair a slider with a numeric field when both quick adjustment and precise entry matter. Use one bounded binding so typing and dragging share the same clamping and rounding. Use a continuous track for dense ranges and put any unit beside the field. Name both controls for accessibility.
- For system-owned state such as Screen Recording or Login Items, show the actual status and the next available action. Refresh after the app becomes active so changes in System Settings show up. Disable an in-flight action and give setup failures or pending approval a visible place in the form.

## Fit the window to the app

- Use the app's existing Settings entry point and share pane selection across menu commands and feature links that need to jump to a specific pane. Reopening Settings should bring the existing window forward.
- If the app manages its own AppKit windows, host the SwiftUI form with `NSHostingController` in a retained, resizable window. Give it a frame autosave name and retain the native window controls. Keep the window title hidden when the sidebar identifies the current pane and the app uses title-free chrome.
- Schnaps starts at 780 × 560 points with a 190-point ideal sidebar. Treat these as reference dimensions. Set the minimum size from the content, including long localized labels, and let the detail form scroll.

## Verify the result

Exercise Settings through its normal menu entry point and any pane-specific links. Check resizing, keyboard navigation, light and dark appearance, localized labels, and VoiceOver names for icon-only actions. Check that dividers appear only between adjacent rows and align with the content in both appearances. For controls added or changed, check the live effect, persistence, disabled states, numeric bounds, scoped resets, and permission refresh as applicable.
