# Keep Ollama's executable, runners, and acceleration libraries colocated.
ollama_version=0.40.19
ollama_sha256=c335802128e9ac33fc0599fa9da661c3d44fbe0dc0176bb6a2f4134386205942

stage_ollama() (
  set -euo pipefail
  local destination="$1"
  shift
  local cache="${FRITZ_CACHE_ROOT}/ollama"
  local archive="$cache/ollama-darwin-$ollama_version.tgz"
  mkdir -p "$cache" "$destination"
  if [[ ! -f "$archive" ]]; then
    local partial
    partial="$(mktemp "$cache/ollama-download.XXXXXX")"
    trap 'rm -f "$partial"' EXIT
    curl --fail --location --retry 2 --silent --show-error --output "$partial" \
      "https://github.com/ollama/ollama/releases/download/v$ollama_version/ollama-darwin.tgz"
    printf '%s  %s\n' "$ollama_sha256" "$partial" | shasum -a 256 -c --status
    mv -f "$partial" "$archive"
  fi
  printf '%s  %s\n' "$ollama_sha256" "$archive" | shasum -a 256 -c --status || {
    echo "error: Ollama archive checksum mismatch: $archive" >&2
    exit 1
  }
  tar -xzf "$archive" -C "$destination"
  cp resources/licenses/Ollama.txt "$destination/OLLAMA_LICENSE"
  while IFS= read -r -d '' file; do
    case "$file" in
      */ollama|*/llama-server|*/llama-quantize|*.so|*.dylib)
        codesign --force "$@" "$file" ;;
    esac
  done < <(find "$destination" -type f -print0)
)
