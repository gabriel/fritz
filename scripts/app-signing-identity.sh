#!/bin/bash
# Local macOS apps use the same signing identity. CI can request ad hoc signing.
signing_identity="${FRITZ_CODE_SIGN_IDENTITY:-}"
debug_signing_config="${XDG_CONFIG_HOME:-$HOME/.config}/fritz/debug-signing-identity"
if [[ "${FRITZ_DISTRIBUTION:-0}" != 1 && -z "$signing_identity" && -f "$debug_signing_config" ]]; then
  signing_identity="$(<"$debug_signing_config")"
fi
signing_identity="${signing_identity:-Apple Development: Gabriel Handford (EUSN2DQKGH)}"
