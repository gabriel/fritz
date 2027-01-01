# Runtime verification

Workspace CI exercises `fritz-gguf` with all features, including the filtered
in-process chat catalog and model import checks. [Hancho](https://github.com/gabriel/hancho)
runs its own app and runtime tests against pinned public library revisions.

`mise setup` prepares dependencies using the committed Cargo and Swift package
locks and the pinned llama.cpp and Freefall source archives. It needs full
Xcode with Swift 6.3+ and mise. Run `mise trust mise.toml` before first use.
Run `mise install` before `mise setup` to install the archives and the pinned
Rust (with rustfmt and Clippy), Python, CMake, Node/npm, XcodeGen, GitHub CLI,
and sccache. Swift, SDKs, and Apple platform tools
come from Xcode/macOS. Setup does not change Git branches, copy local credentials,
build an app, or launch one. Mise tasks enter the pinned tool environment automatically.
prefix direct tool commands below with `mise exec --` unless your shell has mise
activated. XcodeGen is used when regenerating `app/Fritz.xcodeproj`.

The [Codex environment](../../.codex/environments/environment.toml)
defines Fritz's local setup and actions. Setup trusts the configuration, runs
`mise install`, then runs `mise setup`. The toolbar actions invoke mise tasks directly.
See the [official local-environment documentation](https://learn.chatgpt.com/docs/environments/local-environment)
for setup and action behavior.

## Checks and staged artifact

`mise test`, `make test`, and the Codex Test button run CI on the Mac mini
under `runner-ci`. They use GitHub CLI
authenticated for `gabriel/fritz` and require a clean checkout with the current
branch pushed under the same name. A detached checkout must match remote
`main`. The command joins active CI for that branch and commit or dispatches
CI, prints the run URL, and waits for success including the isolated macOS job.
It never commits, pushes, or runs tests on the local desktop. An automatic PR
run for the same head already covers these tests and `mise check`. See
[CI](#ci) for runner requirements and snapshot artifacts.

The macOS suite names `mise test-swift`, `mise test-runtime`, and
`mise check-ui-snapshots` also run full CI. To run an individual suite
on this Mac, use `mise test-swift-local`, `mise test-runtime-local`, or
`mise check-ui-snapshots-local`. Local Swift flags and snapshot settings
stay on this Mac. Local GUI tests can take focus.

For explicitly requested local runtime verification:

```sh
mise test-local
mise check
CONFIGURATION=release mise build
```

`mise test-local` runs Rust tests, root Swift-library tests, app Swift tests, and the real CLI/agent integration
harness. The harness starts `tests/mock_provider.py` on a free loopback port,
creates temporary data, and checks discovery, streaming, provider errors,
cancellation, persistence, and agent shutdown without personal API keys.
Provider-import credential checks store a synthetic key in a unique Fritz
Keychain namespace, then verify that a fresh CLI process can authenticate to
the local mock after a keyless overwrite. Local runs need an unlocked Keychain.
`tests/bundled_runtime.py` runs the three protocol suites with one copied Rust
executable and relative harness aliases, including nested child lookup; standalone
Cargo harness executables cannot mask alias dispatch failures.
`tests/coding_integration.py` exercises native tool streams for all six adapters,
real edits and commands, limits, cancellation of child process groups and the
Computer Use relay with synthetic window contents. Check that the control IDs,
field values and decline text stay out of recorded activity.

The Swift test suite builds the pinned Freefall `FixtureApp` separately from
Fritz. `ComputerUseTests` launches its own fixture, checks app discovery by
process ID and exercises the permission denial path on an untrusted runner.
With existing Accessibility permission it edits the fixture search field,
presses Search and inspects the result. Never grant access to make CI pass.
Synthetic controls cover approvals, changed targets, revocation, limits and
read-back failures regardless of macOS permission. `WorkspaceTests` exercises
the chat turn boundary and cancellation during approval.

Set `FRITZ_TEST_BIN_DIR` to the staged app’s `Contents/Resources` to repeat the
folder-action workflow against the bundled binaries.
For CLI folder-tool checks, `python3 tests/coding_provider.py` provides
`coding-test` (edits `hello.txt` from `before` to `after` and verifies it) and
`cancel-command` (runs a cancellable sleep). Use a temporary folder.
`tests/decision_integration.py` exercises the separate decision harness against
local mocks of Jev and OpenAI Decisions using dummy keys, including wire translation, refusals, answer validation
and pipe cancellation. No TypeSafe credential is needed. The same suite checks Ollaya provider separation
and missing-model behavior without downloading weights. After explicitly installing
Laya or Kev into an isolated `FRITZ_MODELS_DIR`, run:

```sh
python3 tests/local_decision_inference.py --data-dir "$fritz_test_data" --models-dir "$fritz_test_data/Models" --model laya-en --bin-dir dist/Fritz.app/Contents/Resources
```

This opt-in check evaluates a fixed English reminder-intent set, all three answer
types, structured score legends, context rejection, and cancellation while native
model loading/inference is active. It never downloads models or uses remote keys.
It flushes an in-flight and terminal JSON receipt for every attempt to stdout,
including the raw event, usage, elapsed time, and owned-child cleanup. Redirect
stdout and stderr into a new run directory so failures retain earlier outcomes.
The outer event wait is 125 seconds so the unchanged 120-second child deadline
can emit its terminal error first. A failure stops the cohort; reruns are separate
recorded attempts, never replacements for failed measurements.

`mise build` uses `scripts/build-app.sh` to stage and locally sign
`dist/FritzDebug.app` for WebKit or `dist/FritzCrDebug.app` for Chromium.
The names stay the same on every branch and in detached checkouts.
[Debug signing](building.md#debug-signing) uses stable app and agent identifiers
and keeps the default development configuration separate from installed apps.
The checkout path scopes projects, memories, browser data, linked messaging
sessions and window preferences. CI uses ad hoc signing for packaging checks.
`mise beta-build` stages the optimized standalone `dist/Fritz Beta.app`.
Check its name, ID `dev.fritz.app.beta`, configuration and workspace paths with
`plutil -p` on its Info.plist. Compare `codesign -dr -` on each bundled
`Contents/Resources/fritz` to check the agent identifier and signing requirement. Model weights are shared by all Debug
apps and the regular app at `~/Models/`; chat GGUFs and decision artifacts use
that same flat directory. The first download creates it; listing models does not.
`FRITZ_MODELS_DIR` selects the initial default for isolated model tests. A saved
Model Storage setting takes precedence; use a fresh `FRITZ_DATA_DIR` to isolate it. Use
`CONFIGURATION=release mise build` for `dist/Fritz.app`, including
`Contents/Resources/fritz`, `Contents/Resources/fritz-harness`,
`Contents/Resources/fritz-decision-harness`, Sparkle, and package resources.
The three entry points share one signed Rust executable: the harness names are
relative symlinks to `fritz`, which dispatches by its invocation name. Each run
still starts a separate process. Cargo retains standalone harness targets for
development and integration checks. Release staging strips local symbols from
the Rust executable and native app before signing, without modifying cached
build products.
For an interrupted resident local chat, first read the chat banner. To inspect
recent supervisor diagnostics, filter the macOS unified log:

```sh
log show --last 15m --predicate 'process == "fritz" AND eventMessage BEGINSWITH "Fritz local chat"'
```

Entries include the worker PID when available, the memory guard's reason, or
the observed process exit status. The banner can also show errors reported by
the worker. The log records that a worker reported an error without copying
its message, which may contain paths or other private details.

Inspect the staged artifact for packaging failures. `mise dev-open` (also
`make dev-open`) launches both fresh and reused Debug builds from the
[stable path for the edition](building.md#staged-apps). Set `FRITZ_DATA_DIR`
and `FRITZ_MODELS_DIR` on the command to isolate test data.

`scripts/dev-runtime.sh` obtains the path and checkout ID from
`macos-release debug-app`. It passes the signed input directly to that
tool’s pinned `staged-app.swift` launcher because `dist/Fritz.app` is reserved
for Release. Under its session lock, the launcher checks the bundle ID and
`FritzDataIdentifier`, waits for the current checkout’s app to quit and swaps
the bundle atomically. A running copy owned by another checkout blocks launch.
Compare `mise exec -- ./scripts/dev-runtime.sh --print` with the running path
and the bundle’s Info.plist before interacting. Use the same `BROWSER_ENGINE`
for each command.

After testing, run `mise dev-quit` for WebKit or `BROWSER_ENGINE=chromium mise dev-quit`
for Chromium. The launcher only quits the shared app if this checkout owns it.
Both commands also handle copies opened directly from this checkout’s `dist/`
and succeed when the app has already exited. Avoid targeting a debug app by
name or shared bundle ID alone.

For repeated live integration testing, use one Apple Development identity.
Compare `codesign -dr -` on the staged app and its bundled agent across two
builds. Debug agents must use `dev.fritz.agent.debug` and must not satisfy
the installed agent’s `dev.fritz.agent` requirement. The shared debug provider
service is `dev.fritz.provider-credentials.debug`. A resource or Keychain
item may still require initial approval. Do not reset privacy permissions.

For a relaunch check, run `mise dev-open` twice with the same isolated data
overrides. Verify the first process and its helpers exit, the replacement
uses the same path and the isolated chat returns. For Computer Use, check
that a previously authorized disposable TextEdit document remains accessible.

`mise release-build` is the optimized local build at the current Cargo version
and source build number. It does not select a new release version or invoke
distribution tasks. Local Rust and Swift compilation overlap; failure or
cancellation terminates the scheduler's owned process groups before staging.
Full logs are in `dist/build-logs/rust.log` and `swift.log`. Local Xcode builds
use only the host architecture; distribution builds retain existing settings.

Both local configurations reuse a verified unchanged app. Fingerprints hash
tracked and non-ignored source bytes and modes, Cargo/Swift configuration,
build settings, relevant environment, compiler/SDK versions and signing identity.
Publication checks inputs again and records state only after deep signature
verification. Hits also compare all bundled file hashes and reverify signatures;
changed or corrupted bundles fail with an actionable error. Delete
`dist/.build-reuse-release.json` or `dist/.build-reuse-debug.json` to force a rebuild.
Distribution always stages anew and invalidates local Release reuse state.

For startup failures, trace `AgentClient.swift`, its bundled executable, and
the private newline-delimited JSON protocol in [protocol.md](../protocol.md).
The agent's `health` method is a pipe request, not an HTTP endpoint. Cancellation
must reach the Rust request; closing stdin must allow the agent to exit. Check
restart and stale callbacks when changing process supervision.

For signing failures, inspect the staged app with `codesign -dvvv` and verify
with `codesign --verify --deep --strict "$(cat dist/.last-built-app)"`.
Correct the signing step in the build script. Local signing does not establish
distribution signing or notarization.

## CI

[Fritz CI](../../.github/workflows/public-ci.yml) runs catalog and website
checks for every PR, main push and manual dispatch. Trusted macOS jobs run for
`gabriel` on same-repository PRs by `gabriel`, pushes to `main` and branch
dispatches. A rerun cannot make a fork eligible. A new commit on a PR replaces
its pending run and lets the active run finish restoring the Keychain.

PRs and branch dispatches go straight to the Mac queue. For a trusted push
to `main`, a Linux job waits 30 seconds, then checks every 30 seconds for
unfinished Fritz PR runs by `gabriel` from this repository. It yields for up
to 15 minutes. A newer push replaces only the waiting job. If GitHub cannot
report the queue, the Mac build proceeds.

When updating related model and component catalog pins, resolve the final
revisions together and push the manifests and lockfiles in one update. This
keeps the mini from building intermediate combinations.

Pin the [shared workflow and CLI](https://github.com/gabriel/macos-release/blob/77ef60a9a707f2a3d120d5f1338cf196af82ec23/docs/runner-ci.md)
to the same full commit in the caller workflow and `mise.toml`. Update the
archive checksum with the pin. The shared `macos-release test --workflow
public-ci.yml` command checks that the real GUI step passed on the dedicated
runner for the pushed commit.

Register a separate runner installation and checkout for `gabriel/fritz`
under the standard `runner-ci` account. Require approval for all outside
contributors. With the runner idle and stopped, install the shared job-start
guard from the pinned package in the runner's own installation directory.
For the existing service, preserve its external build storage.

```sh
ssh runner-ci@mini.local \
  'cd ~/actions-runners/actions-runner-gabriel-fritz && /usr/bin/python3 - gabriel/fritz --workflow public-ci.yml --keep-storage' \
  < "$MACOS_RELEASE_ROOT/runner_setup.py"
```

Fritz macOS CI additionally requires the `fritz-isolated-account` label, assigned
only to runners installed and run under `runner-ci`. Do not assign this label to
a desktop-account runner. The wrapper checks the actual account name before
reading or changing any Keychain preferences and refuses every other account.

Before taking the session lock, `mise ci-build` selects the pinned Xcode
with a SwiftPM Metal probe, sets up the runner caches, builds both Debug
editions and checks their framework contents, licenses, service names and signing
identifiers. It finishes with `mise ci-prepare`.
This compiles Rust test executables and runtime binaries, runs Rust formatting
and Clippy checks, and builds all three Swift test packages, with Rust and Swift
preparation concurrent. It uses the normal build-cache locks without touching
Keychain preferences or running UI tests.
The shared workflow runs `mise ci-test` under the session lock. Inside the
temporary Keychain, `scripts/dev-runtime.sh --smoke` uses the same macos-release
launcher as `mise dev-open`. It opens WebKit and Chromium in turn from their
stable Debug paths. For each edition it uses fresh data and model directories,
waits for `workspace.sqlite` and quits the process.

CI runs `BrowserToolScenarios` in both engines. The WebKit test uses
`BrowserPage` in the app’s Swift test suite. For Chromium, `mise ci-prepare`
also compiles a test executable against the staged bridge. After the smoke
launches, `tests/chromium_browser.py` runs that executable in a temporary
bundle using the staged resources and helpers, a fresh browser profile and
the local mock provider’s page. Both fixtures check the resulting DOM,
including the absence of unintended clicks and fills.

The same Keychain wraps `mise test-local` with `SWIFT_TEST_FLAGS=--skip-build`,
`FRITZ_SNAPSHOT_MODE=compare` and `SNAPSHOT_ARTIFACTS` pointing to
`dist/snapshot-failures`. On failure CI uploads diagnostics from that directory
as `fritz-ui-snapshot-failures`. The shared workflow also uploads gallery PNGs
from `dist/component-catalog-previews` as `component-catalog-previews` for
seven days. A successful GUI run must produce previews. Rust/runtime and
Swift test groups run concurrently.
Visual comparisons execute in the root Swift suite instead of a separate
SwiftPM invocation. Ordinary `mise test-local` still builds as needed and skips
visual comparisons. Use `--skip-build` only after preparation for that checkout.
Cargo still checks freshness during execution. The pinned WhatsApp protocol
crate has a [build-freshness backport](cargo-build-freshness.md) so its generated
descriptor does not invalidate freshly prepared artifacts. Real source and
build-input changes still trigger Cargo’s normal compilation.
Keychain tests and snapshot comparisons run under `lockf -k` with the persistent
`~/Library/Caches/runner-mac-mini-session.lock`, also used by REL's Swift tests,
snapshot comparisons, and Staging publication. The lock serializes jobs within
each account; it does not isolate Keychain settings from that account's desktop
applications. Never delete
that lock file while jobs run. Execution takes the session lock before entering
the build-cache wrapper, preserving the lock order used by older workflows;
preparation releases its build-cache locks before waiting for the session.
When the prepared artifacts remain fresh, compilation and Clippy no longer
occupy the login-session lock. This reduces contention with REL and other Fritz runs,
but does not eliminate runner scheduling or cache-lock waits.
The job's 300-minute timeout includes the wait for other jobs in the dedicated
CI account. Once Fritz holds the session, the Keychain wrapper limits its
test command to 15 minutes. On timeout it stops the test process group and
restores the original preferences before releasing the session. The wrapper gives the
job a temporary Keychain for synthetic credentials and attempts to restore its
original default and search list on success, failure, SIGINT, or SIGTERM. Forced
termination or a machine failure can bypass cleanup; using a dedicated account
keeps both in-progress changes and interrupted cleanup away from personal
credentials and desktop applications. It does not unlock the login Keychain.
The service plists live in `runner-ci`'s `~/Library/LaunchAgents` and start at
that account's graphical login. Set `SessionCreate` to `false` in the Fritz
runner's plist so the runner inherits the Quartz login session, then restart
the service. Sign in to `runner-ci` once, then fast-switch
back to the desktop account without logging `runner-ci` out. Running `su` alone
creates a background user session, which does not provide the graphical session
needed for macOS UI tests. Never enable automatic login or disable FileVault for
this setup. Each reboot requires signing in to `runner-ci` again.
Verify the runner processes run as `runner-ci`, are online in GitHub, and leave
the desktop account's default Keychain unchanged before enabling the workflow.
Without a matching online runner, jobs stay queued; do not remove the account
guard to make them run.
CI uses ad hoc signing for both Debug editions. Verify packaging and signing separately
with `CONFIGURATION=release mise build` when needed.
The catalog and website job and the final “Libraries, app, and runtime” check
use GitHub-hosted Ubuntu 24.04 runners. The final check requires both the
catalog and macOS jobs to succeed.

CI sets `FRITZ_BUILD_ROOT` to
`$BUILDS_ROOT/Machine/Fritz/ci/runners/<runner-key>/<toolchain-fingerprint>`.
`BUILDS_ROOT` defaults to `$HOME/Builds`.
Each runner retains its own Cargo outputs (including native CMake builds),
SwiftPM scratch directories, Xcode DerivedData, and output locks between jobs.
The runner key hashes the runner name and physical CI storage path. Moving
storage selects fresh outputs because SwiftPM and CMake record absolute paths.
The toolchain fingerprint includes Apple, Rust, and CMake versions.
SwiftPM and Xcode state remain checkout-specific
within that root because their databases contain absolute source paths.
CI also adds a hash of the Metal compiler path (`FRITZ_CI_METAL_COMPILER`)
to the app's `swift-app` scratch directory name. When macOS remounts the
toolchain, SwiftPM gets fresh app build state while Cargo, Xcode and the
shared caches keep their existing paths.

`FRITZ_CACHE_ROOT` remains
`$BUILDS_ROOT/Machine/Fritz/ci/shared/<toolchain-fingerprint>` for shared Swift/Xcode
package downloads and compiler caches. CI also keeps `CARGO_HOME` at
`$BUILDS_ROOT/Machine/Fritz/ci/cargo-home` for shared Cargo registry/Git downloads,
independent of `~/.cargo`. Package managers and compiler-cache tools coordinate
concurrent cache access; those caches do not require Fritz's output lock.
The sccache daemon identity and short startup lock use the shared cache root.

`scripts/build-cache.py` holds only the selected build root's exclusive lock
through compilation, tests, and staging. Different runners can prepare and
build concurrently without waiting on a global compiled-output lock, while
commands using the same outputs remain serialized. The login-session lock
continues to protect Keychain and UI test execution across the dedicated
account. Download/cache-tool locks and that session lock can still cause waits.
Checkout-local `dist/` staging and source cleanup retain their existing behavior;
there is no remote cache transfer.

Existing shared compiled outputs are left untouched for older runs; new runs
warm each runner's output root. Shared package/compiler caches keep their
existing paths and contents. Nothing is copied or deleted during migration.
Retire old output/toolchain directories only when no job is using them, and
preserve lock files while commands may be waiting on them.

## Build storage

Build and test tasks enter `scripts/build-cache.py`, which uses `Machine/Fritz` under `BUILDS_ROOT` (default `$HOME/Builds`). The CI paths above use the same root.
`FRITZ_BUILD_ROOT` overrides the writable output root, including direct script
calls and release tools. `FRITZ_CACHE_ROOT` separately selects package/compiler
cache storage and defaults to `FRITZ_BUILD_ROOT`, preserving the local layout.

Under `FRITZ_BUILD_ROOT`:

- `cargo/`: Rust debug/release outputs and incremental dependencies. Local
  worktrees share these by default; CI assigns each runner a separate root.
- `worktrees/<path-hash>/swift`, `swift-app`, and `DerivedData`: SwiftPM and Xcode
  build state for one physical checkout path. These databases contain absolute
  source paths and are not shared as writable state across worktrees.
- `.lock`: an advisory output lock held across builds, tests, and staging.
  Commands sharing a build root wait; separate roots proceed independently.
  `mise test-local` runs Rust and Swift groups concurrently inside the lock.
- `worktrees/<path-hash>/.lock`: a checkout lock taken before the output lock.
  Setup holds only this lock so another checkout can build while it resolves
  dependencies. Setup and builds in the same checkout serialize access to its
  SwiftPM scratch directories and Xcode DerivedData.

Under `FRITZ_CACHE_ROOT`:

- `swift-packages/` and `xcode-packages/`: shared package download caches.
  Cargo's downloads remain under `CARGO_HOME`. Package managers coordinate their
  own caches, so fetching dependencies can still wait on their locks.
- `compiler-cache/rust/` and `compiler-cache/xcode/`: sccache and Xcode compiler
  caches. sccache uses a private per-user socket directory under `/tmp`, with
  sockets keyed by cache-root hash to respect macOS's Unix socket path limit.
  Startup is serialized with a short cache-root lock and deferred until needed.
  Local workspace incremental compilation remains enabled; dependencies can
  reuse compiler results across source checkouts and runner output roots.

Cargo decides which artifacts remain fresh using its normal fingerprints;
sharing storage does not guarantee every compilation is reusable. Swift/Xcode
reuse downloaded packages across worktrees, while compiled app products remain
per checkout. Finished app bundles and update archives stay in `dist/`; runtime
data and credentials are unaffected. Opening the project directly in Xcode uses
Xcode's own locations; use `mise build` for this layout and complete app staging.

Existing `target`, `.build`, `app/.build`, and `dist/DerivedData` directories are
not migrated or deleted. After old builds stop, they can be removed manually.
To reclaim the new storage, stop all Fritz build commands and remove the desired
cache directories; preserve the root and checkout `.lock` files so waiting
processes never lock different files. Removing a worktree does not automatically
remove its build storage.

For direct commands, enter the wrapper rather than accessing shared Cargo output
without the lock:

```sh
python3 scripts/build-cache.py cargo build --locked
python3 scripts/build-cache.py python3 tests/integration.py
```

The wrapper exports the resolved `FRITZ_BUILD_ROOT` and `FRITZ_CACHE_ROOT`,
`CARGO_TARGET_DIR`, `FRITZ_TEST_BIN_DIR`,
`FRITZ_SWIFT_BUILD`, `FRITZ_APP_SWIFT_BUILD`, `FRITZ_SWIFT_CACHE`,
`FRITZ_DERIVED_DATA`, and `FRITZ_XCODE_CACHE`. Mise tasks pass these paths to
Swift and Xcode. Plain `cargo`/`swift` commands outside the wrapper
continue using their normal defaults. To get the resolved DerivedData path
without building, use `python3 scripts/build-cache.py --derived-data`.
The setup task uses `--setup` to configure these same paths with only the
checkout lock; reserve that mode for dependency resolution without compilation
or consumption of shared build outputs.

## Isolated UI and CLI verification

Use synthetic data and the mock provider for manual checks as well. For example,
after building, start the mock server in a terminal:

```sh
python3 tests/mock_provider.py
```

It prints the selected port. In another terminal, set `fritz_test_port` to that
port and create an isolated registry:

```sh
fritz_test_data="$(mktemp -d "${TMPDIR:-/tmp}/fritz-ui.XXXXXX")"
FRITZ_DATA_DIR="$fritz_test_data" FRITZ_KEYCHAIN_SERVICE="dev.fritz.provider-credentials.$(uuidgen)" \
  dist/FritzDebug.app/Contents/Resources/fritz \
  add-provider --name Test --provider openai-compatible \
  --base-url "http://127.0.0.1:$fritz_test_port/v1" --model fritz-test --default
FRITZ_DATA_DIR="$fritz_test_data" FRITZ_MODELS_DIR="$fritz_test_data/Models" mise dev-open
```

The launcher forwards the two directory overrides to the app. Verify the test
provider is present before interacting. After the check, run `mise dev-quit`
and stop the mock server with Ctrl-C in its terminal.

`FRITZ_DATA_DIR` isolates provider metadata, chat history, and drafts for
Release and Debug apps. It does **not** change the build’s Keychain service or macOS/Sparkle-managed window and update-engine preferences. Use newly created, keyless mock connections for Release app tests.
An explicit data override isolates both configuration and workspace files.
Ad hoc Debug builds use a checkout-specific provider service and configuration.
For CLI tests set `FRITZ_KEYCHAIN_SERVICE` to a fresh synthetic Fritz service.
The CLI does not read the containing app’s plist. The macOS Debug CLI defaults
to the development profile. Set both directory overrides on CLI commands that
access local models to avoid reading shared weights.

For a large workspace smoke test, launch the staged app against a disposable
profile once to create its schema and quit it. Seed the profile with
`sqlite3 "$fritz_test_data/projects.sqlite" < tests/fixtures/large_workspace.sql`
and relaunch. The fixture restores the conversation
with 100,000 entries, a 1 MiB message and a saved tool result. Check older
messages, opening the large text and viewing tool details.
`WorkspaceTests` exercises the same fixture through the production stores.

The resident-chat test builds a small one-layer GGUF in a temporary
directory and runs the real Metal path. It checks prefix transfer across a
32,768-token boundary, measured usage and the independent Local API cap.
Local-model unit tests use small deterministic HTTP fixtures for checksums,
interruption, cancellation, and atomic installation. CLI integration tests verify
the catalog and missing-model behavior without downloading weights. For an
explicit real-download smoke check, use an isolated `FRITZ_DATA_DIR`, install a
small catalog entry with `fritz local-models install MODEL_ID`, then add a `fritz`
provider and exercise streaming and cancellation. Use only the isolated test
directory's model files and provider registry. The native Metal runtime is bundled into fritz-harness.

After that explicit installation, run the opt-in native lifecycle check:

```sh
python3 tests/local_inference.py --data-dir "$fritz_test_data"
```

This uses an existing Fritz provider in the selected test directory; it never
downloads weights or contacts a remote provider. It checks streamed text,
cancellation, continued agent health, and clean Metal teardown when stdin closes
during generation. It is deliberately separate from `mise test`.
With a local instruction-following model, run the same script with
`--resident-cache` to check cache hits on follow-ups and invalidation after a
transcript edit.
Run it with `--shared-api` to check Chat and Local API inference through one
resident worker and verify the API stops serving the model when the worker exits.

When debugging, verify a PID's executable path belongs to the staged bundle
before attaching or terminating it. Do not use `killall`/`pkill` by app name.
Keep staged bundles and test data in this checkout. Use the build wrapper when
consuming shared Cargo outputs; do not bypass its lock or share SwiftPM scratch
directories or Xcode DerivedData between worktrees.

### Worker plan

To watch a plan run, stop the mock server and start the tool provider instead.
It prints its port; set `fritz_test_port` to it. The delay applies to each
worker's model reply, not to reads:

```sh
python3 tests/coding_provider.py --worker-delay 3
```

Add a provider for it to the isolated registry, using the `add-provider` command in
[isolated UI and CLI verification](#isolated-ui-and-cli-verification) with
`--model workers-monitor`, then open the app. Create a project with
Orchestration on and a temporary folder that contains `hello.txt`. Any message
runs four tasks. Three are ready at once, but Fritz runs at most two workers
together, so one waits for a slot. Two of the three read the folder, and the
fourth needs both reads. Include “without evidence” in the message to leave one
task with **Insufficient evidence** and its dependent task **Not started**.

## Shared libraries

The root `Package.swift` publishes `Fritz`, `FritzModelsRuntime`, `FritzState` and
`FritzUpdates`. The app package and Xcode target consume them and pin the same
[Swift Component Catalog](https://github.com/gabriel/swift-component-catalog) revision.
Use `mise test` for library, catalog and application tests on the Mac mini. The model catalog lives
in [catalog-v2.sqlite](https://github.com/gabriel/model-catalog/blob/main/Sources/ModelCatalog/catalog-v2.sqlite) and is consumed by both Swift and Rust.
The staged Xcode app must include the model catalog, Sparkle and Textual
resources, plus the component catalog and Bonsplit notices. See [the library guide](../libraries.md).

## Browser import and password filling

The Browser menu imports local Chrome, Chromium, Brave, and Edge profile data.
Discovery reads directory metadata only. Source SQLite connections use read-only
transactions, including committed WAL data. Keychain reads occur only after an
explicit Import action. The reader supports Chromium's macOS `v10` format and
cookie database versions through 24, checks the encrypted cookie's domain hash,
and rejects unsupported encryption. Reference contracts are Chromium's
[key provider](https://github.com/chromium/chromium/blob/156.0.8078.88/components/os_crypt/async/browser/keychain_key_provider.mm),
[encryptor](https://github.com/chromium/chromium/blob/156.0.8078.88/components/os_crypt/async/common/encryptor.cc),
and [cookie database](https://github.com/chromium/chromium/blob/156.0.8078.88/net/extras/sqlite/sqlite_persistent_cookie_store.cc).
Partitioned cookies are skipped because the public destination APIs cannot
preserve their partition keys. They must never be imported as unpartitioned.

Website passwords use the staged bundle's `FritzBrowserPasswordsService`,
separate from provider credentials and Chromium's cookie encryption item.
Debug and ad-hoc builds generate a new service when staging. Signed Release
builds use a stable edition-specific service. No password data is written to
application databases. Manual filling rechecks the main document's exact
origin and the form's destination, never submits, and never targets frames.

`BrowserImportTests` uses synthetic Keychain items, fixed independently generated
ciphertexts, and temporary SQLite databases with active WAL connections. It
covers domain-integrity failures, unsupported encryption, skipped records,
account replacement, origin isolation, and actual WebKit form filling. Run it
through `mise test-swift`. For UI verification, open Import in each staged
edition, inspect source selection, disabled options, status, cancellation, and
Quit. Do not import a personal profile or inspect its credentials as an automated
check. If import writes are interrupted, the reported completed records remain;
a retry merges and replaces matching records.

## Bundled llama.cpp runtime

Chat and Bosun statically link llama.cpp at
`6a72ead8115d17ffe8d37bd32d49cd1135548f96` through `native/bridge.cpp`.
CMake enables CPU and Metal with embedded shaders and Jinja chat support;
servers, tools, examples, subprocess support, OpenSSL, BLAS and OpenMP are disabled.
The native and opt-in Chromium builds pass an explicit macOS SDK to CMake,
honoring `SDKROOT` or resolving it with `xcrun` from the selected Xcode. This keeps an independently
updated Command Line Tools SDK from being mixed with an older Xcode linker.
The CMake build tree is keyed by checkout path and compiler environment inside
Cargo output storage, because CMake caches absolute source paths.
The app needs no additional runtime dylibs or inference service. Both `mise install`
and CI install the checksum-verified archive declared in `mise.toml`. The mise
environment points Cargo and CMake at that version's source directory outside
the checkout. Update the archive's revision and SHA-256, Bosun catalog engine
revision, and runtime qualification together when upgrading.

Each model handle serializes access to its context. Rust task cancellation sets
an atomic flag observed during model loading, prompt batches and token decoding;
workers retain ownership until native calls exit. Automatic context fitting
checks device buffers against the Metal working-set budget and checks the
combined resident host and device buffers against available system memory.
The fit check excludes Qwen 4's large embedding table when the runtime can
memory-map it and read it on demand.

Hancho can request a separate `ContextFit::Pageable` retry at the minimum
window with a 128-token microbatch. It keeps a 2 GiB system reserve and
counts at most a quarter of physical RAM in additional pageable memory.
At normal pressure, free, file-backed and purgeable pages can cover a larger
Metal allocation. This path reserves 15% of the recommended working set or
2 GiB, whichever is greater. At warning pressure the usual 25% or 4 GiB
reserve applies. Critical or unknown pressure blocks the retry. Test both
budgets in `tests/chat-fit.cpp` and verify the reported shortfall through
`fritz-gguf`. With weights loaded, the retry can use free and cached pages
above the reserve for a larger context. Check the original full-model
limits and the remaining RAM and Metal for cache and compute separately.
The retry can also use the rest of the allocated context block up to the
original target. Check that a follow-up inside this block reuses prompt
tokens without another load and that larger exact-prefix follow-ups can
transfer state. The Fritz app's ordinary fitting policy is unchanged.

Hancho also asks the shared runtime to resize while idle. Check an
unchanged file and a replaced file. A shrink releases the old context
first and clears the cache. Verify that the next send replays the whole
transcript and that later turns can reuse the new prefix. Growth keeps
the old window until its replacement works. It requires normal pressure,
the ordinary Metal limit and 3 GiB free or cached beyond the cost of the
new context and any temporary state. Verify an intermediate fit and a
pressure change during measurement with the fixed-budget tests.
The idle path keeps the loaded weights and the current KV precision.
After growth, verify both a full continuation and a template that
rewrites the assistant cue. The latter can still reuse the shorter
checkpoint. Editing the start of the transcript must prevent both.

Chat uses llama.cpp's model Jinja template, tool grammar and response parser.
Only complete, validated tool calls enter Fritz's existing action executor. Bosun retains its compiler,
slot mapping, probability normalization and typed answers, reading only the final
position's eligible logits without sampling an answer token.

See the [migration verification and package measurements](llama-runtime-migration-2026-11-10.md)
for the exercised native workflows and final artifact provenance.
