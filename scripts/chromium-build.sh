#!/bin/bash
# Sourced by build-app.sh for the opt-in Chromium edition.
case "$(uname -m)" in
  arm64)
    cef_platform=macosarm64
    cef_name=rel-cef-158.0.7-macos-arm64
    cef_file="$cef_name.tar.gz"
    cef_url="https://github.com/rel-me/rel-tools/releases/download/cef-158.0.7-macos-arm64.1/$cef_file"
    cef_sha256=3edc8ff6d6139642b20b0e30a96c21d01bea5f5633fdde69bb4b7525b0250210
    ;;
  x86_64)
    cef_platform=macosx64
    cef_name="cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_macosx64_minimal"
    cef_file="$cef_name.tar.bz2"
    cef_url="https://cef-builds.spotifycdn.com/$cef_file"
    cef_sha256=38e5264c72ab4bdc7e3c0889faed8a30496344a7a76a81e2ad6557006d3e24d7
    ;;
  *) echo "error: unsupported Chromium architecture" >&2; exit 1 ;;
esac
cef_archive="$PWD/dist/$cef_file"
cef_root="$PWD/dist/$cef_name"
cef_build="$PWD/dist/chromium-$cef_platform-${cef_sha256:0:16}"

if [[ -n "${FRITZ_CEF_ROOT:-}" ]]; then
  cef_root=$(cd -P "$FRITZ_CEF_ROOT" && pwd)
  cef_framework="$cef_root/Release/Chromium Embedded Framework.framework/Chromium Embedded Framework"
  [[ -f "$cef_framework" && -f "$cef_root/include/cef_version.h" ]] || {
    echo "error: FRITZ_CEF_ROOT must contain a complete macOS CEF binary distribution" >&2
    exit 1
  }
  cef_digest=$(shasum -a 256 "$cef_framework" | cut -d' ' -f1)
  cef_build="$PWD/dist/chromium-$cef_platform-${cef_digest:0:16}"
fi

prepare_chromium() {
  if [[ -z "${FRITZ_CEF_ROOT:-}" ]]; then
    prepare_pinned_chromium
  fi
  build_chromium_bridge
}

prepare_pinned_chromium() {
  if [[ ! -f "$cef_archive" ]]; then
    echo "Downloading $cef_file"
    curl --fail --location --retry 2 --output "$cef_archive.partial" \
      "$cef_url"
    mv "$cef_archive.partial" "$cef_archive"
  fi
  if ! printf '%s  %s\n' "$cef_sha256" "$cef_archive" | shasum -a 256 -c --status; then
    echo "error: CEF archive checksum mismatch; remove $cef_archive and retry" >&2
    return 1
  fi
  if [[ ! -f "$cef_root/.verified-$cef_sha256" ]]; then
    rm -rf "$cef_root"
    tar -xf "$cef_archive" -C "$PWD/dist"
    touch "$cef_root/.verified-$cef_sha256"
  fi
}

build_chromium_bridge() {
  # CMake 4 does not select a sysroot; keep the SDK paired with Xcode.
  local cef_sdk
  cef_sdk="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
  env -u MAKEFLAGS cmake -S app/Chromium -B "$cef_build" \
    -DCMAKE_OSX_SYSROOT="$cef_sdk" -DCEF_ROOT="$cef_root" -DPROJECT_ARCH="$(uname -m)" -DCMAKE_BUILD_TYPE=Release
  env -u MAKEFLAGS cmake --build "$cef_build" --parallel "$(sysctl -n hw.ncpu)"
}

stage_chromium() {
  local bundle="$1" app_name="$2" bundle_id="$3"
  shift 3
  local sign_options=("$@")
  local frameworks="$bundle/Contents/Frameworks"
  local framework="$frameworks/Chromium Embedded Framework.framework"
  local preferences="$bundle/Contents/Resources/CEFPreferenceDefaults.json"
  if [[ -n "${FRITZ_CEF_PREFERENCES:-}" ]]; then
    cp "$FRITZ_CEF_PREFERENCES" "$preferences"
  elif [[ -f "$cef_root/CEFPreferenceDefaults.json" ]]; then
    cp "$cef_root/CEFPreferenceDefaults.json" "$preferences"
  else
    rm -f "$preferences"
  fi
  ditto "$cef_root/Release/Chromium Embedded Framework.framework" "$framework"
  cp "$cef_build/libFritzChromium.dylib" "$frameworks/"
  cp "$cef_root/LICENSE.txt" "$bundle/Contents/Resources/Licenses/CEF.txt"
  cp "$cef_root/CREDITS.html" "$bundle/Contents/Resources/Licenses/Chromium-Credits.html"
  local notice
  for notice in SOURCE-NOTICE.txt INOX-LICENSE.txt IRIDIUM-LICENSE.txt; do
    if [[ -f "$cef_root/$notice" ]]; then
      cp "$cef_root/$notice" "$bundle/Contents/Resources/Licenses/$notice"
    fi
  done
  local library
  for library in "$framework"/Libraries/*.dylib; do
    codesign --force "${sign_options[@]}" "$library"
  done
  codesign --force "${sign_options[@]}" "$framework"
  codesign --force "${sign_options[@]}" "$frameworks/libFritzChromium.dylib"

  # CEF selects helpers by the main executable name and process suffix.
  local suffix name helper identifier
  local entitlements
  for suffix in '' ' (Alerts)' ' (GPU)' ' (Plugin)' ' (Renderer)'; do
    name="$app_name Helper$suffix"
    helper="$frameworks/$name.app"
    identifier="$bundle_id.helper"
    entitlements=()
    case "$suffix" in
      ' (Alerts)') identifier+=.alerts ;;
      ' (GPU)')
        identifier+=.gpu
        entitlements=(--entitlements app/Chromium/JIT.entitlements)
        ;;
      ' (Plugin)') identifier+=.plugin ;;
      ' (Renderer)')
        identifier+=.renderer
        entitlements=(--entitlements app/Chromium/JIT.entitlements)
        ;;
    esac
    mkdir -p "$helper/Contents/MacOS"
    cp "$cef_build/FritzChromiumHelper" "$helper/Contents/MacOS/$name"
    local plist="$helper/Contents/Info.plist"
    plutil -create xml1 "$plist"
    plutil -insert CFBundleExecutable -string "$name" "$plist"
    plutil -insert CFBundleName -string "$name" "$plist"
    plutil -insert CFBundleIdentifier -string "$identifier" "$plist"
    plutil -insert CFBundlePackageType -string APPL "$plist"
    plutil -insert CFBundleVersion -string "$FRITZ_BUILD_NUMBER" "$plist"
    plutil -insert CFBundleShortVersionString -string "$FRITZ_VERSION" "$plist"
    plutil -insert LSUIElement -bool YES "$plist"
    codesign --force "${sign_options[@]}" ${entitlements[@]+"${entitlements[@]}"} "$helper"
  done
}
