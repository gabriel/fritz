#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
branch="$(git -C "$root" symbolic-ref --short -q HEAD 2>/dev/null || true)"
path_hash="$(printf '%s' "$root" | shasum -a 256 | awk '{print substr($1, 1, 8)}')"
case "${BROWSER_ENGINE:-webkit}" in
  webkit) debug_name=FritzDebug ;;
  chromium) debug_name=FritzCrDebug ;;
  *) echo "error: BROWSER_ENGINE must be webkit or chromium" >&2; exit 1 ;;
esac
app_name="$debug_name"
git_directory="$(git -C "$root" rev-parse --absolute-git-dir)"
common_directory="$(git -C "$root" rev-parse --path-format=absolute --git-common-dir)"
if [[ -z "$branch" || ( "$git_directory" != "$common_directory" && "$branch" != main ) ]]; then
  app_name="$debug_name$path_hash"
fi
if [[ -n "$branch" && "$branch" != main && ( "$debug_name" == FritzDebug || "$git_directory" != "$common_directory" ) ]]; then
  if command -v gh >/dev/null 2>&1; then
    pr_number="$(cd "$root" && GH_PROMPT_DISABLED=1 gh pr view --json number --jq .number 2>/dev/null || true)"
    if [[ "$pr_number" =~ ^[1-9][0-9]*$ ]]; then
      app_name="$debug_name$pr_number"
    fi
  fi
fi
bundle_id="dev.fritz.FrizDebug.$path_hash"
if [[ "${BROWSER_ENGINE:-webkit}" == webkit ]]; then bundle_id=dev.fritz.FritzDebug; fi
data_directory="$HOME/Library/Application Support/FritzDebug-$path_hash/Data"
keychain_service="dev.fritz.provider-credentials.$path_hash"
models_directory="$HOME/Models"

if [[ "${1:-}" == "--print" ]]; then
  printf 'app_name=%s\nbundle_id=%s\ndata_directory=%s\nkeychain_service=%s\nmodels_directory=%s\n' \
    "$app_name" "$bundle_id" "$data_directory" "$keychain_service" "$models_directory"
fi
