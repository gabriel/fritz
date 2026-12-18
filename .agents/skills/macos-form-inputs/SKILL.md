---
name: macos-form-inputs
description: Design, implement, or review grouped SwiftUI form inputs on macOS. Use for labeled switches, pickers, fields, disclosures, validation, and row spacing in standalone windows, inspectors, or Settings panes, including forms built with SettingsUI.
---

# macOS form inputs

Keep the form independent of its host. A Settings pane and a standalone window can present the same bound view. Let each host own its navigation, window background, and sheet presentation state. Share the underlying model and keep existing defaults, preference keys, and commit or cancel behavior.

## Choose the form

- Check the target's dependencies and nearby forms. With [Swift Settings UI](https://github.com/gabriel/swift-settings-ui), use `SettingsForm` from `SettingsUI` directly in the available space. It supplies scrolling, content margins, section fills, row padding, and dividers. Keep the scroll indicator at the edge. Avoid an extra scroll view, inset panel, or rounded background around the whole form.
- For a native SwiftUI implementation, start with `Form` and `.formStyle(.grouped)`. Keep native controls, focus behavior, and labels if the design calls for custom section layout.
- Group related inputs in `Section` with one control or action per row. Put headings in headers and guidance, validation, loading, and errors in footers or adjacent feedback. Omit empty sections. Place links to other windows outside the fill. Use a link-styled button with a link accessibility trait and a trailing `arrow.up.right` for a window action.

## Bind the inputs

- Use `SettingsToggle` for a compact trailing switch or a labeled `Toggle` for a regular switch. Preserve dependent values when disabled. Keep dependent controls visible when that clarifies what the parent governs.
- Use `SettingsPicker` or a menu `Picker` for a short fixed choice. Match each tag's type to the selection. Preserve searchable pickers and setup actions for large catalogs. An existing `LabeledContent` field can use the form's alignment directly.
- Pair a trailing value, field, or action with its label using `SettingsRow` or `LabeledContent`. Retain an accessible name when hiding a duplicate visible label. For a slider with a numeric field, share one bounded binding for clamping and rounding. Label both controls and put units beside the value.
- Keep previews and scoped resets near their inputs. For system permissions, refresh actual status on activation and disable pending actions until completion.

## Example

A window or a Settings pane can supply the same bindings to this form.

```swift
import SettingsUI
import SwiftUI

struct ExportOptions: View {
    @Binding var resize: Bool
    @Binding var width: Int

    var body: some View {
        SettingsForm {
            Section("Image Size") {
                SettingsToggle("Resize on Export", isOn: $resize)
                SettingsPicker("Width", selection: $width) {
                    Text("800 px").tag(800)
                    Text("1600 px").tag(1600)
                }
                .disabled(!resize)
            }
        }
    }
}
```

## Check the layout

When matching the SettingsUI style by hand, use a subtle group fill with 6–8 point corners and no outline. Give rows 10 points of horizontal padding, at least 9 points above and below, and a minimum height of 42 points. Allow multiline labels and tall controls to expand. Inset a single one-pixel divider between adjacent rows to align with the content, using the primary color at 10% opacity.

Check light and dark appearances, narrow widths, long labels, keyboard focus, and VoiceOver names. Exercise enabled, disabled, loading, empty, and error states where relevant. When two hosts share a form, change values in each and verify synchronization, persistence, and which window presents sheets.
