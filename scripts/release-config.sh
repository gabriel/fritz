#!/bin/bash
# Shared version defaults. Distribution settings apply only to release targets.

FRITZ_VERSION="${FRITZ_VERSION:-$(awk -F '"' '/^version = / { print $2; exit }' Cargo.toml)}"
FRITZ_BUILD_NUMBER="${FRITZ_BUILD_NUMBER:-$(awk '/^[[:space:]]*CURRENT_PROJECT_VERSION:/ { print $2; exit }' app/project.yml)}"
export FRITZ_VERSION FRITZ_BUILD_NUMBER
fritz_version_pattern='^[0-9]+\.[0-9]+\.[0-9]+(-(beta|staging)\.[1-9][0-9]*)?$'

if [[ "${FRITZ_DISTRIBUTION:-0}" == 1 ]]; then
  FRITZ_RELEASE_BASE_URL="${FRITZ_RELEASE_BASE_URL:-https://fritz.rel.me}"
  FRITZ_CODE_SIGN_IDENTITY="${FRITZ_CODE_SIGN_IDENTITY:-Developer ID Application: Gabriel Handford (U2622K69A6)}"
  FRITZ_SPARKLE_FEED_URL="${FRITZ_SPARKLE_FEED_URL:-$FRITZ_RELEASE_BASE_URL/appcast.xml}"
  FRITZ_SPARKLE_PUBLIC_ED_KEY="${FRITZ_SPARKLE_PUBLIC_ED_KEY:-zPiF+/oTWNOkR4pu0JwQBE+kY2koW5DsSiP+gTeDESs=}"
  FRITZ_UPDATE_DOWNLOAD_URL_PREFIX="${FRITZ_UPDATE_DOWNLOAD_URL_PREFIX:-$FRITZ_RELEASE_BASE_URL/updates}"
  FRITZ_HOMEPAGE_URL="${FRITZ_HOMEPAGE_URL:-$FRITZ_RELEASE_BASE_URL}"
  FRITZ_NOTARY_PROFILE="${FRITZ_NOTARY_PROFILE:-REL}"
  FRITZ_SPARKLE_KEY_ACCOUNT="${FRITZ_SPARKLE_KEY_ACCOUNT:-fritz}"
  export FRITZ_RELEASE_BASE_URL FRITZ_CODE_SIGN_IDENTITY FRITZ_SPARKLE_FEED_URL
  export FRITZ_SPARKLE_PUBLIC_ED_KEY FRITZ_UPDATE_DOWNLOAD_URL_PREFIX
  export FRITZ_HOMEPAGE_URL FRITZ_NOTARY_PROFILE FRITZ_SPARKLE_KEY_ACCOUNT
  default_release_credentials="$HOME/Library/Application Support/Fritz Release"
  if [[ -z "${FRITZ_RELEASE_CREDENTIALS_DIR:-}" && -f "$default_release_credentials/enabled" ]]; then
    FRITZ_RELEASE_CREDENTIALS_DIR="$default_release_credentials"
  fi
  export FRITZ_RELEASE_CREDENTIALS_DIR
fi

fritz_release_keychain_options=()

fritz_open_release_keychain() {
  if [[ -n "${FRITZ_RELEASE_CREDENTIALS_DIR:-}" ]]; then
    if [[ "$FRITZ_RELEASE_CREDENTIALS_DIR" != /* ]]; then
      echo "error: FRITZ_RELEASE_CREDENTIALS_DIR must be an absolute path" >&2
      return 1
    fi
    swift -suppress-warnings scripts/release-keychain.swift unlock "$FRITZ_RELEASE_CREDENTIALS_DIR" || return
    fritz_release_keychain_options=(--keychain "$FRITZ_RELEASE_CREDENTIALS_DIR/signing.keychain-db")
  fi
}

fritz_sparkle() {
  local tool="$1"
  shift
  if [[ -n "${FRITZ_RELEASE_CREDENTIALS_DIR:-}" ]]; then
    security find-generic-password -a "$FRITZ_SPARKLE_KEY_ACCOUNT" -s https://sparkle-project.org \
      -w "$FRITZ_RELEASE_CREDENTIALS_DIR/signing.keychain-db" | "$tool" --ed-key-file - "$@"
  else
    "$tool" --account "$FRITZ_SPARKLE_KEY_ACCOUNT" "$@"
  fi
}
