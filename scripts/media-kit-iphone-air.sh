#!/usr/bin/env bash
# Media kit (marketing/media-kit): the iPhone "control your Mac tabs" screen, demo library only.
# Run from oracle: `air-run script scripts/media-kit-iphone-air.sh` → ~/fasttab-media/raw/iphone.png
# Holds the shared simulator (mac-sim) and restores the app's data afterwards (same as
# marketing/appstore/tools/capture.sh, one screen).
set -euo pipefail
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; DD="$ROOT/ios/build/MediaKitDD"
cd "$ROOT/ios"
lockf -k /tmp/fasttab-ios-xcodebuild.lock xcodebuild -project FastTabMobile.xcodeproj -scheme FastTabMobile \
  -configuration Debug -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DD" build -quiet 2>&1 | grep -E "error:" || true
export APP="$DD/Build/Products/Debug-iphonesimulator/FastTabMobile.app" OUT="$HOME/fasttab-media/raw"
[ -d "$APP" ] || { echo "build failed: $APP missing" >&2; exit 1; }
mkdir -p "$OUT"
mac-sim run --label "command-bar-macos: Mac media kit iPhone shot" -- bash -c '
  set -e
  BID=app.theindie.FastTabMobile; BK=$(mktemp -d)
  DATA=$(xcrun simctl get_app_container "$SIM_UDID" $BID data 2>/dev/null || true)
  GROUP=$(xcrun simctl get_app_container "$SIM_UDID" $BID group.app.theindie.FastTab 2>/dev/null || true)
  [ -n "$DATA" ] && cp -R "$DATA" "$BK/data"; [ -n "$GROUP" ] && cp -R "$GROUP" "$BK/group"
  restore() {
    xcrun simctl terminate "$SIM_UDID" $BID 2>/dev/null || true
    xcrun simctl status_bar "$SIM_UDID" clear || true
    if [ -d "$BK/data" ]; then D=$(xcrun simctl get_app_container "$SIM_UDID" $BID data); rsync -a --delete "$BK/data/" "$D/"; fi
    if [ -d "$BK/group" ]; then G=$(xcrun simctl get_app_container "$SIM_UDID" $BID group.app.theindie.FastTab); rsync -a --delete "$BK/group/" "$G/"; fi
    if [ -z "$DATA" ]; then xcrun simctl uninstall "$SIM_UDID" $BID || true; fi
    rm -rf "$BK"; echo "restored simulator app data"
  }
  trap restore EXIT
  xcrun simctl uninstall "$SIM_UDID" $BID 2>/dev/null || true
  xcrun simctl install "$SIM_UDID" "$APP"
  xcrun simctl status_bar "$SIM_UDID" override --time 9:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
  xcrun simctl ui "$SIM_UDID" appearance light
  xcrun simctl launch "$SIM_UDID" $BID -FastTabAppStoreDemo YES -FastTabDemoScreen tabs \
    -FastTabAppMode mac -onboarding.v1.completed YES -AppleLanguages "(en)" -AppleLocale en_US >/dev/null
  sleep 8
  xcrun simctl io "$SIM_UDID" screenshot "$OUT/iphone.png" >/dev/null 2>&1
  echo "shot iphone"
'
rm -rf "$DD"
