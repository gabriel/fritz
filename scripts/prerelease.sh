#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
channel="${1:-}"
case "$channel" in
  beta|staging|release|check-release-credentials) ;;
  *) echo "error: use mise beta, mise staging, mise promote, or mise check-release-credentials" >&2; exit 64 ;;
esac
task="$channel"
if [[ "$channel" == release ]]; then task=promote; fi
# Resolve the repository's Rust toolchain before release preparation or npm work.
cargo --version
export FRITZ_DISTRIBUTION=1 BROWSER_ENGINE=webkit
explicit_version="${FRITZ_VERSION:+--explicit-version}"
explicit_build="${FRITZ_BUILD_NUMBER:+--explicit-build}"
source scripts/release-config.sh

for variable in FRITZ_VERSION FRITZ_BUILD_NUMBER FRITZ_CODE_SIGN_IDENTITY \
  FRITZ_SPARKLE_FEED_URL FRITZ_SPARKLE_PUBLIC_ED_KEY \
  FRITZ_UPDATE_DOWNLOAD_URL_PREFIX FRITZ_HOMEPAGE_URL FRITZ_NOTARY_PROFILE; do
  if [[ -z "${!variable:-}" ]]; then
    echo "error: $variable is required for mise $task" >&2
    exit 1
  fi
done
if [[ ! "$FRITZ_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ||
      ! "$FRITZ_BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]]; then
  echo "error: set a semantic FRITZ_VERSION and a monotonic positive FRITZ_BUILD_NUMBER" >&2
  exit 1
fi
if [[ "$FRITZ_CODE_SIGN_IDENTITY" == - ]]; then
  echo "error: FRITZ_CODE_SIGN_IDENTITY must be a Developer ID Application identity" >&2
  exit 1
fi
if [[ "$FRITZ_SPARKLE_FEED_URL" != https://* ||
      "$FRITZ_UPDATE_DOWNLOAD_URL_PREFIX" != https://* ||
      "$FRITZ_HOMEPAGE_URL" != https://* ]]; then
  echo "error: the feed, download prefix, and homepage must be HTTPS URLs" >&2
  exit 1
fi
if [[ "$channel" != check-release-credentials ]]; then
  published_appcast="$(mktemp "${TMPDIR:-/tmp}/fritz-published-appcast.XXXXXX")"
  github_inventory="${published_appcast}.github.json"
  trap 'rm -f "$published_appcast" "$github_inventory"' EXIT
  status="$(curl --silent --show-error --location --retry 2 --max-time 30 \
    --output "$published_appcast" --write-out '%{http_code}' "$FRITZ_SPARKLE_FEED_URL")"
  case "$status" in
    200) ;;
    404) rm -f "$published_appcast" ;; # First publication has no feed yet.
    *) echo "error: cannot read published appcast (HTTP $status)" >&2; exit 1 ;;
  esac
  selection_args=("$FRITZ_VERSION" "$FRITZ_BUILD_NUMBER" "$published_appcast" --channel "$channel")
  if [[ -n "$explicit_version" ]]; then selection_args+=("$explicit_version"); fi
  if [[ -n "$explicit_build" ]]; then selection_args+=("$explicit_build"); fi
  if [[ "$channel" != staging ]]; then
    python3 scripts/publish-github-release.py "$channel" --inventory "$github_inventory"
    selection_args+=(--github-inventory "$github_inventory")
  fi
  next="$(python3 scripts/next-release.py "${selection_args[@]}")"
  read -r version build legacy_build <<< "$next"
  if [[ "$version" == legacy ]]; then
    ./scripts/promote-release.sh "$build" "$legacy_build"
    exit 0
  fi
  export FRITZ_VERSION="$version" FRITZ_BUILD_NUMBER="$build"
  archive="dist/updates/Fritz-$FRITZ_VERSION.dmg"
  echo "Preparing Fritz $FRITZ_VERSION ($FRITZ_BUILD_NUMBER) for $channel."
fi

# Check credentials before spending time on the release build.
fritz_open_release_keychain
xcrun notarytool history --keychain-profile "$FRITZ_NOTARY_PROFILE" \
  ${fritz_release_keychain_options[@]+"${fritz_release_keychain_options[@]}"} >/dev/null
sparkle_bin="$(python3 scripts/build-cache.py --derived-data)/SourcePackages/artifacts/sparkle/Sparkle/bin"
release_dependencies_ready() {
  [[ -x "$sparkle_bin/generate_keys" &&
     -x "$sparkle_bin/generate_appcast" && -x "$sparkle_bin/sign_update" ]]
}
if ! release_dependencies_ready; then
  # Setup reuses the paths and lock held by the release task.
  mise setup
  release_dependencies_ready || { echo "error: setup did not resolve the Sparkle tools" >&2; exit 1; }
fi
if [[ -n "${FRITZ_RELEASE_CREDENTIALS_DIR:-}" ]]; then
  fritz_open_release_keychain
  # A signature over this checkout's manifest proves that the dedicated key still
  # matches the public key installed in existing copies of Fritz.
  signature="$(fritz_sparkle "$sparkle_bin/sign_update" -p Cargo.toml)"
  swift -suppress-warnings scripts/release-keychain.swift verify-sparkle \
    "$FRITZ_SPARKLE_PUBLIC_ED_KEY" "$signature" Cargo.toml
elif ! public_key="$("$sparkle_bin/generate_keys" --account "$FRITZ_SPARKLE_KEY_ACCOUNT" -p)"; then
  # Sparkle reports missing keys on stdout, which command substitution captures.
  if [[ -n "$public_key" ]]; then printf '%s\n' "$public_key" >&2; fi
  echo "error: cannot read the Sparkle public key for Keychain account '$FRITZ_SPARKLE_KEY_ACCOUNT'; unlock the Keychain or restore the existing Fritz signing key, then retry mise $task. Do not generate a replacement key for the published feed." >&2
  exit 1
elif [[ "$public_key" != "$FRITZ_SPARKLE_PUBLIC_ED_KEY" ]]; then
  echo "error: Fritz's Sparkle Keychain key does not match the configured public key" >&2
  exit 1
fi
if [[ -n "${FRITZ_RELEASE_CREDENTIALS_DIR:-}" || "$channel" == check-release-credentials ]]; then
  (
    probe="$(mktemp -t fritz-release-signing)"
    trap 'rm -f "$probe"' EXIT
    cp /usr/bin/true "$probe"
    codesign --force --sign "$FRITZ_CODE_SIGN_IDENTITY" --timestamp=none \
      ${fritz_release_keychain_options[@]+"${fritz_release_keychain_options[@]}"} "$probe"
    codesign --verify --strict "$probe"
  )
fi
if [[ "$channel" == check-release-credentials ]]; then
  echo "Verified Apple notarization credentials, Fritz Sparkle signing, and Developer ID signing."
  exit 0
fi
if [[ ! -f website/node_modules/.package-lock.json ||
      website/package-lock.json -nt website/node_modules/.package-lock.json ]]; then
  npm --prefix website ci
fi
(
  cd website
  npx --no-install wrangler whoami >/dev/null
  npx --no-install wrangler r2 bucket info fritz-updates >/dev/null
)
CONFIGURATION=release ./scripts/build-app.sh
authority="$(codesign -dvvv dist/Fritz.app 2>&1 | sed -n 's/^Authority=//p' | head -1)"
if [[ "$authority" != "Developer ID Application:"* ]]; then
  echo "error: the staged app is not signed with a Developer ID Application identity" >&2
  exit 1
fi
./scripts/create-update-archive.sh
notarize_installer() {
  fritz_open_release_keychain
  xcrun notarytool submit "$1" --keychain-profile "$FRITZ_NOTARY_PROFILE" \
    ${fritz_release_keychain_options[@]+"${fritz_release_keychain_options[@]}"} --wait
  xcrun stapler staple "$1"
  xcrun stapler validate "$1"
}
notarize_installer "$archive"
if [[ "$channel" == beta ]]; then
  CONFIGURATION=beta ./scripts/build-app.sh
  ./scripts/create-update-archive.sh beta
  notarize_installer "dist/standalone/Fritz-Beta-$FRITZ_VERSION.dmg"
fi
./scripts/prepare-update.sh "$channel"
./scripts/publish-update.sh "$channel"
echo "Fritz $FRITZ_VERSION $channel is published at $FRITZ_SPARKLE_FEED_URL."
