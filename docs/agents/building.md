# Building Fritz

[Back to README](../../README.md)

## Build and run

Requires macOS 15+, full Xcode with Swift 6.3+, and [mise](https://mise.jdx.dev/getting-started.html). `mise.toml` is the
source of truth for development tasks as well as Rust (including rustfmt and Clippy), Python, CMake, Node/npm,
XcodeGen, GitHub CLI, sccache, and checksum-verified archives of llama.cpp,
[Freefall](https://github.com/walidboulanouar/freefall) and [macos-release](https://github.com/gabriel/macos-release).
On first use or after a pin changes, run `mise install` before `mise setup`
so mise can resolve the source paths when it loads the task environment. Xcode
supplies Swift, Apple SDKs, signing, and packaging tools.

Mise tasks activate the pinned tools, so shell activation is optional. Use
`mise tasks ls` to list tasks. `make <task>` forwards to mise. For direct commands,
use `mise exec -- COMMAND` (for example, `mise exec -- cargo --version`), or
activate mise in your shell. CI installs the same tools before toolchain checks.
Node includes npm; website dependencies such as Wrangler stay in
`website/package-lock.json` and are installed with `mise exec -- npm --prefix website ci`.

```sh
mise trust mise.toml
mise install
mise setup     # check tools and resolve committed dependency versions
mise dev-open
```

Freefall's Swift package lives in its `app/` subdirectory. The build wrapper
links the pinned source there to the ignored `vendor/freefall` path during
setup and builds. Both SwiftPM and Xcode use that local package. Only
`FreefallCore` and `FreefallClient` are linked. The app stages the upstream
MIT license alongside its other third-party notices.

## Staged apps

`mise build` stages a signed bundle in the checkout. `mise dev-open` (also
**Run Fritz** in Codex) builds or reuses that bundle, then uses macos-release
to open a copy at the same path across branches, PRs and worktrees.

| Edition | Build output | Running Debug app |
| --- | --- | --- |
| WebKit | `dist/FritzDebug.app` | `~/Library/Developer/Fritz/Debug/Fritz.app` |
| Chromium | `dist/FritzCrDebug.app` | `~/Library/Developer/Fritz/Debug/Fritz Chromium.app` |

For permissions such as Accessibility, use the running app and keep the same
[signing identity](#debug-signing) across builds. Each edition can run from
one checkout at a time. If another checkout owns the running edition, quit
it from that checkout before switching. The launcher waits for this checkout’s
own session to quit normally before swapping in a new copy.

Each checkout keeps its own workspace and window preferences. Certificate-signed
Debug builds share a development-only provider registry, Keychain service and
general settings. Debug builds have no update feed.

`mise beta-build` stages `dist/Fritz Beta.app` with ID `dev.fritz.app.beta` for
side-by-side use. This local build does not publish an update.
`CONFIGURATION=release mise build` stages the optimized `dist/Fritz.app`.
Both bundles include the Rust agent and Markdown resources, are locally
signed by default and stay out of `/Applications`.

Use `mise dev-quit` to quit this checkout's running debug app and wait for
shutdown. Use `BROWSER_ENGINE=chromium mise dev-quit` for the Chromium edition.
Both commands are safe to repeat after the app exits.

`mise release-build` (also `CONFIGURATION=release mise build`) stages the optimized app
at the current source version without selecting a release version, installing,
launching, notarizing, packaging, or publishing. Rust and Xcode compile concurrently,
with full logs in `dist/build-logs/`. Local Swift builds use only the host architecture;
distribution keeps its existing architecture settings and always stages a fresh
artifact.

If Fritz reports a newer state database schema, reopen the profile with the Fritz
build that last used it or a later compatible build. Keep the database files to
preserve your saved state. For local development, `mise dev-open` uses a Debug
workspace specific to the checkout. When testing any build, set
`FRITZ_DATA_DIR` to an isolated directory to protect your regular profile from
schema upgrades.

## Debug signing

Use `mise build` or `mise dev-open` for a complete signed build. WebKit uses
`dev.fritz.FritzDebug` and Chromium uses `dev.fritz.FritzCrDebug` regardless of
checkout or PR. The bundled Rust executable uses `dev.fritz.agent.debug` in both.
macOS can remember access to protected folders or volumes across rebuilds with
the same [designated requirement](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements).
It may prompt the first time, when the signing identity changes, or for a new
resource. The installed app and its agent have different identifiers.

The shared tool automatically chooses a single valid Apple Development certificate.
For multiple certificates, set `FRITZ_CODE_SIGN_IDENTITY` to the exact name or
fingerprint from `security find-identity -v -p codesigning`, or save one line in
`~/.config/fritz/debug-signing-identity` or `~/.config/macos-release/debug-signing-identity`
(in that order, respecting `XDG_CONFIG_HOME`). Use `-` to force ad hoc signing.
CI and Macs without a development certificate use ad hoc signatures by default.
These builds may prompt again and keep provider settings per checkout.

Signed Debug builds and the macOS debug CLI use
`~/Library/Application Support/FritzDebug/Data` and
`dev.fritz.provider-credentials.debug` by default. Older checkout-only providers
may import into that development profile. Providers added to the installed app
stay there. Only sign trusted checkouts with your usual identity. The separate
namespaces protect against accidental sharing and do not constitute a sandbox.

## Chromium edition

The default app uses system WebKit. To build the Chromium edition from the same
source, set `BROWSER_ENGINE` when you build.

```sh
BROWSER_ENGINE=chromium mise dev-open
BROWSER_ENGINE=chromium CONFIGURATION=release mise build
```

Apple silicon Chromium builds use the [pinned rel-tools framework and corresponding source](https://github.com/rel-me/rel-tools/releases/tag/cef-158.0.7-macos-arm64.1).
Intel builds use the pinned upstream x86_64 CEF distribution. Both builds verify
the archive SHA-256 before compiling. To use an existing compatible
macOS CEF binary distribution, set `FRITZ_CEF_ROOT` to its extracted directory
when running the Chromium build. The bridge builds against the supplied headers
and the app bundles the matching framework. The build uses the distribution’s `CEFPreferenceDefaults.json` when present.
To override its request-context preferences, set `FRITZ_CEF_PREFERENCES` to a JSON object mapping
preference names to their typed defaults. Fritz bundles this file at build time. The optimized app stages
at `dist/Fritz Chromium.app`. Chromium has its own app identity, workspace and website data. Signed Chromium Debug builds reuse one encrypted
browser profile and Keychain namespace per checkout. Ad hoc Chromium builds
start fresh. Signed releases retain their own stable Chromium namespace.

The [Fritz download page](https://getfritz.app/) offers a separate Apple silicon
installer. Use that installer or rebuild from source to update Chromium.
In-app automatic updates are available for the default WebKit edition.

## Build caches

`mise install` installs the tool versions pinned in `mise.toml`. Compiler caches and immutable
native Metal libraries live under `~/Builds/Machine/Fritz/compiler-cache/`. Unchanged
local builds reuse the signed app after checking source bytes, build settings, toolchain
identity, bundled file hashes, and signatures. No compiler daemon starts on a reuse hit.
Delete `dist/.build-reuse-release.json` or `dist/.build-reuse-debug.json` to force that
configuration to compile and stage.

Build storage lives in `Machine/Fritz` under `BUILDS_ROOT`, which defaults to
`$HOME/Builds`. Set `BUILDS_ROOT` to an absolute directory to place the storage on
another disk. `FRITZ_BUILD_ROOT` takes precedence for Fritz only. Main and worktrees reuse
Cargo outputs and Swift/Xcode package caches; SwiftPM scratch directories and Xcode
DerivedData have separate subdirectories per checkout. Builds and tests serialize access
to shared compiled outputs through tests and app staging. `mise setup` locks only its
checkout, so another worktree's build does not delay dependency setup. Package managers
still coordinate their download caches. Build and test commands refresh `.active` in
linked worktrees' build directories under `~/Builds/Machine`.
Set `FRITZ_BUILD_ROOT=/absolute/path` to use a different location. Existing
checkout-local build folders are left untouched and can be
removed once no old builds are using them. Use `mise exec -- python3 scripts/build-cache.py COMMAND
...` for direct Cargo commands or integration scripts that need the same paths and lock.
See [build storage details](runtime-verification.md#build-storage).

## Xcode project

The native Xcode project is `app/Fritz.xcodeproj`; its source specification is
`app/project.yml`. Regenerate project structure with `mise exec -- xcodegen generate --spec
app/project.yml`. Use `mise build` to stage the complete app with its Rust agent.
`app/Package.swift` supports fast Swift builds and unit tests.

To upgrade [Swift Component Catalog](https://github.com/gabriel/swift-component-catalog),
set the same full revision in `Package.swift`, `app/Package.swift`, and
`app/project.yml`. Regenerate the Xcode project and resolve all three package
graphs using the build-cache wrapper. Commit all three `Package.resolved` files.
Run `mise exec -- python3 scripts/check-catalog-pin.py` to check the pins.
The component catalog must use the same model catalog revision as Fritz.

## Verification

```sh
mise test
mise check
```

`mise test`, `make test`, and Codex Test use the Mac mini under `runner-ci`.
Commit and push the branch to `gabriel/fritz` first. The command needs GitHub
CLI access to Actions and waits for [CI](runtime-verification.md#ci).
Use `mise test-local` for a local checkout or fork. Local GUI tests may take
focus. `mise check` runs formatting and Clippy on this Mac.

Tests cover stream framing, adapter payloads, model selection, provider categories,
independent thread persistence, previous-chat recovery, persistence failures,
local-model integrity and cancellation, action parsing/history, file boundaries, atomic
changes, process output/timeouts, and the real CLI/agent/harness against local
deterministic providers. The decision-harness check uses local Jev and OpenAI Decisions
endpoints and a dummy key to verify typed answers and cancellation. End-to-end action
tests cover all six chat adapters, interrupted streams, recovery, limits, and child
process cancellation. They do not download weights, require personal API keys, or
contact paid services. Real provider credentials are required to validate
account-specific model availability and usage limits.

Remote CI includes shared UI snapshot comparisons. See [UI
verification](ui-verification.md) for coverage and reference review.

## Development guidance

The Codex environment in
[.codex/environments/environment.toml](../../.codex/environments/environment.toml)
provides worktree setup and Run Fritz, Build, Test, and Check actions.
[AGENTS.md](../../AGENTS.md) documents the architecture and development rules. The
repository includes [development skills](skills.md) for SwiftUI implementation/review,
macOS design, concurrency, builds/AppKit, and test audits. See [runtime
verification](runtime-verification.md) and [UI verification](ui-verification.md) for
local testing, and [model evaluation](model-evaluation.md) for model-quality
comparisons.

## Live tool evaluations

The opt-in [tool evaluation suite](model-evaluation.md#live-folder-tool-suite) checks
all five folder tools and multi-step tasks against actual file outcomes. After
`CONFIGURATION=release mise build`, run `python3 evals/run_tools.py --model gpt-6-luna
--key-file ~/.aikeys`. The key file must contain a literal `OPENAI_API_KEY` assignment;
the runner does not source it. Defaults are 12 synthetic cases with two repetitions,
with reports under `dist/evals/`. This makes paid API requests. Ordinary `mise test` uses mock providers.
