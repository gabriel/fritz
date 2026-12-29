# Fritz Agent Guidance

Fritz is a native macOS personal assistant. Keep the current product focused on Chat and Providers while building toward user-controlled personal context and everyday tasks. The chat interface is the main content. Follow the [personal assistant plan](docs/personal-assistant-plan.md) when shaping new features and product language.

## Product and architecture

- Shared SwiftUI components, their presentation types, and the example app live in
  [Swift Component Catalog](https://github.com/gabriel/swift-component-catalog). Fritz hosts
  `Sources/Fritz`, `Sources/FritzModelsRuntime`, `Sources/FritzState`, and `Sources/FritzUpdates`. The app module
  `FritzApp` lives in `app/Sources/Fritz`. Rust owns provider networking, model discovery, saved credentials, and the `fritz` CLI in `src`.
  Reusable Rust SQLite infrastructure lives in `crates/fritz-state`.
- The main sidebar shows one row per project. Each project opens its current chat in the same window. Keep New Chat, Previous Chats and Models in the window toolbar. Preserve each project’s selected chat, transcripts, drafts and model settings across launches.
- The app supervises its bundled `fritz --agent` through private pipes. Remote turns use a dedicated bundled `fritz-harness` process. Local turns can share the app-wide resident model process, with fresh conversation and project context per turn. Do not add an HTTP daemon just for app communication.
- Decision judgments use a separate `fritz-decision-harness` and typed `decision::DecisionModel` contract. Jev is a remote decision backend, not a chat provider. A local decision backend must implement the same contract and be evaluated before user-facing use. Pairing decisions with chat belongs to application policy, not the model response.
- Models separates LLMs from Decision Models. Only LLM connections can be selected for chat or made the default chat provider; Jev belongs to Decision Models and uses a Keychain-backed connection.
- Keep credentials out of registry files, command-line arguments, environment variables, logs, and agent responses. Use Fritz’s Keychain namespace.
- Fix failures in the supported path and surface actionable errors. Do not add hidden bypasses, silent fallback implementations, or undocumented compatibility behavior. Keep intentional recovery bounded, documented, and within the user's selected provider and permissions.
- Fritz includes a basic browser for manual use. Use system WebKit by default and build Chromium support only in the opt-in edition using the pinned host-architecture distribution or a supplied compatible CEF distribution. Keep browser state separate from chat and keep browser profiles, proxy management, and automation out of the basic browser.
- When the user asks to copy a REL feature, you may inspect its codebase on this computer for reference; implement the feature within Fritz's own architecture.
- REL's CEF and browser internals remain private to REL. Do not copy or describe them in Fritz code, documentation, fixtures, or PRs. Adapt only general guidance relevant to Fritz.
- Keep documentation honest about the current scope: Each turn runs through one harness. The resident local model belongs to the app. Folder-attached conversations still have file and local process actions for models with native tool support, including compatible Fritz local models. These actions run with user permissions, not in an OS sandbox. Preserve cancellation, activity records, native tool-result history, and execution limits during the transition. Do not position folder actions as the product's purpose or default path.

## Build and runtime verification

- `mise setup` checks the local toolchain and resolves locked dependencies. Codex uses `.codex/environments/environment.toml` for setup and Run, Build, Test, and Check actions.
- In Codex, run tests on the Mac mini under `runner-ci`. Use the automatic PR CI run for the pushed commit or `mise test` (also the Test button). This includes Swift, UI snapshots, Rust, and runtime tests. Keep focus-stealing checks, including manual app interaction, off the local desktop unless the user explicitly requests local testing. If the runner is unavailable, report the blocker without falling back locally. Local builds, lint, and diff checks are fine.
- `mise build` stages and signs `dist/FritzDebug.app`. Use `mise dev-open` to build and launch it through macos-release at `~/Library/Developer/Fritz/Debug/Fritz.app`. The Chromium edition uses `dist/FritzCrDebug.app` and launches as `Fritz Chromium.app` in the same Debug directory. These entry points include the Rust agent and bundled Markdown resources. A SwiftPM build alone does not verify the complete app.
- The checked-in Xcode project is generated from `app/project.yml` using XcodeGen. Update both when project structure changes. Preserve the declared platform and language settings and committed dependency locks.
- For runtime, agent, or packaging changes, read [runtime verification](docs/agents/runtime-verification.md). Use the Mac mini CI run for `mise test` and `mise check`, then verify the staged app and affected workflow. Documentation and skill-only changes do not require an app build.
- Use `FRITZ_DATA_DIR` with an isolated directory and `tests/mock_provider.py` for end-to-end verification. Do not use personal provider credentials for automated checks. The override isolates data files, not the Keychain namespace or UserDefaults.
- For model-quality comparisons or decision-backend qualification, follow [model evaluation](docs/agents/model-evaluation.md). Mock-provider checks establish runtime behavior, not model quality; live evaluations are separate, explicitly requested work.
- Operate only on processes verified to belong to this checkout and test run. Use `mise dev-quit` to close the staged debug app after testing (`BROWSER_ENGINE=chromium mise dev-quit` for Chromium). Never use broad process-name killing, interact with another checkout's app, or test an installed app in `/Applications`. Optimized local builds use `CONFIGURATION=release mise build`; installation and distribution require a task that requests them.
- Use the mise tasks or `python3 scripts/build-cache.py COMMAND ...` for builds and tests. Build storage lives in `Machine/Fritz` under `BUILDS_ROOT` (default `$HOME/Builds`). Use `FRITZ_BUILD_ROOT` for a Fritz-only override. Local defaults share Cargo outputs and package caches; SwiftPM scratch directories and Xcode DerivedData are keyed by checkout path. The wrapper locks the selected output storage through compilation, tests, and staging. CI uses per-runner `FRITZ_BUILD_ROOT` output storage and a shared `FRITZ_CACHE_ROOT` for package/compiler caches. Keep staged apps and runtime data local to the checkout. Do not copy another app's local environment files.

## Native UI and documentation

Always use Apple's native Liquid Glass design for new and updated Fritz UI.
Use system controls and toolbars that adopt it automatically, and apply native
glass effects or Fritz's glass button styles to custom controls. Keep text and
list rows legible, respect Reduce Transparency, and use native materials and
controls on systems that predate Liquid Glass.

For SwiftUI/AppKit changes, read [UI verification](docs/agents/ui-verification.md).
Trace shared components to their consumers and check affected appearance,
loading, empty, error, and populated states. Report what was actually exercised;
a successful build or launch alone does not prove the UI works.

App-owned windows other than Local Models and Remote Models, including Settings, share `FritzWindowStyle`:
apply `fritzWindowStyle()` to the scene and `fritzWindowBackground()` to its
root content. Use the unified toolbar with no window title, native traffic
lights and dragging, and the shared palette. Settings uses a full-width detail
column with subtle group fills and spacing between rows. The standalone
Orchestration window presents the same form directly on the window background.
Other app-owned windows use rounded inset detail surfaces.
Local Models and Remote Models use native titled windows, toolbar search/actions,
and standard table appearance, without custom headings, inset palettes, or footer controls.
Local Models contains Fritz-managed downloads, including public GGUF models
downloaded through Hugging Face import. API services such as Ollama belong to
Remote Models even on localhost.
Model license links live under Settings → General → Licenses, not setup dialogs.
The editable Model Storage picker lives only in General Settings. Download/setup
views show the destination and a button opening that preference; preserve the setup
selection and ordinary Settings page restoration.
Model setup, download, and configuration transfer sheets use Swift Forms UI
for grouped forms. Keep native navigation titles, pickers, disclosure controls, and buttons
without custom palettes or headers.
Keep native system dialogs native. Let the `Settings` scene own the Settings
menu item and Command-comma; do not register a duplicate command.
No window or sheet may prevent the app from quitting. Keep the app-menu Quit
command and Command-Q available while dialogs, sheets, downloads, or saves are
open; cancel in-flight work and complete normal shutdown when the user quits.

Reserve list/table/grouped Form rows for controls, actions, and records. Keep
labels with their controls; put headings, helper text, validation, and status in
headers, footers, help, or feedback outside cells. Omit empty sections and
placeholders unless an action is needed to continue. Preserve native selection,
keyboard command routing, and the unified toolbar. Keep useful diagnostic menu
items available in optimized builds rather than hiding them behind `#if DEBUG`.
Do not add text that describes button actions unless the user requests it. Prefer
concise labels and actual status, validation, errors, or resource warnings.

Maintain user-facing setup and CLI documentation in `README.md`, the private
agent protocol in `docs/protocol.md`, and development procedures in
`docs/agents/`. Update the relevant documentation when behavior changes.

## Skills and completion

Repository-owned skills live in `.agents/skills/`; see [sources and routing](docs/agents/skills.md).
Use `apple-ui-frameworks` when choosing between SwiftUI, AppKit, and UIKit or
reviewing a conversion. Use `macos-settings-ui` for Settings design, implementation, or review, and
follow Fritz's Settings scene and window conventions above. Use
`swift-forms-ui` for grouped form controls on macOS and iOS,
`swiftui-patterns` for general SwiftUI implementation, `swiftui-pro` for focused reviews,
`macos-design-guidelines` for HIG/accessibility questions, `swift-concurrency`
for task/isolation work, `build-macos-apps` for build/debug/signing or AppKit
boundaries, and `test-audit` when writing, changing, or reviewing tests. Load only the references needed for the task; no global installation
is required.

Review the diff and run the affected local checks before reporting completion.
Use focused conventional commits and `codex/<short-name>` branches when the
task includes committing or preparing a PR; preserve unrelated user changes.
When publishing a PR is part of the task, push to `origin`, use a ready,
non-draft PR unless requested otherwise, and report its number, title, link,
checks, and exact blockers. Prefix the task title with `#<number> ·` once a PR
exists, preserving its descriptive title. After pushing, finish without polling
CI or reviews unless the user explicitly requests monitoring. Never describe
unperformed verification as passing.

## Release publication

When cutting a Beta or Release, also publish its notarized DMG and checksum to
GitHub Releases. Beta uses a prerelease entry; promotion updates the same entry
to a full Release. Follow [the release procedure](docs/agents/releases.md).

## Commits and pull requests

For repository changes, make a focused conventional commit on the current
branch. If detached, create a `codex/<short-name>` branch first. Push to
`origin`; create a ready, non-draft PR if none is open for the branch, and use
the existing PR otherwise.
