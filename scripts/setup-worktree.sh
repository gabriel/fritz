#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin ]]; then
  echo "Fritz development requires macOS and full Xcode (Swift 6.3+)." >&2
  exit 1
fi
for tool in swift xcodebuild; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "Missing $tool. Install full Xcode and select it with xcode-select." >&2
    exit 1
  fi
done
xcodebuild -version
swift --version
cargo --version
cargo fmt --version
cargo clippy --version

# Resolve committed versions into ~/Builds/Machine/Fritz (or FRITZ_BUILD_ROOT).
cargo fetch --locked
swift package --scratch-path "$FRITZ_SWIFT_BUILD" --cache-path "$FRITZ_SWIFT_CACHE" --force-resolved-versions resolve
swift package --package-path app --scratch-path "$FRITZ_APP_SWIFT_BUILD" --cache-path "$FRITZ_SWIFT_CACHE" --force-resolved-versions resolve
xcodebuild -resolvePackageDependencies \
  -project app/Fritz.xcodeproj -scheme Fritz \
  -derivedDataPath "$FRITZ_DERIVED_DATA" \
  -packageCachePath "$FRITZ_XCODE_CACHE" \
  -onlyUsePackageVersionsFromResolvedFile
echo "Fritz dependencies are ready. Run mise dev-open to build and launch."
