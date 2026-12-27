---
name: apple-ui-frameworks
description: Choose between SwiftUI, AppKit on macOS, and UIKit on iOS and iPadOS when deciding which framework should own a feature or whether to convert it. Use for architecture decisions and mixed-framework bugs. Routine styling and layout can use the existing framework directly.
---

# Choose the UI owner

Start with the interaction that must work. Trace who owns its data, which
window or scene receives the event, and when the relevant view can disappear
or move. Check the deployment target and the host's existing presentation path.
A screen can have several owners for different responsibilities.

## Decide by behavior

- **SwiftUI** works well for components, simple layout, state-driven content,
  forms, and standard navigation. Keep a split or navigation stack in SwiftUI
  when it already handles selection, restoration, focus and resizing. A
  SwiftUI toolbar can still drive actions in a native window controller.
- **AppKit** fits macOS window geometry, full-screen transitions, field
  editors, responder validation, and panels requiring a specific parent or
  delegate. For a side panel that expands a window, let AppKit measure
  the actual increase in width. SwiftUI can use that measurement to keep
  the main content in place and overlay the panel at the screen edge.
- **UIKit** fits iOS and iPadOS controller containment, interactive transitions with
  cancellation, input accessory views, and delegate-driven text selection.
  For a custom keyboard accessory, let the active text input own the accessory
  and first-responder changes. A normal message field with a Send button can
  stay in SwiftUI. Use the presenting controller's window scene.
- A system integration may need only a platform service. Opening a URL or
  copying text rarely justifies replacing the surrounding view. For slow
  lists or scrolling, measure a representative interaction and check identity,
  update frequency, and layout work before changing frameworks.

## Choose the smallest conversion

Identify a concrete failure or an ownership problem. Examples include a
global event monitor consuming another window's Escape, walking a hosting
view to find a text field by its contents, or using delays to infer when a
transition finished. Check for an existing declarative API that covers the
whole interaction. Keep working behavior intact when a bridge would merely
duplicate state.

Wrap one control with `NSViewRepresentable` or `UIViewRepresentable`. Use
the corresponding controller representable for controller lifecycle and
presentation. If a native container must coordinate several child controllers,
let it own containment and host SwiftUI content with `NSHostingController`
or `UIHostingController`. Preserve the scene's menus, focus, environment,
safe areas and restoration. Avoid two owners of the same navigation stack.

For example, a Mac workspace may need precise control over the window frame
and sidebar collapse. Let an `NSWindowController` manage the frame and an
`NSSplitViewController` manage the divider and column limits. Host the SwiftUI
sidebar and detail in stable child controllers. If the window has a root
`NSHostingController`, it can publish a SwiftUI toolbar using
`sceneBridgingOptions = .toolbars` on supported systems. Pass the required
environment values to each independent root.

## Preserve state and event routing

- Keep durable selection, drafts and actions in the existing model. Pass
  values and callbacks across the boundary. Keep transient native state
  such as marked text and window expansion with its actual owner.
- Create native objects once per identity. Refresh callbacks during updates,
  apply only changed values and avoid feeding delegate echoes back into
  bindings. Preserve selection, undo and input method composition.
- Scope observers and commands to the attached window, editor or controller.
  On moves and teardown, release registrations, cancel owned work and reject
  late callbacks. Recheck ownership after deferred work.

## Verify the decision

Describe the triggering behavior, the chosen owner, and what remains in the
other framework. Exercise repeated updates and the original interaction.
Test focus moving to another control or window, dismissal and reopening,
and whichever of resizing, keyboard input, appearance, accessibility,
rotation or transition cancellation the change affects. Report automated
coverage and any untested interactions separately.
