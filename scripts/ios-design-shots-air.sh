#!/usr/bin/env bash
# Before/after screenshots of the design-system move (plan: memory/Projects/fasttab-ios-design-system).
#   From oracle:  air-run script scripts/ios-design-shots-air.sh read reader more > shots.txt
#   then:         scripts/ios-design-shots-decode.sh shots.txt <out dir>
# One Debug build; each screen is shot with the 1.0.0 look (-IndieLookOff YES = "before") and the shared
# look ("after"), in light and dark. Screens = AppStoreDemo.Screen names, plus `onboarding` (first run).
# SIZES="large accessibility-extra-large" adds Dynamic Type sizes (default: large only).
# Backs up + restores the app's simulator data, appearance and text size; holds the simulator via mac-sim.
# The air-gate checkout is thrown away, so PNGs go to stdout as base64 between "==SHOT <name>==" / "==END==".
set -euo pipefail
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
[ $# -gt 0 ] || { echo "usage: $0 <screen>..." >&2; exit 2; }
export SCREENS="$*" SIZES="${SIZES:-large}" WAIT="${WAIT:-8}"
export MAC_SIM_OWNER="${MAC_SIM_OWNER:-claude-design-shots-$$}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DD="$ROOT/ios/build/DesignShotDD" OUT="$ROOT/ios/build/design-shots"
trap 'rm -rf "$DD" "$OUT"' EXIT
cd "$ROOT/ios" && xcodegen generate -q
xcodebuild -project FastTabMobile.xcodeproj -scheme FastTabMobile -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DD" build -quiet 2>&1 | grep -E "error:" >&2 || true
export APP="$DD/Build/Products/Debug-iphonesimulator/FastTabMobile.app"
[ -d "$APP" ] || { echo "build failed: $APP missing" >&2; exit 1; }
mkdir -p "$OUT"
mac-sim run --label "fasttab: design before/after shots" -- bash -c '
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
  first=1
  for SCREEN in $SCREENS; do
    for SIZE in $SIZES; do
      xcrun simctl ui "$SIM_UDID" content_size $SIZE
      for MODE in light dark; do
        xcrun simctl ui "$SIM_UDID" appearance $MODE
        for LOOK in before after; do
          OFF=NO; [ $LOOK = before ] && OFF=YES
          xcrun simctl terminate "$SIM_UDID" $BID 2>/dev/null || true
          if [ $SCREEN = onboarding ]; then
            xcrun simctl launch "$SIM_UDID" $BID -IndieLookOff $OFF -onboarding.v1.completed NO \
              -FastTabAppMode mac -AppleLanguages "(en)" -AppleLocale en_US >/dev/null
          else
            xcrun simctl launch "$SIM_UDID" $BID -IndieLookOff $OFF -FastTabAppStoreDemo YES -FastTabDemoScreen $SCREEN \
              -FastTabAppMode mac -FastTabStatsDemo YES -onboarding.v1.completed YES -AppleLanguages "(en)" -AppleLocale en_US >/dev/null
          fi
          if [ $first = 1 ]; then sleep 14; first=0; else sleep $WAIT; fi
          xcrun simctl io "$SIM_UDID" screenshot "$OUT/$SCREEN-$SIZE-$MODE-$LOOK.png" >/dev/null 2>&1
        done
      done
    done
  done
'
for f in "$OUT"/*.png; do
  sips -Z 1200 "$f" >/dev/null 2>&1 || true
  echo "==SHOT $(basename "$f" .png)=="; base64 < "$f"; echo "==END=="
done
