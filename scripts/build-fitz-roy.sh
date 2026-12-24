#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")/.."
if [[ "${FRITZ_BUILD_CACHE_ACTIVE:-}" != "$PWD" ]]; then
  exec mise exec -- python3 scripts/build-cache.py "$PWD/scripts/build-fitz-roy.sh" "$@"
fi
bundle_id=dev.fritz.FitzRoy
case "${CONFIGURATION:-debug}" in
  debug)
    config=Debug
    bundle_id+=".debug.$(printf '%s' "$PWD" | shasum -a 256 | cut -c 1-8)"
    ;;
  release) config=Release ;;
  *) echo "CONFIGURATION must be debug or release" >&2; exit 1 ;;
esac
if [[ "${1:-}" == --quit ]]; then
  exec swift scripts/quit-staged-app.swift "$bundle_id" "$PWD/dist"
fi

source scripts/app-signing-identity.sh
source scripts/compiler-cache.sh
configure_compiler_cache
package_authorization=()
if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
  package_authorization=(-packageAuthorizationProvider netrc)
fi
case "${1:-}" in
  --build-tests|--test)
    # Keep the hosted test plug-in out of the staged application.
    action=build-for-testing
    if [[ "$1" == --test ]]; then
      action=test
      if [[ "${SWIFT_TEST_FLAGS:-}" == --skip-build ]]; then action=test-without-building; fi
    fi
    options=(SYMROOT="$FRITZ_DERIVED_DATA/Build/TestProducts" OBJROOT="$FRITZ_DERIVED_DATA/Build/TestIntermediates.noindex"
             CODE_SIGN_IDENTITY=- -parallel-testing-enabled NO "$action")
    if [[ "$1" == --build-tests ]]; then options=(-quiet "${options[@]}"); fi
    ;;
  ""|--open) options=(-quiet CODE_SIGNING_ALLOWED=NO build) ;;
  *) echo "Unknown option: $1" >&2; exit 1 ;;
esac
xcodebuild -project app/Fritz.xcodeproj -scheme FitzRoy \
  -configuration "$config" -derivedDataPath "$FRITZ_DERIVED_DATA" \
  -packageCachePath "$FRITZ_XCODE_CACHE" \
  ${package_authorization[@]+"${package_authorization[@]}"} \
  -destination "platform=macOS,arch=$(uname -m)" \
  -onlyUsePackageVersionsFromResolvedFile \
  FRITZ_BUILD_CACHE_ACTIVE="$PWD" CARGO_TARGET_DIR="$CARGO_TARGET_DIR" \
  FITZ_ROY_BUNDLE_ID="$bundle_id" "${xcode_cache_settings[@]}" \
  ONLY_ACTIVE_ARCH=YES "${options[@]}"
if [[ "${1:-}" == --build-tests || "${1:-}" == --test ]]; then exit 0; fi

app="$PWD/dist/Fitz Roy.app"
product="$FRITZ_DERIVED_DATA/Build/Products/$config/Fitz Roy.app"
test -x "$product/Contents/MacOS/Fitz Roy"
test ! -d "$product/Contents/PlugIns"
if [[ "${1:-}" == --open ]]; then
  swift scripts/quit-staged-app.swift "$bundle_id" "$PWD/dist"
fi
mkdir -p dist
rm -rf "$app"
ditto "$product" "$app"
licenses="$app/Contents/Resources/Licenses"
packages="$FRITZ_DERIVED_DATA/SourcePackages/checkouts"
mkdir -p "$licenses"
cp LICENSE "$licenses/Fritz-AGPL-3.0.txt"
cp Packages/Bonsplit/LICENSE "$licenses/Bonsplit.txt"
cp resources/licenses/llama.cpp-*.txt "$licenses/"
for package in textual swiftui-math swift-concurrency-extras swift-forms-ui; do
  cp "$packages/$package/LICENSE" "$licenses/$package.txt"
done
cp "$packages/textual/LICENSE-3rdparty.csv" "$licenses/"
cp "$packages/swiftui-math/Sources/SwiftUIMath/mathFonts.bundle/LICENSE" "$licenses/math-fonts.txt"

options=(--sign "$signing_identity")
if [[ "$signing_identity" != - ]]; then options+=(--options runtime); fi
codesign --force "${options[@]}" "$app"
codesign --verify --deep --strict "$app"
echo "Built $app"
if [[ "${1:-}" == --open ]]; then
  args=(-n)
  for name in FRITZ_DATA_DIR FRITZ_MODELS_DIR; do
    if [[ -n "${!name:-}" ]]; then args+=(--env "$name=${!name}"); fi
  done
  /usr/bin/open "${args[@]}" "$app"
fi
