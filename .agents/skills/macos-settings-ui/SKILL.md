---
name: macos-settings-ui
description: Design, implement, or review native macOS Settings windows using the Schnaps patterns for SwiftUI sidebar navigation, grouped forms, preference bindings, and AppKit window hosting. Use for an app's Settings or Preferences interface.
---

# macOS Settings UI

Use Schnaps as a reference for a native, sidebar-driven Settings window. Preserve the target app's existing navigation, preference keys, and window lifecycle where they already fit. Use the sidebar pattern when the app has several distinct settings categories. A short preferences form can work as a single pane.

## Organize panes and rows

- Use `NavigationSplitView` with a sidebar-style `List(selection:)` and a detail `Form` with `.formStyle(.grouped)`. Give each pane a short label, a recognizable SF Symbol, and a stable identifier. Use the selected pane as the detail title.
- Group by what people come to change. Schnaps has separate Screenshots, Tolerance, and Appearance panes, with smaller related groups such as Measurement and Aspect Ratio inside General. Combine closely related one-row sections when a shared heading makes sense.
- Use native controls and let the form align them. Use `Toggle` for on/off behavior, `Picker` for a fixed choice, and `LabeledContent` for a value or action such as choosing an export folder. Put read-only shortcut keys on the trailing side and group them by where they work.
- Place previews beside the setting they demonstrate. Use concise footers for behavior that needs explaining, such as a capture modifier or a pending system approval. Put one-time actions and scoped resets near the settings they affect.

## Bind controls to the right state

- Prefer changes that take effect immediately when the underlying feature supports them. Use `@AppStorage` or the app's existing preference model for durable values. Keep established keys and defaults when redesigning. Adapt stored values with a custom binding when one control represents multiple fields.
- Keep dependent rows visible and disabled when that clarifies what a parent setting governs. Preserve their values so they are available when re-enabled. Schnaps does this with its copy and save sound pickers and their preview buttons.
- Pair a slider with a numeric field when both quick adjustment and precise entry matter. Use one bounded binding so typing and dragging share the same clamping and rounding. Use a continuous track for dense ranges and put any unit beside the field. Name both controls for accessibility.
- For system-owned state such as Screen Recording or Login Items, show the actual status and the next available action. Refresh after the app becomes active so changes in System Settings show up. Disable an in-flight action and give setup failures or pending approval a visible place in the form.

## Fit the window to the app

- Use the app's existing Settings entry point and share pane selection across menu commands and feature links that need to jump to a specific pane. Reopening Settings should bring the existing window forward.
- If the app manages its own AppKit windows, host the SwiftUI form with `NSHostingController` in a retained, resizable window. Give it a frame autosave name and retain the native window controls. Hide the window title if the selected pane already supplies the visible title.
- Schnaps starts at 780 × 560 points with a 190-point ideal sidebar. Treat these as reference dimensions. Set the minimum size from the content, including long localized labels, and let the detail form scroll.

## Verify the result

Exercise Settings through its normal menu entry point and any pane-specific links. Check resizing, keyboard navigation, light and dark appearance, localized labels, and VoiceOver names for icon-only actions. For controls added or changed, check the live effect, persistence, disabled states, numeric bounds, scoped resets, and permission refresh as applicable.
