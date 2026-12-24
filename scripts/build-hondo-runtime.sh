#!/bin/bash
# Xcode can also run the scheme directly outside a mise task.
set -euo pipefail
cd -P "$SRCROOT/.."
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"
if [[ "${FRITZ_BUILD_CACHE_ACTIVE:-}" != "$PWD" ]]; then
  exec mise exec -- python3 scripts/build-cache.py "$PWD/scripts/build-hondo-runtime.sh"
fi

profile=debug
args=(build --locked --package hondo)
if [[ "$CONFIGURATION" == Release ]]; then
  profile=release
  args+=(--release)
fi
# Pin rustc even when Xcode puts Homebrew first. Let rustup supply the
# toolchain's LLVM library path to rust-objcopy during release builds.
rustc="$(mise exec -- rustup which rustc)"
toolchain="$(mise exec -- printenv RUSTUP_TOOLCHAIN)"
mise exec -- env RUSTC="$rustc" rustup run "$toolchain" cargo "${args[@]}"
library="$CARGO_TARGET_DIR/$profile/libhondo.a"
output="$DERIVED_FILE_DIR/libhondo.a"
mkdir -p "$DERIVED_FILE_DIR"
if ! cmp -s "$library" "$output"; then
  cp "$library" "$output"
fi
