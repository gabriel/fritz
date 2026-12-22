---
name: swift-forms-ui
description: Build grouped SwiftUI forms on iOS and macOS with FormsUI from gabriel/swift-forms-ui. Use for GroupedForm, FormRow, FormPicker, FormToggle, FormShortcut, full-row disclosures (FormDisclosure and FormDisclosureButton), shared bindings and validation.
---

# Grouped forms with FormsUI

[swift-forms-ui](https://github.com/gabriel/swift-forms-ui) supports iOS 18+ and macOS 15+ with Swift 6. Add `.package(url: "https://github.com/gabriel/swift-forms-ui.git", from: "0.1.0")` to SwiftPM dependencies and `.product(name: "FormsUI", package: "swift-forms-ui")` to the consuming target.

## Choose the form

`GroupedForm` uses a native grouped form on iPhone and iPad. On Mac it provides a scroll view with inset dividers and trailing controls. Place it directly in a screen, inspector or Settings pane. The host owns navigation, backgrounds and sheet presentation.

For a native SwiftUI implementation without a package dependency, use `Form` with `.formStyle(.grouped)`, `Section`, `LabeledContent` and standard controls.

## Preference controls

```swift
import FormsUI
import SwiftUI

struct GeneralPreferences: View {
    @AppStorage("showHints") private var showHints = true
    @AppStorage("theme") private var theme = "system"

    var body: some View {
        GroupedForm {
            Section("Appearance") {
                FormPicker("Theme", selection: $theme) {
                    Text("System").tag("system")
                    Text("Dark").tag("dark")
                }
                FormToggle("Show hints", subtitle: "Include keyboard shortcuts.", isOn: $showHints)
            }
            Section {
                FormRow("Search") {
                    FormShortcut(["⌘", "F"], accessibilityLabel: "Command F")
                }
                FormRow("Theme", subtitle: "Restore the system appearance.") {
                    Button("Reset") { theme = "system" }
                }
            } header: {
                Text("Commands")
            } footer: {
                Text("Shortcuts apply in the active window.")
            }
        }
    }
}
```

- Bind to the app's existing preferences model when available. Match each picker tag to the selection type and include the persisted value among the choices.
- Place rows directly inside SwiftUI `Section`. The form supplies scrolling, separators and padding between sibling rows. A wrapping stack groups its children into one row. Native controls such as `Toggle` also work.
- Use `FormRow` for a trailing value, control or action. Row, toggle and picker accept an optional `subtitle:` immediately after the title.
- `FormShortcut` displays keycaps. Supply a localized spoken label and handle shortcut registration or editing in the app.

## Inline search

Use `FormSearchField("Search cities", text: $query)` when the host owns the
toolbar. Place the field above the form to keep it visible while scrolling.
The host owns the query, filtering, and empty results. Use a descriptive prompt
as the field's accessibility label. Fritz pins a revision with this control.

## Expandable rows

Check the resolved package before using disclosures. Version 0.1.0 predates these controls. Use a release that contains them or pin the [disclosure revision](https://github.com/gabriel/swift-forms-ui/commit/2f9de4955e35597c0ae1817977deee22e2071d57) with `revision: "2f9de4955e35597c0ae1817977deee22e2071d57"` in place of the version requirement.

- Use `FormDisclosure` for instructions, selectable text or controls that belong together in one row. It starts collapsed and manages its own state.
- Use `FormDisclosureButton` with a binding for parent-controlled expansion. Place conditional fields directly in the same section to keep their individual dividers and alignment. Keep field values in the parent so collapsing the section preserves edits.
- The button already covers the title, blank space and chevron. Keep expanded content outside the button and avoid adding a second tap gesture to the row. Check clicks near the edges, keyboard activation and the spoken expansion state.

```swift
import FormsUI
import SwiftUI

struct ExportDetails: View {
    @State private var advanced = false
    @Binding var includeMetadata: Bool

    var body: some View {
        GroupedForm {
            Section {
                FormDisclosure("Instructions") {
                    Text("Choose a destination before exporting.").textSelection(.enabled)
                }
                FormDisclosureButton("Advanced", isExpanded: $advanced)
                if advanced {
                    FormToggle("Include metadata", isOn: $includeMetadata)
                }
            }
        }
    }
}
```

## Share inputs between hosts

Pass bindings from the host to preserve existing keys, defaults and save or cancel behavior. Bind to a draft when changes need confirmation. Disabling a dependent control should preserve its value.

```swift
import FormsUI
import SwiftUI

struct ExportOptions: View {
    @Binding var resize: Bool
    @Binding var width: Int

    var body: some View {
        GroupedForm {
            Section("Image Size") {
                FormToggle("Resize on Export", isOn: $resize)
                FormPicker("Width", selection: $width) {
                    Text("800 px").tag(800)
                    Text("1600 px").tag(1600)
                }
                .disabled(!resize)
            }
        }
    }
}
```

- Use a single bounded binding for a slider and numeric field so clamping and rounding agree. Label both controls, preserve accessible names when hiding labels and show units beside the value.
- Put validation and loading feedback near the affected input or in a section footer. For permissions, prevent duplicate requests while pending and refresh status when the app becomes active.
- Preserve searchable selection for large catalogs. Keep previews and scoped resets near their inputs.

## Check the layout

When matching the macOS layout by hand, use a subtle group fill with 8-point corners and no outline. Give rows 10 points of horizontal padding, at least 9 points above and below, and a minimum height of 42 points. Allow multiline labels and tall controls to expand. Inset a single one-pixel divider between adjacent rows to align with the content, using the primary color at 10% opacity.

Check light and dark appearances, narrow widths, long labels, keyboard focus, and VoiceOver names. Exercise enabled, disabled, loading, empty, and error states where relevant. When two hosts share a form, change values in each and verify synchronization, persistence, and which window presents sheets.
