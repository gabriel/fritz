#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
path_hash="$(printf '%s' "$root" | shasum -a 256 | awk '{print substr($1, 1, 8)}')"
case "${BROWSER_ENGINE:-webkit}" in
  webkit) app_name=FritzDebug ;;
  chromium) app_name=FritzCrDebug ;;
  *) echo "error: BROWSER_ENGINE must be webkit or chromium" >&2; exit 1 ;;
esac
bundle_id="dev.fritz.$app_name"

debug_tool=("$MACOS_RELEASE_ROOT/macos-release" debug-app --bundle-id "$bundle_id")
data_id="$(cd "$root" && "${debug_tool[@]}" data-id)"
debug_bundle="$(cd "$root" && "${debug_tool[@]}" path)"
if [[ "${BROWSER_ENGINE:-webkit}" == chromium ]]; then
  debug_bundle="${debug_bundle%.app} Chromium.app"
fi

# The CLI assumes dist/Fritz.app, which belongs to the release build here.
# Give the pinned macos-release launcher our signed edition-specific input
# explicitly. It owns the session lock, checkout check, swap and normal quit.
fritz_debug_app() {
  /usr/bin/swift "$MACOS_RELEASE_ROOT/staged-app.swift" "$debug_bundle" "$bundle_id" \
    FRITZ FritzDataIdentifier "$data_id" "$@"
}

case "${1:-}" in
  --quit)
    # Also handle a bundle opened directly from this checkout's dist/.
    swift "$root/scripts/quit-staged-app.swift" "$bundle_id" "$root/dist"
    fritz_debug_app quit
    exit 0 ;;
  --smoke)
    fritz_debug_app smoke "$root/dist/$app_name.app" workspace.sqlite
    exit 0 ;;
esac

data_directory="$HOME/Library/Application Support/FritzDebug-$path_hash/Data"
# The app expands the tilde for the user running the bundle.
# shellcheck disable=SC2088
configuration_directory='~/Library/Application Support/FritzDebug/Data'
keychain_service=dev.fritz.provider-credentials.debug
# Keep existing checkout-only linked sessions and legacy provider imports reachable.
session_service="dev.fritz.provider-credentials.$path_hash"
if [[ "${BROWSER_ENGINE:-webkit}" == chromium ]]; then
  data_directory="${data_directory%/Data}-Chromium/Data"
  session_service+=".chromium"
fi
models_directory="$HOME/Models"

if [[ "${1:-}" == "--print" ]]; then
  printf 'app_name=%s\nbundle_id=%s\ndebug_bundle=%s\ndata_id=%s\n' \
    "$app_name" "$bundle_id" "$debug_bundle" "$data_id"
  printf 'data_directory=%s\nconfiguration_directory=%s\nkeychain_service=%s\nsession_service=%s\nmodels_directory=%s\n' \
    "$data_directory" "$configuration_directory" "$keychain_service" "$session_service" "$models_directory"
fi
