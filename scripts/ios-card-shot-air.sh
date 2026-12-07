#!/usr/bin/env bash
# Screenshot the Read tab (demo library, Debug) on the Air's shared simulator, for card design review.
#   From oracle:  air-run script scripts/ios-card-shot-air.sh [screen] > shots.txt
#   screen = an AppStoreDemo.Screen (default `read`; `reader` = the open article).
#   Optional 2nd arg = a git ref: build the app sources (ios/FastTabMobile) from that ref instead,
#   for BEFORE shots. Only touches the air-gate throwaway checkout.
# Shots: light, dark, dark + accessibility text size. The air-gate checkout is thrown away, so each PNG
# is printed to stdout as base64 between "==SHOT <name>==" / "==END==" lines; decode them on the caller.
# Backs up + restores the app's simulator data, appearance and text size (same pattern as
# marketing/appstore/tools/capture.sh). Holds the simulator via mac-sim.
set -euo pipefail
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
export SCREEN="${1:-read}"
export MAC_SIM_OWNER="${MAC_SIM_OWNER:-claude-card-shot-$$}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DD="$ROOT/ios/build/CardShotDD" OUT="$ROOT/ios/build/card-shots"
trap 'rm -rf "$DD" "$OUT"' EXIT
if [ -n "${2:-}" ]; then git -C "$ROOT" fetch -q origin 2>/dev/null || true; git -C "$ROOT" checkout -q "$2" -- ios/FastTabMobile
  git -C "$ROOT" diff --name-only --diff-filter=A "$2" HEAD -- ios/FastTabMobile | (cd "$ROOT" && xargs rm -f); fi
cd "$ROOT/ios" && xcodegen generate -q
xcodebuild -project FastTabMobile.xcodeproj -scheme FastTabMobile -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DD" build -quiet 2>&1 | grep -E "error:" >&2 || true
export APP="$DD/Build/Products/Debug-iphonesimulator/FastTabMobile.app"
[ -d "$APP" ] || { echo "build failed: $APP missing" >&2; exit 1; }
mkdir -p "$OUT"
mac-sim run --label "fasttab: $SCREEN shots" -- bash -c '
  set -e
  BID=app.theindie.FastTabMobile; BK=$(mktemp -d)
  DATA=$(xcrun simctl get_app_container "$SIM_UDID" $BID data 2>/dev/null || true)
  GROUP=$(xcrun simctl get_app_container "$SIM_UDID" $BID group.app.theindie.FastTab 2>/dev/null || true)
  [ -n "$DATA" ] && cp -R "$DATA" "$BK/data"; [ -n "$GROUP" ] && cp -R "$GROUP" "$BK/group"
  OLD_LOOK=$(xcrun simctl ui "$SIM_UDID" appearance 2>/dev/null || echo light)
  OLD_SIZE=$(xcrun simctl ui "$SIM_UDID" content_size 2>/dev/null || echo large)
  restore() {
    xcrun simctl terminate "$SIM_UDID" $BID 2>/dev/null || true
    xcrun simctl status_bar "$SIM_UDID" clear || true
    xcrun simctl ui "$SIM_UDID" appearance "$OLD_LOOK" || true
    xcrun simctl ui "$SIM_UDID" content_size "$OLD_SIZE" || true
    if [ -d "$BK/data" ]; then D=$(xcrun simctl get_app_container "$SIM_UDID" $BID data); rsync -a --delete "$BK/data/" "$D/"; fi
    if [ -d "$BK/group" ]; then G=$(xcrun simctl get_app_container "$SIM_UDID" $BID group.app.theindie.FastTab); rsync -a --delete "$BK/group/" "$G/"; fi
    if [ -z "$DATA" ]; then xcrun simctl uninstall "$SIM_UDID" $BID || true; fi
    rm -rf "$BK"
  }
  trap restore EXIT
  xcrun simctl uninstall "$SIM_UDID" $BID 2>/dev/null || true
  xcrun simctl install "$SIM_UDID" "$APP"
  xcrun simctl status_bar "$SIM_UDID" override --time 9:41 --batteryState charged --batteryLevel 100
  for S in light:large dark:large dark:accessibility-extra-large; do
    LOOK=${S%%:*}; SIZE=${S#*:}
    xcrun simctl ui "$SIM_UDID" appearance $LOOK; xcrun simctl ui "$SIM_UDID" content_size $SIZE
    xcrun simctl terminate "$SIM_UDID" $BID 2>/dev/null || true
    xcrun simctl launch "$SIM_UDID" $BID -FastTabAppStoreDemo YES -FastTabDemoScreen $SCREEN \
      -FastTabAppMode mac -onboarding.v1.completed YES -AppleLanguages "(en)" -AppleLocale en_US >/dev/null
    sleep 14  # first launch after install shows the launch screen for a while
    xcrun simctl io "$SIM_UDID" screenshot "$OUT/$LOOK-$SIZE.png" >/dev/null 2>&1
  done
'
for f in "$OUT"/*.png; do
  sips -Z 1400 "$f" >/dev/null 2>&1 || true
  echo "==SHOT $(basename "$f" .png)=="; base64 < "$f"; echo "==END=="
done
