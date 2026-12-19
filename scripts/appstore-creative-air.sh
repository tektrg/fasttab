#!/usr/bin/env bash
# iOS 27 App Store creatives (header 3840x1646 + search 3840x2560) for FastTab Reader, current UI, demo data.
# Run from oracle: `air-run script scripts/appstore-creative-air.sh`
# 1. capture.sh: fresh demo captures on the shared simulator (holds mac-sim, restores app data)
# 2. works-with.sh: browser strip card   3. creative3d.sh: the 2026-11-11 set (hero, photo, photo-vA2), headless Chrome
# Outputs are copied to ~/fasttab-media/appstore-creative/ (this checkout is thrown away after the run).
set -euo pipefail
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; T="$ROOT/marketing/appstore/tools"
SKILL="$HOME/01_Project/agent-skills/skills/product-management/app-store/appstore-media/scripts"
[ -x "$SKILL/creative3d.sh" ] || { echo "no appstore-media scripts at $SKILL" >&2; exit 1; }
(cd "$ROOT/ios" && xcodegen generate -q)   # the .xcodeproj is generated, not committed
bash "$T/capture.sh"
bash "$T/works-with.sh"
for cfg in creative3d.json creative3d-photo.json creative3d-photo-vA2.json; do bash "$SKILL/creative3d.sh" "$T" "$cfg"; done
DEST="$HOME/fasttab-media/appstore-creative"; rm -rf "$DEST"; mkdir -p "$DEST/raw"
cp "$ROOT"/marketing/appstore/creative/en/*.png "$DEST/"
cp "$T"/raw/en/*.png "$DEST/raw/"
ls -la "$DEST"
