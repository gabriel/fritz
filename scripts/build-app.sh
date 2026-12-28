#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")/.."
if [[ "${FRITZ_BUILD_CACHE_ACTIVE:-}" != "$PWD" ]]; then
  exec mise exec -- python3 scripts/build-cache.py "$PWD/scripts/build-app.sh" "$@"
fi

configuration="${CONFIGURATION:-debug}"
source scripts/release-config.sh
case "$configuration" in
  debug)
    source scripts/dev-runtime.sh
    cargo_args=(build --locked --bin fritz)
    cargo_profile=debug
    xcode_configuration=Debug
    ;;
  release|beta)
    cargo_args=(build --locked --release --bin fritz)
    cargo_profile=release
    xcode_configuration=Release
    app_name=Fritz
    bundle_id=dev.fritz.app
    if [[ "$configuration" == beta ]]; then
      app_name="Fritz Beta"
      bundle_id+=".beta"
      data_directory='~/Library/Application Support/Fritz Beta/Data'
      configuration_directory='~/Library/Application Support/Fritz/Data'
      models_directory='~/Models'
      keychain_service=dev.fritz.provider-credentials
      session_service="$keychain_service.beta"
    fi
    ;;
  *) echo "CONFIGURATION must be debug, beta or release" >&2; exit 1 ;;
esac

browser_engine="${BROWSER_ENGINE:-webkit}"
browser_build_settings=()
case "$browser_engine" in
  webkit) ;;
  chromium)
    source scripts/chromium-build.sh
    if [[ "$configuration" != debug ]]; then
      bundle_id+=".chromium"
      app_name+=" Chromium"
      data_directory="~/Library/Application Support/$app_name/Data"
      configuration_directory='~/Library/Application Support/Fritz/Data'
      models_directory='~/Models'
      keychain_service="dev.fritz.provider-credentials"
      session_service="${session_service:-$keychain_service}.chromium"
    fi
    browser_build_settings=(
      'FRITZ_BROWSER_SWIFT_CONDITIONS=FRITZ_CHROMIUM'
      'FRITZ_BROWSER_BRIDGING_HEADER=Chromium/Chromium.h'
      "FRITZ_BROWSER_LIBRARY_PATH=\"$cef_build\""
      'FRITZ_BROWSER_LDFLAGS=-lFritzChromium'
    )
    ;;
  *) echo "error: BROWSER_ENGINE must be webkit or chromium" >&2; exit 1 ;;
esac

feed_url="${FRITZ_SPARKLE_FEED_URL:-}"
public_key="${FRITZ_SPARKLE_PUBLIC_ED_KEY:-}"
if [[ "$configuration" != release || "$browser_engine" == chromium ]]; then
  feed_url=""
  public_key=""
fi
if [[ -n "$feed_url" || -n "$public_key" ]]; then
  if [[ -z "$feed_url" || -z "$public_key" || "$feed_url" != https://* ]]; then
    echo "error: FRITZ_SPARKLE_FEED_URL (HTTPS) and FRITZ_SPARKLE_PUBLIC_ED_KEY must be set together" >&2
    exit 1
  fi
  key_bytes="$(printf '%s' "$public_key" | base64 -D 2>/dev/null | wc -c | tr -d '[:space:]')"
  if [[ "$key_bytes" != 32 ]]; then
    echo "error: FRITZ_SPARKLE_PUBLIC_ED_KEY must be a base64 Ed25519 public key" >&2
    exit 1
  fi
fi

source scripts/compiler-cache.sh
configure_compiler_cache
mkdir -p dist
app_bundle="$PWD/dist/$app_name.app"
if [[ "${FRITZ_DISTRIBUTION:-0}" == 1 ]]; then
  [[ "$configuration" != debug ]] || { echo "Distribution requires release or beta" >&2; exit 1; }
  signing_identity="$FRITZ_CODE_SIGN_IDENTITY"
elif [[ "$configuration" == debug || -z "${FRITZ_CODE_SIGN_IDENTITY:-}" ]]; then
  signing_identity="$("$MACOS_RELEASE_ROOT/macos-release" debug-identity)"
else
  signing_identity="$FRITZ_CODE_SIGN_IDENTITY"
fi
product_name="$app_name"
if [[ "$configuration" == debug ]]; then product_name="$debug_name"; fi
# Ad hoc development bundles have no stable signing identity.
if [[ "$signing_identity" == - && -n "${session_service:-}" ]]; then
  configuration_directory=""
  keychain_service="$session_service"
fi

quit_staged_app() {
  if [[ "${1:-}" == --open ]]; then
    swift scripts/quit-staged-app.swift "$bundle_id" "$PWD/dist"
  fi
}

open_staged_app() {
  if [[ "${1:-}" == --open ]]; then
    local args=(-n)
    local name
    for name in FRITZ_DATA_DIR FRITZ_MODELS_DIR; do
      if [[ -n "${!name:-}" ]]; then args+=(--env "$name=${!name}"); fi
    done
    /usr/bin/open "${args[@]}" "$app_bundle"
  fi
}

reuse_settings=("configuration=$configuration" "name=$app_name" "executable=$product_name" "bundle=$bundle_id"
  "version=$FRITZ_VERSION" "build_number=$FRITZ_BUILD_NUMBER" "identity=$signing_identity"
  "feed=$feed_url" "public_key=$public_key" "data=${data_directory:-}"
  "models=${models_directory:-}" "keychain=${keychain_service:-}"
  "browser=$browser_engine" "config=${configuration_directory:-}" "session=${session_service:-}")
if [[ "$browser_engine" == chromium && -n "${FRITZ_CEF_ROOT:-}" ]]; then
  reuse_settings+=("cef_root=$cef_root" "cef_digest=$cef_digest")
  if [[ -z "${FRITZ_CEF_PREFERENCES:-}" && -f "$cef_root/CEFPreferenceDefaults.json" ]]; then
    reuse_settings+=("cef_defaults=$(shasum -a 256 "$cef_root/CEFPreferenceDefaults.json" | cut -d' ' -f1)")
  fi
elif [[ "$browser_engine" == chromium ]]; then
  reuse_settings+=("cef_archive=$cef_sha256")
fi
if [[ "$browser_engine" == chromium && -n "${FRITZ_CEF_PREFERENCES:-}" ]]; then
  cef_preferences_digest=$(shasum -a 256 "$FRITZ_CEF_PREFERENCES" | cut -d' ' -f1)
  reuse_settings+=("cef_preferences=$cef_preferences_digest")
fi
local_build_settings=()
if [[ "${FRITZ_DISTRIBUTION:-0}" != 1 ]]; then
  local_build_settings=(ONLY_ACTIVE_ARCH=YES)
  if python3 scripts/app-build-reuse.py check "$app_bundle" "${reuse_settings[@]}"; then
    quit_staged_app "$@"
    printf '%s\n' "$app_bundle" > dist/.last-built-app
    open_staged_app "$@"
    exit 0
  else
    status=$?
    [[ "$status" == 10 ]] || exit "$status"
  fi
else
  if [[ "$browser_engine" == chromium ]]; then
    local_build_settings=(ONLY_ACTIVE_ARCH=YES)
  fi
  git diff --quiet HEAD || {
    echo "error: commit tracked changes before building a distribution artifact" >&2
    exit 1
  }
  distribution_commit="$(git rev-parse HEAD)"
  # Distribution replaces the same bundle; discard local reuse metadata first.
  rm -f "dist/.build-reuse-$configuration.json"
fi
if [[ "$browser_engine" == chromium ]]; then prepare_chromium; fi
package_authorization=()
if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
  # Public package downloads must not prompt for the runner's login Keychain.
  package_authorization=(-packageAuthorizationProvider netrc)
fi
start_compiler_cache
python3 scripts/parallel-build.py "$PWD/dist/build-logs" \
  cargo "${cargo_args[@]}" ::: \
  xcodebuild -quiet -project app/Fritz.xcodeproj -scheme Fritz \
  -configuration "$xcode_configuration" -derivedDataPath "$FRITZ_DERIVED_DATA" \
  -packageCachePath "$FRITZ_XCODE_CACHE" \
  ${package_authorization[@]+"${package_authorization[@]}"} \
  -destination "platform=macOS,arch=$(uname -m)" \
  -onlyUsePackageVersionsFromResolvedFile \
  FRITZ_PRODUCT_NAME="$product_name" PRODUCT_BUNDLE_IDENTIFIER="$bundle_id" \
  MARKETING_VERSION="$FRITZ_VERSION" \
  CURRENT_PROJECT_VERSION="$FRITZ_BUILD_NUMBER" \
  ${browser_build_settings[@]+"${browser_build_settings[@]}"} \
  "${xcode_cache_settings[@]}" ${local_build_settings[@]+"${local_build_settings[@]}"} CODE_SIGNING_ALLOWED=NO build

if [[ "${FRITZ_DISTRIBUTION:-0}" == 1 ]]; then
  git diff --quiet "$distribution_commit" || {
    echo "error: source changed during distribution compilation; rebuild from a committed checkout" >&2
    exit 1
  }
fi

xcode_bundle="$FRITZ_DERIVED_DATA/Build/Products/$xcode_configuration/$product_name.app"
test -d "$xcode_bundle" || { echo "error: missing $xcode_bundle" >&2; exit 1; }
quit_staged_app "$@"
if [ -d "$app_bundle" ]; then rm -rf "$app_bundle"; fi
ditto "$xcode_bundle" "$app_bundle"
cp "$CARGO_TARGET_DIR/$cargo_profile/fritz" "$app_bundle/Contents/Resources/fritz"
# Separate harness processes share one on-disk inference runtime. Relative
# aliases survive installation, DMG copying, and Sparkle updates.
ln -s fritz "$app_bundle/Contents/Resources/fritz-harness"
ln -s fritz "$app_bundle/Contents/Resources/fritz-decision-harness"
if [[ "$configuration" != debug ]]; then
  # Strip staged copies only, before signing; preserve shared Cargo outputs.
  strip -x "$app_bundle/Contents/Resources/fritz"
  strip -x "$app_bundle/Contents/MacOS/$app_name"
fi
package_checkouts="$FRITZ_DERIVED_DATA/SourcePackages/checkouts"
mkdir -p "$app_bundle/Contents/Resources/Licenses"
cp "$package_checkouts/swift-component-catalog/Packages/Bonsplit/LICENSE" "$app_bundle/Contents/Resources/Licenses/Bonsplit.txt"
cp "$package_checkouts/model-catalog/Epoch-AI.txt" "$app_bundle/Contents/Resources/Licenses/"
cp "$package_checkouts/model-catalog/Kingy-AI.txt" "$app_bundle/Contents/Resources/Licenses/"
cp LICENSE "$app_bundle/Contents/Resources/Licenses/Fritz-AGPL-3.0.txt"
cp "$FRITZ_FREEFALL_SOURCE/LICENSE" "$app_bundle/Contents/Resources/Licenses/Freefall.txt"
for dependency in swift-component-catalog model-catalog swift-forms-ui swift-settings-ui textual swiftui-math swift-concurrency-extras Inferno; do
  cp "$package_checkouts/$dependency/LICENSE" "$app_bundle/Contents/Resources/Licenses/$dependency.txt"
done
cp "$package_checkouts/textual/LICENSE-3rdparty.csv" "$app_bundle/Contents/Resources/Licenses/"
cp "$package_checkouts/swiftui-math/Sources/SwiftUIMath/mathFonts.bundle/LICENSE" "$app_bundle/Contents/Resources/Licenses/math-fonts.txt"
cp "$package_checkouts/Sparkle/LICENSE" "$app_bundle/Contents/Resources/Licenses/Sparkle.txt"
cp resources/licenses/*.txt "$app_bundle/Contents/Resources/Licenses/"

plist="$app_bundle/Contents/Info.plist"
browser_storage_id=default
if [[ "$configuration" == debug && ( "$browser_engine" == webkit || "$signing_identity" != - ) ]]; then
  browser_storage_id="$(python3 -c 'import pathlib, uuid; print(uuid.uuid5(uuid.NAMESPACE_URL, pathlib.Path.cwd().as_uri()))')"
  if [[ "$browser_engine" == webkit ]]; then
    plutil -insert FritzWebKitDataStoreID -string "$browser_storage_id" "$plist"
  fi
elif [[ "$configuration" == debug || "$signing_identity" == - ]]; then
  browser_storage_id="$(uuidgen | tr '[:upper:]' '[:lower:]')"
fi
plutil -insert FritzBrowserPasswordsService -string "$bundle_id.website-passwords.$browser_storage_id" "$plist"
if [[ "$browser_engine" == chromium ]]; then
  plutil -insert FritzBrowserStorageIdentifier -string "$browser_storage_id" "$plist"
  plutil -insert FritzBrowserKeychainService -string "$bundle_id.browser.$browser_storage_id" "$plist"
  plutil -insert FritzBrowserKeychainAccount -string "$bundle_id.browser.$browser_storage_id" "$plist"
fi
if [[ -n "${session_service:-}" ]]; then
  plutil -replace CFBundleName -string "$app_name" "$plist"
  plutil -replace CFBundleDisplayName -string "$app_name" "$plist"
  plutil -insert FritzDataDirectory -string "$data_directory" "$plist"
  plutil -insert FritzModelsDirectory -string "$models_directory" "$plist"
  plutil -insert FritzKeychainService -string "$keychain_service" "$plist"
  plutil -insert FritzSessionKeychainService -string "$session_service" "$plist"
  if [[ -n "$configuration_directory" ]]; then
    plutil -insert FritzConfigurationDirectory -string "$configuration_directory" "$plist"
  fi
fi
if [[ "$configuration" == debug ]]; then
  # The Mac mini launch helper checks bundle ownership before replacing a running app.
  data_id=$("$MACOS_RELEASE_ROOT/macos-release" debug-app --bundle-id "$bundle_id" data-id)
  plutil -insert FritzDataIdentifier -string "$data_id" "$plist"
  # Retain the existing checkout-scoped preference domains for each edition.
  preferences="dev.fritz.FrizDebug.$path_hash"
  if [[ "$browser_engine" == chromium ]]; then preferences+=.chromium; fi
  plutil -insert FritzPreferencesSuite -string "$preferences" "$plist"
  plutil -insert FritzReplacesRunningDebugApp -bool true "$plist"
fi
if [[ -n "$feed_url" ]]; then
  plutil -insert SUFeedURL -string "$feed_url" "$plist"
  plutil -insert SUPublicEDKey -string "$public_key" "$plist"
  plutil -insert SUEnableAutomaticChecks -bool true "$plist"
fi

sign_options=(--sign "$signing_identity")
if [[ "$signing_identity" != - ]]; then sign_options+=(--options runtime); fi
if [[ "${FRITZ_DISTRIBUTION:-0}" == 1 ]]; then
  sign_options+=(--timestamp)
  if [[ -n "$FRITZ_RELEASE_CREDENTIALS_DIR" ]]; then
    "$MACOS_RELEASE_ROOT/macos-release" keychain unlock "$FRITZ_RELEASE_CREDENTIALS_DIR"
    sign_options+=(--keychain "$FRITZ_RELEASE_CREDENTIALS_DIR/signing.keychain-db")
  fi
fi
if [[ "$browser_engine" == chromium ]]; then
  stage_chromium "$app_bundle" "$product_name" "$bundle_id" "${sign_options[@]}"
fi
# Xcode's debug launcher loads a sibling dylib. Library validation requires
# these embedded libraries to carry the same team signature as the executable.
if [[ "$configuration" == debug && "$signing_identity" != - ]]; then
  for library in "$app_bundle"/Contents/MacOS/*.dylib; do
    if [[ -f "$library" ]]; then codesign --force "${sign_options[@]}" "$library"; fi
  done
fi
sparkle="$app_bundle/Contents/Frameworks/Sparkle.framework"
test -d "$sparkle" || { echo "error: Sparkle.framework was not embedded" >&2; exit 1; }
"$MACOS_RELEASE_ROOT/macos-release" sign-sparkle "$app_bundle" "${sign_options[@]}"
agent_requirements=()
agent_id=dev.fritz.agent
if [[ "$configuration" == debug ]]; then
  # Never satisfy the installed agent's team-wide Keychain requirement.
  agent_id=dev.fritz.agent.debug
elif [[ "$signing_identity" != - ]]; then
  # Login Keychain ACLs use the reader's designated requirement. Bind the
  # common agent identity to the signing team across Development and Developer ID.
  team="$(codesign -dvv "$sparkle" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
  [[ "$team" =~ ^[A-Z0-9]{10}$ ]] || { echo "error: signing team is required" >&2; exit 1; }
  agent_requirements=(--requirements "=designated => identifier \"dev.fritz.agent\" and anchor apple generic and certificate leaf[subject.OU] = \"$team\"")
fi
codesign --force "${sign_options[@]}" --identifier "$agent_id" \
  ${agent_requirements[@]+"${agent_requirements[@]}"} "$app_bundle/Contents/Resources/fritz"
codesign --force "${sign_options[@]}" --identifier "$bundle_id" \
  --entitlements app/Resources/Fritz.entitlements "$app_bundle"
codesign --verify --deep --strict "$app_bundle"
if [[ "${FRITZ_DISTRIBUTION:-0}" != 1 ]]; then
  python3 scripts/app-build-reuse.py record "$app_bundle" "${reuse_settings[@]}"
fi
printf '%s\n' "$app_bundle" > dist/.last-built-app
if [[ "${FRITZ_DISTRIBUTION:-0}" == 1 ]]; then
  source_record=dist/release-source.json
  if [[ "$configuration" == beta ]]; then source_record=dist/beta-release-source.json; fi
  if [[ "$browser_engine" == chromium ]]; then source_record=dist/chromium-release-source.json; fi
  python3 - "$source_record" "$FRITZ_VERSION" "$FRITZ_BUILD_NUMBER" "$distribution_commit" <<'PYSOURCE'
import json
import sys
from pathlib import Path
Path(sys.argv[1]).write_text(json.dumps({
    'version': sys.argv[2], 'build': sys.argv[3],
    'commit': sys.argv[4],
}) + '\n')
PYSOURCE
fi
echo "Built $app_bundle"
open_staged_app "$@"
