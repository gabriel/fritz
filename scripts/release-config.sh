#!/bin/bash
# Shared version defaults. Distribution settings apply only to release targets.

FRITZ_VERSION="${FRITZ_VERSION:-$(awk -F '"' '/^version = / { print $2; exit }' Cargo.toml)}"
FRITZ_BUILD_NUMBER="${FRITZ_BUILD_NUMBER:-$(awk '/^[[:space:]]*CURRENT_PROJECT_VERSION:/ { print $2; exit }' app/project.yml)}"
export FRITZ_VERSION FRITZ_BUILD_NUMBER

if [[ "${FRITZ_DISTRIBUTION:-0}" == 1 ]]; then
  settings="$("$MACOS_RELEASE_ROOT/macos-release" distribution-env)"
  while IFS= read -r assignment; do
    # The CLI emits one literal FRITZ_NAME=value per line, never shell input.
    [[ "$assignment" == FRITZ_*=* ]] || { echo "Invalid distribution setting" >&2; return 1; }
    export "${assignment?}"
  done <<< "$settings"
fi
