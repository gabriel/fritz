#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export FRITZ_DISTRIBUTION=1
source scripts/release-config.sh
output=dist/updates
case "${1:-webkit}" in
  webkit)
    name=Fritz
    filename=Fritz
    suffix=
    source_record=dist/release-source.json
    ;;
  beta)
    # Sparkle scans every DMG in its input directory. Keep the independent
    # app out of that directory so it cannot replace the in-place updater.
    output=dist/standalone
    name="Fritz Beta"
    filename=Fritz-Beta
    suffix=
    source_record=dist/beta-release-source.json
    ;;
  chromium)
    name="Fritz Chromium"
    filename=Fritz-Chromium
    suffix="-$(uname -m)"
    source_record=dist/chromium-release-source.json
    ;;
  *) echo "error: expected webkit, beta or chromium" >&2; exit 64 ;;
esac
app="dist/$name.app"
test -d "$app" || { echo "error: build the Release app first" >&2; exit 1; }
identity="$(codesign -dvvv "$app" 2>&1 | sed -n 's/^Authority=//p' | head -1)"
if [[ "$identity" != "Developer ID Application:"* ]]; then
  echo "error: Distribution needs a Developer ID signed Release app" >&2
  exit 1
fi
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
build="$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")"
if [[ ! "$version" =~ $fritz_version_pattern || ! "$build" =~ ^[1-9][0-9]*$ ]]; then
  echo "error: set FRITZ_VERSION and a monotonic FRITZ_BUILD_NUMBER" >&2
  exit 1
fi
mkdir -p "$output"
archive="$output/$filename-$version$suffix.dmg"
if [[ -e "$archive" ]]; then
  echo "error: update archive already exists at $archive" >&2
  exit 1
fi
python3 - "$source_record" "$version" "$build" <<'PYSOURCE'
import json
import sys
from pathlib import Path
source = json.loads(Path(sys.argv[1]).read_text())
if (source['version'], source['build']) != tuple(sys.argv[2:]):
    raise SystemExit('Release source metadata differs from the staged app; rebuild for distribution.')
PYSOURCE
# Keep release-only Python tools in the build cache, with locked wheel hashes.
python_version="$(python3 -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")')"
tools="${FRITZ_BUILD_ROOT:-${BUILDS_ROOT:-$HOME/Builds}/Machine/Fritz}/release-tools/dmg-python-$python_version"
requirements="$PWD/scripts/dmg-requirements.txt"
if [[ ! -x "$tools/bin/python3" ]]; then
  python3 -m venv "$tools"
fi
if ! cmp -s "$requirements" "$tools/.requirements"; then
  "$tools/bin/python3" -m pip install --disable-pip-version-check --index-url https://pypi.org/simple \
    --require-hashes --only-binary=:all: -r "$requirements"
  cp "$requirements" "$tools/.requirements"
fi
work="$(mktemp -d "$PWD/$output/.dmg.XXXXXX")"
trap 'rm -rf "$work"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
"$tools/bin/python3" - "$work/installer.dmg" "$name" "$app" <<'PYBUILD'
import signal
import sys
import dmgbuild

signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
dmgbuild.build_dmg(sys.argv[1], sys.argv[2], settings_file='scripts/dmg-settings.py',
                   defines={'app': sys.argv[3]}, detach_retries=3)
PYBUILD
hdiutil verify "$work/installer.dmg" >/dev/null
fritz_open_release_keychain
codesign --force --sign "$identity" --timestamp \
  ${fritz_release_keychain_options[@]+"${fritz_release_keychain_options[@]}"} "$work/installer.dmg"
codesign --verify --strict "$work/installer.dmg"
cp "$source_record" "${archive%.dmg}.source.json"
mv "$work/installer.dmg" "$archive"
echo "Created $archive"
