#!/bin/bash
# Compile and verify both Debug editions before the shared GUI session begins.
set -euo pipefail
[[ "${MACOS_RELEASE_RUNNER:?}" == self-hosted ]]
DEVELOPER_DIR=$(python3 scripts/ci-xcode.py)
export DEVELOPER_DIR
SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
export SDKROOT
xcodebuild -version
swift --version
cargo --version
cmake --version
python3 --version
node --version
xcodegen --version
gh --version

# SwiftPM and CMake store absolute paths. Preserve warm outputs only for
# the same runner, physical storage and toolchain.
fingerprint=$({ xcodebuild -version; swift --version; xcrun --sdk macosx --show-sdk-version; rustc -vV; cmake --version; } | shasum -a 256 | cut -d ' ' -f 1)
ci_root=$(cd "${BUILDS_ROOT:-$HOME/Builds}/Machine/Fritz/ci" && pwd -P)
runner_key=$(printf '%s\0' "$RUNNER_NAME" "$ci_root" | shasum -a 256 | cut -c 1-16)
FRITZ_CI_METAL_COMPILER=$(xcrun --sdk macosx --find metal)
export FRITZ_CI_METAL_COMPILER
export FRITZ_BUILD_ROOT="$ci_root/runners/$runner_key/$fingerprint"
export FRITZ_CACHE_ROOT="$ci_root/shared/$fingerprint"
# ci-test must use the same SDK and compiled binaries.
for key in DEVELOPER_DIR SDKROOT FRITZ_CI_METAL_COMPILER FRITZ_BUILD_ROOT FRITZ_CACHE_ROOT; do
  printf '%s=%s\n' "$key" "${!key}" >> "$GITHUB_ENV"
done

FRITZ_CODE_SIGN_IDENTITY=- mise build
webkit_app=$(cat dist/.last-built-app)
test ! -e "$webkit_app/Contents/Frameworks/Chromium Embedded Framework.framework"
FRITZ_CODE_SIGN_IDENTITY=- BROWSER_ENGINE=chromium mise build
chromium_app=$(cat dist/.last-built-app)
test -d "$chromium_app/Contents/Frameworks/Chromium Embedded Framework.framework"
for app in "$webkit_app" "$chromium_app"; do
  plist="$app/Contents/Info.plist"
  test -f "$app/Contents/Resources/ModelCatalog_ModelCatalog.bundle/Contents/Resources/catalog-v2.sqlite"
  queries="$app/Contents/Resources/ModelCatalog_ModelCatalogUpdates.bundle/Contents/Resources"
  for resource in v1.sql native.sql chat-fields.json catalog-key.bin; do
    test -f "$queries/$resource"
  done
  test -f "$app/Contents/Resources/Licenses/swift-component-catalog.txt"
  test -f "$app/Contents/Resources/Licenses/Bonsplit.txt"
  cmp "$FRITZ_FREEFALL_SOURCE/LICENSE" "$app/Contents/Resources/Licenses/Freefall.txt"
  test -f "$app/Contents/Resources/Licenses/Epoch-AI.txt"
  test -f "$app/Contents/Resources/Licenses/Kingy-AI.txt"
  service=$(plutil -extract FritzKeychainService raw "$plist")
  [[ "$service" == dev.fritz.provider-credentials.* ]]
  test "$service" = "$(plutil -extract FritzSessionKeychainService raw "$plist")"
  codesign --verify --strict -R='identifier "dev.fritz.agent.debug"' "$app/Contents/Resources/fritz"
  if plutil -extract SUFeedURL raw "$plist" >/dev/null 2>&1; then exit 1; fi
done
test "$(plutil -extract CFBundleIdentifier raw "$webkit_app/Contents/Info.plist")" = dev.fritz.FritzDebug
test "$(plutil -extract CFBundleIdentifier raw "$chromium_app/Contents/Info.plist")" = dev.fritz.FritzCrDebug

mise ci-prepare
