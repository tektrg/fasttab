#!/usr/bin/env bash
# Fails unless every FastTab iCloud environment declaration (iPhone + Mac) is Production; the list is
# .cloudkit-env.json. Thin wrapper over IndieLibKit's shared guard (portfolio rule: devices on Production).
# Usage: scripts/check-cloudkit-env.sh [repo root]   (python3 only; runs on macOS and Linux)
set -euo pipefail
root="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
lib="${INDIELIBKIT_DIR:-$here/../IndieLibKit}"
[[ -x "$lib/scripts/check-cloudkit-env.sh" ]] || { echo "check-cloudkit-env: FAIL, no IndieLibKit at $lib" >&2; exit 1; }
exec "$lib/scripts/check-cloudkit-env.sh" "$root"
