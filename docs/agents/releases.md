# Fritz releases

`make beta` and `mise beta` run the [macos-release](https://github.com/gabriel/macos-release)
CLI under Fritz’s build lock. The mise HTTP tool is pinned by full commit and
SHA-256. When updating it, change both fields and run `mise install` and the
release tests. Fritz owns `release.toml`, the app build and the installer layout.
The shared CLI handles signing helpers, version selection, packaging, notarization,
appcasts, GitHub and R2. Run helper commands through `mise exec` so they use
the same pinned revision.

Fritz's release identity uses bundle ID `dev.fritz.app`, Sparkle Keychain
account `fritz`, the custom domain configured in `website/wrangler.jsonc`,
and R2 bucket `fritz-updates`. The Apple notarization profile is configured
through `FRITZ_NOTARY_PROFILE` (default `REL`).

Both editions package the signed app and Finder layout in an HFS+ DMG with
lossless LZMA (`ULMO`) compression. macOS 10.15 and later can mount this format.

## One-time setup

The public Sparkle key is in `release.toml`. Its private half was
generated with the pinned Sparkle `generate_keys --account fritz` tool and stays
in this macOS user's Keychain. To inspect the public key on this machine:

```sh
"$(python3 scripts/build-cache.py --derived-data)/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys" \
  --account fritz -p
```

If prerelease preparation reports `No existing signing key found!`, unlock the
Keychain containing the existing Fritz Sparkle signing key or restore that key
from its secure backup into the configured `FRITZ_SPARKLE_KEY_ACCOUNT` (default
`fritz`). Retry the public-key inspection above and confirm it matches the
configured public key before rerunning `mise beta` or `mise staging`. Do not
generate a replacement key for the published feed; existing installations trust
the configured public key.

## Unattended releases on macOS

Use a dedicated release keychain when publishing from a scheduled job, SSH,
or another session that must work while the login keychain is locked.
Provision it once under the macOS account that will run the release. Run the
following commands from a Fritz checkout:

```sh
release_credentials="$HOME/Library/Application Support/Fritz Release"
mise exec -- macos-release keychain init "$release_credentials"
```

The directory is owner-only. It contains the release keychain and a generated
unlock credential that the release process reads directly from disk. Protect
the directory as signing material. Anyone with access to those files and the
release account can use the keys. For isolation from your desktop account,
provision the directory under a dedicated macOS account.

Populate `signing.keychain-db` with these existing Fritz credentials:

1. Import the existing Developer ID Application identity, including its private
   key. In Keychain Access, open the new keychain via **File → Add Keychain**,
   then import the existing identity from its password-protected PKCS#12 backup
   into that keychain. If the only copy is in the login keychain, the current key
   owner can export the single Fritz identity once from **My Certificates**.
   During the first credentials check, authorize `codesign` to use that
   private key with **Always Allow** if macOS prompts. Set up the certificate
   chain for this identity on the release Mac as usual.
2. Import the existing Sparkle export from a secure backup. If the current key
   owner needs to create that backup, use the pinned `generate_keys` tool
   with `--account fritz -x` from the account that last signed the Fritz feed,
   writing to an owner-only temporary location. Feed the export directly to the
   import command below and remove the temporary export after import.
3. Use `xcrun notarytool store-credentials` to store the configured profile
   (default `REL`) in the dedicated keychain. Authenticate to the same Apple
   Developer team used for the release. This profile is separate from the
   Developer ID private key.

```sh
mise exec -- macos-release keychain import-sparkle \
  "$release_credentials" fritz < /secure/path/to/existing-sparkle-export
xcrun notarytool store-credentials REL --keychain "$release_credentials/signing.keychain-db"
FRITZ_RELEASE_CREDENTIALS_DIR="$release_credentials" mise check-release-credentials
```

The check queries Apple's notarization service, verifies a test signature
against the Sparkle public key already shipped with Fritz, and code-signs a
temporary executable with the Developer ID identity. It exits before building
or publishing a release. After it passes, enable the default directory for
`mise beta` and other release targets:

```sh
touch "$release_credentials/enabled"
```

For a different absolute directory, set `FRITZ_RELEASE_CREDENTIALS_DIR` in the
release process instead. The release scripts open only the dedicated keychain
for signing and notarization. GitHub CLI and Wrangler still need publication
access under the account or environment that runs the release.

## Publication service setup

Set up Cloudflare access with `cd website && npx wrangler login` in an
interactive terminal, or supply `CLOUDFLARE_API_TOKEN` and
`CLOUDFLARE_ACCOUNT_ID` for Wrangler. Create the dedicated bucket once:

```sh
cd website
npm ci
npx wrangler r2 bucket create fritz-updates
```

Before the first publication, deploy `website/worker.mjs` with
`cd website && npx wrangler deploy` to establish the custom domain in
`website/wrangler.jsonc`. The Cloudflare account must own the configured zone and
permit custom domains for Workers. Confirm the configured hostname resolves
after that deployment. Prerelease targets read this domain's appcast before
building; an empty bucket returns HTTP 404. They redeploy the Worker during
publication. The Worker serves the appcast from R2 with `no-store` and versioned
DMGs with immutable caching and byte-range support.

## Chromium installer

The Chromium edition has its own app identity, versioned archive, and GitHub
prerelease tag. It uses manual installs for updates. Build on Apple silicon from
a clean, committed checkout with the release credentials configured:

```sh
mise check-release-credentials
FRITZ_VERSION=0.1.20 FRITZ_BUILD_NUMBER=21 mise chromium-archive
```

Submit the resulting `dist/updates/Fritz-Chromium-0.1.20-arm64.dmg` to
`xcrun notarytool submit --keychain-profile "$FRITZ_NOTARY_PROFILE" --wait`,
then run `xcrun stapler staple` and `xcrun stapler validate` on the DMG. Generate
a SHA-256 checksum after stapling. Publish the DMG, checksum, and adjacent
`.source.json` to a GitHub prerelease named for the Chromium version. Use a
`chromium-v0.1.20` tag pointing to the commit recorded in the source JSON.

Upload the notarized DMG as `updates/Fritz-Chromium-0.1.20-arm64.dmg` in the
`fritz-updates` R2 bucket with the same immutable caching as Fritz DMGs. Use a
new version for each archive. After the object is available, upload a
`chromium-version.txt` file to the bucket root containing only the version
(`0.1.20` in this example). The homepage reads the pointer and uses the actual
object size. Verify the version, size, and download URL at
`https://getfritz.app/chromium-download.json`. The default Sparkle feed serves
the WebKit edition.

## Home page

Cloudflare Workers Builds redeploys the home page for changes to `website/*` on
`gabriel/fritz` main. Preview builds are off.
In the `fritz-updates` Worker’s **Settings → Builds**, the production root is
`/website`. Cloudflare runs `npm test` on Node 24.22.2 before deploying with
`npx wrangler deploy --keep-vars`. A failed test stops the deployment.

Check the build for the merged commit in Cloudflare. If a manual deployment
is needed, authenticate Wrangler and run
`cd website && npm ci && npm test && npm run deploy` from the intended commit.
Both paths preserve dashboard variables and leave release archives and the
appcast in R2 untouched. Check the homepage, appcast and download redirect.

The independent [model-catalog workflow](https://github.com/gabriel/model-catalog/actions/workflows/catalog.yml)
publishes `/catalog` and `/supported-models.json`, including the legacy JSON URL.
Its Worker owns only the catalog routes and uses a dedicated R2 bucket. For
verification and recovery use the [catalog runbook](https://github.com/gabriel/model-catalog/blob/main/docs/publishing.md).
A homepage deployment does not change the active catalog.

The Worker redirects legacy page URLs before serving the home page and
Chromium page from `website/public/`. Other static assets are served directly.
`_headers` sets the Content Security Policy, so keep scripts and styles in
separate files. `/download`
redirects to the newest Release DMG in the appcast, or the newest Beta before a
Release exists. The page reads the same appcast to show the default WebKit
build's version and DMG size. The Apple silicon Chromium download has its own
version and reads its DMG size from R2 through `/chromium-download.json`. The
homepage links to the experimental edition's download page at `/chromium/`. The raven, favicon, touch icon, and social card
come from `design/branding/export.py`.

Orchestration first ships in 0.1.27. Until a Release at that version or later
is in the appcast, the homepage offers the newest 0.1.27 Beta below the
main download. `orchestrationBeta` in `website/public/appcast.mjs` decides this.

`website/public/run.mjs` plays the homepage's example run. Keep its presets,
source limits and scheduling in step with [worker routing](../decision-models.md#worker-routing)
and [worker agents](../chat.md#worker-agents). It uses made-up data and calls no models.

The homepage's **Dev** section lists the Swift and Rust libraries Fritz uses.
`npm test` compares it with the Swift package and Cargo manifests, so add or
remove a library there in the same change.

To refresh the [GitHub README](../../README.md) screenshots, run this on a
logged-in Mac:

```sh
python3 scripts/capture-readme.py
# Reuse a current staged build:
python3 scripts/capture-readme.py --skip-build
```

The script captures a sample balcony garden chat
and the **Local Models** window in both appearances under `docs/screenshots/`.
Allow room for a 1120 × 485 point catalog window at (40, 60). Check the visible
models, filters and example reply in both themes before committing.

The script launches `dist/Fritz.app` with a temporary `FRITZ_DATA_DIR` and
empty model directory. A keyless loopback provider streams the sample response.
The script sends the prompt through the
app’s Accessibility controls, waits for the reply to persist, enters a
follow-up draft and captures both appearances with ScreenCaptureKit.

The default chat capture size is 600 × 620 points. `--width` and `--height` change it.
The caller needs Accessibility permission for System Events
and Screen Recording permission for the capture helper. Grant these in macOS
System Settings if capture reports a permission error, then rerun. The script
refuses to reuse an already-running instance of this checkout's Release app and
quits only the instance it launched. Temporary chat/provider data is removed on
exit. `FRITZ_DATA_DIR` does not isolate Release UserDefaults or the Keychain, but
this capture uses no keys; macOS may retain the app's window geometry.

The Beta, Staging, promotion, and publication retry targets deploy the current
page with the Worker. Run `npm --prefix website test` after editing it. To preview
locally, seed the local bucket and start Wrangler; nothing is uploaded:

```sh
cd website
npx wrangler r2 object put fritz-updates/appcast.xml --local --file=../dist/updates/appcast.xml
npx wrangler dev --local
```

`FRITZ_CODE_SIGN_IDENTITY` defaults to the Fritz team's Developer ID
Application certificate. Check access to the configured notarization profile
before building:

```sh
mise check-release-credentials
```

## Staging, Beta, and promotion

The DMG contains `Fritz.app` and a shortcut to `/Applications`, arranged over
Fritz's branded drag-to-install background. `mise update-archive` creates this
layout locally without publishing. `scripts/dmg-settings.py` controls the
Finder window and icon positions; the artwork and export instructions live in
[`design/dmg/`](../../design/dmg/README.md).

For Beta, the regular DMG remains the in-place Sparkle update. The same release
task also builds and notarizes `dist/standalone/Fritz-Beta-<version>.dmg` with
`Fritz Beta.app`. Keep that installer and its source record for publication retries.
GitHub receives both installers and their checksums. Only the regular installer
enters the Sparkle input directory and appcast. Standalone Beta updates are manual.

Archive creation installs the hash-locked `dmgbuild`, `ds_store`, and `mac_alias`
release tools into a Python virtual environment under the build cache on first
use. These tools write the Finder metadata directly and are never bundled into
the app. The build works without a logged-in Finder session or Finder automation
permission. Tool versions and wheel hashes are in the pinned tool’s `dmg-requirements.txt`.

Keep `Cargo.toml`, `Cargo.lock`, `app/project.yml`, and the generated Xcode
project at the same source app version. Prerelease targets use these as minimum
version defaults; their selected app version and build number are passed to the
build without modifying source files. Run the affected tests and stage a Release
app first:

```sh
mise test
mise check
CONFIGURATION=release mise build
mise beta
```

`mise beta` increments the prerelease suffix, for example from `0.1.23-beta.1`
to `0.1.23-beta.2`. Staging uses its own sequence, starting at `0.1.23-staging.1`
on the same release base. Both targets advance to the next patch after a
numeric release version is used. Previously published numeric Beta and
Staging versions still reserve their numbers. Use a higher three-part
`FRITZ_VERSION` to start a new series explicitly.

The build number increases across all channels. Selection considers source
defaults, local artifacts, and the local and live appcasts. Beta and promotion
also check GitHub Releases. Prerelease suffixes keep every DMG URL unique.
Published appcast items are merged into the local feed to preserve channel
history. HTTP 404 allows an initial publication. Other HTTP failures,
network errors, and malformed feeds stop the target before building.

After testing the Beta, run `mise promote` from the source commit you want
to release. The target selects the latest Beta in the published Fritz appcast
and builds its three-part version, for example `0.1.23` from
`0.1.23-beta.2`, with a new build number. The next Beta starts at
`0.1.24-beta.1`. A numeric Beta published before suffixes were introduced
can still be promoted in place using its matching staged app and archive.
Staging updates stay out of the website download selection and are ineligible
for promotion.

The targets verify credentials before building, refuse to replace existing
local archives, then build, notarize, staple, sign the appcast, deploy the
Worker, upload the DMG and appcast, and verify the live URLs. They run setup
when the pinned tools or Sparkle release tools are missing.

Use `mise publish-beta`, `mise publish-staging`, or `mise publish-release` to
retry publication once the notarized archive and appcast are ready. These
targets read the version and build number from the staged app. Keep the
staged app, archive, source metadata, and appcast together until publication
finishes. An explicit `FRITZ_BUILD_NUMBER` must exceed every known build.

Release defaults in `release.toml` can be overridden through
`FRITZ_VERSION`, `FRITZ_BUILD_NUMBER`, `FRITZ_CODE_SIGN_IDENTITY`,
`FRITZ_NOTARY_PROFILE`, `FRITZ_SPARKLE_FEED_URL`,
`FRITZ_SPARKLE_PUBLIC_ED_KEY`, `FRITZ_UPDATE_DOWNLOAD_URL_PREFIX`, and
`FRITZ_HOMEPAGE_URL`. If the hostname changes, update the Worker custom domain
and `FRITZ_RELEASE_BASE_URL` together. The private Sparkle key is never placed
in the repository, an environment variable, or the app bundle.

## GitHub Releases

Beta and Release publications also publish the same notarized DMG and
`SHA256SUMS.txt`, and per-version source metadata to [GitHub Releases](https://github.com/gabriel/fritz/releases).
Staging stays on the Fritz update service. Authenticate GitHub CLI with
`gh auth login` using an account with write access to `gabriel/fritz` before
running `mise beta`, `mise publish-beta`, or `mise promote`.
On another Mac or over SSH, check access from the account and shell that
run the release. From the checkout, run
`mise exec -- macos-release check-github`.
This checks repository write permission without building or publishing.

Beta version selection includes GitHub releases as well as local artifacts and
the published appcast, preventing reuse of GitHub-only versions and build numbers.
Each GitHub release must retain its `Fritz-{version}.source.json` asset for this
inventory. An incomplete draft or missing metadata stops selection with an error.

Commit tracked changes before a distribution build. The build records its
source commit, version, and build number in `dist/release-source.json`;
archive creation keeps a per-version copy at
`dist/updates/Fritz-{version}.source.json`. Keep that file alongside the staged
app, DMG, and appcast for publication and promotion. GitHub tags use that recorded
commit even if publication is retried from a later checkout. Archives prepared
before source metadata was introduced need a new distribution build and version.
The DMG is Developer ID signed before notarization.

`mise beta` and `mise publish-beta` create prerelease tags such as
`v0.1.23-beta.2`. `mise promote` publishes a separate stable tag such as
`v0.1.23` and marks it latest. Legacy numeric Betas keep their existing tag
when promoted. GitHub publication follows verification of the live Fritz
appcast. On timeouts, connection resets or HTTP
408, 500, 502, 503 or 504, the helper retries
after 1, 2, and 4 seconds. It retries individual inventory reads and access
checks. During publication it rechecks the tag, draft, and uploaded assets
before writing again. Authentication errors and conflicting assets stop
publication immediately.

On the [signing host](https://github.com/gabriel/macos-release/blob/7b20a23b48137dcc1a704c0652236e52a52511d8/docs/host-beta.md#recovery)
with `recover_beta` enabled, a newer main during notarization leaves the
rolling feed unchanged and reserves the build. The next green push can
publish. The host retries GitHub timeouts and carries unfinished uploads
forward to the next authorized request. Once the feed is live, recovery
verifies it against the staged appcast and finishes only the matching
GitHub release. Keep the checkout and `dist/` intact between requests.

For manual publication, if the service remains unavailable, keep `dist/` intact. Check the
[live appcast](https://getfritz.app/appcast.xml) before retrying. If no
newer update has gone live, run `make publish-beta` or `make publish-release`
in the checkout that prepared the update. These targets check the live feed before writing and reject a newer or conflicting build.

GitHub uploads are prepared as a draft and verified before publication. Retries
resume missing assets and check existing asset checksums and the tag's source
commit. A retry of a previously promoted numeric Beta preserves the Release.

## Website domains

Keep `getfritz.app` first in the Worker's routes. Publication checks the first
route against the release base URL. Keep `fritz.rel.me` attached to the same
Worker so installed clients can fetch their original feeds, archives, and
model metadata directly. Only the public pages redirect to the new domain.
