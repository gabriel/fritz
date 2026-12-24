#!/bin/bash
# Xcode can also run the scheme directly outside a mise task.
set -euo pipefail
cd -P "$SRCROOT/.."
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"
if [[ "${FRITZ_BUILD_CACHE_ACTIVE:-}" != "$PWD" ]]; then
  exec mise exec -- python3 scripts/build-cache.py "$PWD/scripts/build-fitz-roy-runtime.sh"
fi

profile=debug
args=(build --locked --package fitz-roy)
if [[ "$CONFIGURATION" == Release ]]; then
  profile=release
  args+=(--release)
fi
# CI keeps its Cargo cache outside ~/.cargo. Xcode's PATH can then find
# Homebrew's compiler and a libstd built for a newer Mac than this target.
rustc="$(mise exec -- rustup which rustc)"
mise exec -- env RUSTC="$rustc" "${rustc%/*}/cargo" "${args[@]}"
library="$CARGO_TARGET_DIR/$profile/libfitz_roy.a"
output="$DERIVED_FILE_DIR/libfitz_roy.a"
mkdir -p "$DERIVED_FILE_DIR"
if ! cmp -s "$library" "$output"; then
  cp "$library" "$output"
fi
