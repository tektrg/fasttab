#!/usr/bin/env bash
# Media kit (marketing/media-kit): build this checkout's Fast Tab for Mac into a demo bundle on
# the Air, ad-hoc signed (demo mode never touches iCloud or the keychain).
# Run from oracle: `air-run script scripts/media-kit-build-app-air.sh` → ~/fasttab-media/FastTab.app
# The bundle shell (Info.plist, icon, Sparkle) comes from the installed /Applications/FastTab.app.
set -euo pipefail
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT"
TEMPLATE="${TEMPLATE_APP:-/Applications/FastTab.app}"; DEST="$HOME/fasttab-media/FastTab.app"
[ -d "$TEMPLATE" ] || { echo "no template bundle at $TEMPLATE" >&2; exit 1; }
swift build -c release --product FastTab
BIN="$(swift build -c release --show-bin-path)"
mkdir -p "$(dirname "$DEST")"; rm -rf "$DEST"; cp -R "$TEMPLATE" "$DEST"
cp "$BIN/FastTab" "$DEST/Contents/MacOS/FastTab"
scripts/install-resource-bundles.sh "$BIN" "$DEST"
# The template may predate Sparkle: embed it from the build and add the rpath, or dyld aborts at launch.
if [ ! -d "$DEST/Contents/Frameworks/Sparkle.framework" ]; then
  SP="$(find .build/artifacts -path '*macos*/Sparkle.framework' -maxdepth 6 -type d | head -1)"
  [ -z "$SP" ] && SP="$BIN/Sparkle.framework"
  mkdir -p "$DEST/Contents/Frameworks"; cp -R "$SP" "$DEST/Contents/Frameworks/"
fi
otool -l "$DEST/Contents/MacOS/FastTab" | grep -q "@executable_path/../Frameworks" \
  || install_name_tool -add_rpath "@executable_path/../Frameworks" "$DEST/Contents/MacOS/FastTab"
rm -f "$DEST/Contents/embedded.provisionprofile"
codesign --force --deep -s - "$DEST"
git rev-parse --short HEAD > "$DEST.commit"
echo "built $DEST from $(cat "$DEST.commit")"
