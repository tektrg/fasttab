#!/usr/bin/env bash
# Hero-video readiness probe for the iPhone demo build (owner 2026-12-18).
# Run from oracle: `air-run script scripts/hero-demo-probe-air.sh [Debug|Release] [screen]`
# Builds the simulator app, launches it in demo mode (-FastTabAppStoreDemo YES) on the shared
# simulator (mac-sim), then reports: main-thread stalls from the app's hang log
# (HangWatchdog, >250 ms), and how many accessibility elements idb sees (0/1 = broken).
# Restores the app's simulator data afterwards. Exit 1 if launch stalls >1 s or the tree is empty.
set -euo pipefail
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
CONFIG="${1:-Release}"; SCREEN="${2:-read}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; DD="$ROOT/ios/build/HeroProbeDD"
cd "$ROOT/ios"
command -v xcodegen >/dev/null && xcodegen generate --quiet || true
lockf -k /tmp/fasttab-ios-xcodebuild.lock xcodebuild -project FastTabMobile.xcodeproj -scheme FastTabMobile \
  -configuration "$CONFIG" -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DD" \
  build -quiet 2>&1 | grep -E "error:" || true
export APP="$DD/Build/Products/$CONFIG-iphonesimulator/FastTabMobile.app" SCREEN
[ -d "$APP" ] || { echo "build failed: $APP missing" >&2; exit 1; }
set +e
mac-sim run --label "command-bar-macos: hero demo probe ($CONFIG)" -- bash -c '
  set -e
  BID=app.theindie.FastTabMobile; BK=$(mktemp -d)
  DATA=$(xcrun simctl get_app_container "$SIM_UDID" $BID data 2>/dev/null || true)
  GROUP=$(xcrun simctl get_app_container "$SIM_UDID" $BID group.app.theindie.FastTab 2>/dev/null || true)
  [ -n "$DATA" ] && cp -R "$DATA" "$BK/data"; [ -n "$GROUP" ] && cp -R "$GROUP" "$BK/group"
  restore() {
    xcrun simctl terminate "$SIM_UDID" $BID 2>/dev/null || true
    if [ -d "$BK/data" ]; then D=$(xcrun simctl get_app_container "$SIM_UDID" $BID data); rsync -a --delete "$BK/data/" "$D/"; fi
    if [ -d "$BK/group" ]; then G=$(xcrun simctl get_app_container "$SIM_UDID" $BID group.app.theindie.FastTab); rsync -a --delete "$BK/group/" "$G/"; fi
    if [ -z "$DATA" ]; then xcrun simctl uninstall "$SIM_UDID" $BID || true; fi
    rm -rf "$BK"; echo "restored simulator app data"
  }
  trap restore EXIT
  xcrun simctl uninstall "$SIM_UDID" $BID 2>/dev/null || true
  xcrun simctl install "$SIM_UDID" "$APP"
  echo "PROBE air load: $(sysctl -n vm.loadavg) cpus=$(sysctl -n hw.ncpu) booted_sims=$(xcrun simctl list devices booted | grep -c Booted)"
  echo "PROBE air top cpu:"; ps -Aro pcpu,comm | head -6 | sed "s/^/   /"
  # No-idb launch first (first launch after install, no automation attached): screenshot at 10 s.
  if [ "$SCREEN" = nodemo ]; then DEMO=NO; else DEMO=YES; fi
  xcrun simctl launch "$SIM_UDID" $BID -FastTabAppStoreDemo $DEMO -FastTabDemoScreen "$SCREEN" \
    -FastTabAppMode mac -FastTabStatsDemo YES -onboarding.v1.completed YES -AppleLanguages "(en)" -AppleLocale en_US >/dev/null
  for t in 10 25; do sleep $([ $t = 10 ] && echo 10 || echo 15)
    xcrun simctl io "$SIM_UDID" screenshot /tmp/hero-noidb-$t.png >/dev/null 2>&1
    echo "PROBE no-idb t=${t}s screenshot bytes=$(stat -f %z /tmp/hero-noidb-$t.png) colors=$(python3 -c "
import zlib,struct,sys
d=open(sys.argv[1],\"rb\").read(); i=8; w=h=0; idat=b\"\"
while i<len(d):
    n=struct.unpack(\">I\",d[i:i+4])[0]; t=d[i+4:i+8]; c=d[i+8:i+8+n]
    if t==b\"IHDR\": w,h,bd,ct=struct.unpack(\">IIBB\",c[:10])
    if t==b\"IDAT\": idat+=c
    i+=12+n
raw=zlib.decompress(idat); bpp=4 if ct==6 else 3; row=w*bpp+1
mid=raw[row*(h//2):row*(h//2)+row]; print(len(set(mid[1+k*bpp:1+k*bpp+3] for k in range(w))))
" /tmp/hero-noidb-$t.png 2>/dev/null || echo ?) (colors on middle row; 1 = blank)"
  done
  DN=$(xcrun simctl get_app_container "$SIM_UDID" $BID data)
  echo "PROBE no-idb hangs:"; cat "$DN/Library/Logs/hangs.log" 2>/dev/null | cut -c1-300 || echo "   none"
  : > "$DN/Library/Logs/hangs.log" 2>/dev/null || true
  xcrun simctl terminate "$SIM_UDID" $BID 2>/dev/null || true; sleep 2
  T0=$(date +%s)
  xcrun simctl launch --stdout=/tmp/hero-probe-out.txt --stderr=/tmp/hero-probe-out.txt "$SIM_UDID" $BID -FastTabAppStoreDemo $DEMO -FastTabDemoScreen "$SCREEN" \
    -FastTabAppMode mac -FastTabStatsDemo YES -onboarding.v1.completed YES -AppleLanguages "(en)" -AppleLocale en_US >/dev/null
  FAIL=0
  # Where the main thread is during the first seconds (who calls the Apple Intelligence check).
  sleep 3; PID=$(pgrep -f "FastTabMobile.app/FastTabMobile" | head -1 || true)
  if [ -n "$PID" ]; then sample "$PID" 5 -file /tmp/hero-probe-sample.txt >/dev/null 2>&1 || true
    echo "PROBE sample: main-thread frames around the intelligence check (caller chain):"
    grep -c "IntelligentAssistant" /tmp/hero-probe-sample.txt | sed "s/^/  intelligence frames: /" || true
    echo "  app/library frames on the way to the load (count  frame):"
    grep -E "\(in (FastTabMobile|FastTabMobile.debug.dylib|IndieLibKit|SwiftUI|SwiftUICore|UIKitCore|WebKit|GenerativeModels|FoundationModels|libdyld.dylib)\)" /tmp/hero-probe-sample.txt \
      | grep -E "dlopen|FastTab|Indie|GenerativeModels|FoundationModels|WKWebView|Intelligen|AppDelegate|App\.|View\.body|init" \
      | sed -E "s/^[ +!:|]*//" | awk "\$1>=100" | sort -rn | uniq | cut -c1-200 | head -30 || true
    echo "  busiest frames (top of stack):"
    awk "/Sort by top of stack/{f=1} f" /tmp/hero-probe-sample.txt | sed -n 2,25p | cut -c1-170 || true
  fi
  # First moment idb sees more than the bare Application element.
  if command -v idb >/dev/null; then
    sleep 40  # first launch after install: let library loading and launch stalls finish
    for i in $(seq 1 30); do
      N=$(idb ui describe-all --udid "$SIM_UDID" 2>/dev/null | python3 -c "import json,sys; print(len(json.load(sys.stdin)))" 2>/dev/null || echo 0)
      [ "$N" -gt 1 ] && break; sleep 1
    done
    echo "PROBE ax_elements=$N after $(( $(date +%s) - T0 )) s"
    idb ui describe-all --udid "$SIM_UDID" 2>/dev/null | python3 -c "import json,sys; [print(\"  \",e.get(\"type\"),repr(e.get(\"AXLabel\"))) for e in json.load(sys.stdin)[:25]]" || true
    echo "PROBE describe-point center:"; idb ui describe-point --udid "$SIM_UDID" 200 400 2>&1 | cut -c1-300 || true
    APPN=$(idb ui describe-all --udid "$SIM_UDID" 2>/dev/null | python3 -c "import json,sys; print(sum(1 for e in json.load(sys.stdin) if e.get(\"type\") in (\"Button\",\"StaticText\") and (e.get(\"frame\",{}).get(\"y\",0) > 60)))" 2>/dev/null || echo 0)
    APID=$(pgrep -f "FastTabMobile.app/FastTabMobile" | head -1 || true)
    HITS=0; for y in 150 300 450 600 780; do P=$(idb ui describe-point --udid "$SIM_UDID" 200 $y 2>/dev/null | python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get(\"pid\"), d.get(\"role\"), repr(d.get(\"AXLabel\")))" 2>/dev/null || echo none); echo "  point y=$y: $P"; case "$P" in "$APID "*) HITS=$((HITS+1));; esac; done
    echo "PROBE app_pid=$APID points_owned_by_app=$HITS app_content_elements(any)=$APPN"
    [ "$APPN" -gt 0 ] || FAIL=1
    OTHER=$(xcrun simctl listapps "$SIM_UDID" 2>/dev/null | plutil -convert json -o - - 2>/dev/null | python3 -c "import json,sys; d=json.load(sys.stdin); print(next((k for k,v in d.items() if v.get(\"ApplicationType\")==\"User\" and \"FastTab\" not in k and \"UITests\" not in k), \"\"))" 2>/dev/null || true)
    if [ -n "$OTHER" ]; then xcrun simctl launch "$SIM_UDID" "$OTHER" >/dev/null 2>&1; sleep 6
      echo "PROBE other_user_app=$OTHER elements=$(idb ui describe-all --udid "$SIM_UDID" 2>/dev/null | python3 -c "import json,sys; print(len(json.load(sys.stdin)))" 2>/dev/null)"
      xcrun simctl terminate "$SIM_UDID" "$OTHER" 2>/dev/null || true; fi
    xcrun simctl launch "$SIM_UDID" com.apple.Preferences >/dev/null 2>&1; sleep 3
    echo "PROBE settings_elements=$(idb ui describe-all --udid "$SIM_UDID" 2>/dev/null | python3 -c "import json,sys; print(len(json.load(sys.stdin)))" 2>/dev/null)"
    xcrun simctl terminate "$SIM_UDID" com.apple.Preferences 2>/dev/null || true
  else
    echo "PROBE idb not installed"; sleep 15
  fi
  sleep 5
  if pgrep -f "FastTabMobile.app/FastTabMobile" >/dev/null; then echo "PROBE app alive"; else echo "PROBE app NOT running"; FAIL=1; fi
  echo "PROBE app stdout/stderr tail:"; tail -15 /tmp/hero-probe-out.txt 2>/dev/null | cut -c1-200
  CR=$(ls -t ~/Library/Logs/DiagnosticReports/FastTabMobile* 2>/dev/null | head -1)
  if [ -n "$CR" ] && [ "$(find "$CR" -mmin -10 2>/dev/null)" ]; then echo "PROBE crash report $CR:"; grep -m1 -A3 "\"exception\"\|Exception Type" "$CR" | cut -c1-300; grep -m1 -A25 "Triggered by Thread\|\"faultingThread\"" "$CR" | cut -c1-200; fi
  D=$(xcrun simctl get_app_container "$SIM_UDID" $BID data)
  if [ -s "$D/Library/Logs/hangs.log" ]; then echo "PROBE hangs:"; tail -20 "$D/Library/Logs/hangs.log"
    echo "PROBE max_stall_ms=$(grep -o "stall=[0-9]*" "$D/Library/Logs/hangs.log" | cut -d= -f2 | sort -n | tail -1)"
  else echo "PROBE no hangs logged (no main-thread stall >250 ms)"; fi
  # Warm launch: second start, same install (what a returning user and a second take see).
  : > "$D/Library/Logs/hangs.log" 2>/dev/null || true
  xcrun simctl terminate "$SIM_UDID" $BID 2>/dev/null || true; sleep 2
  T1=$(date +%s); xcrun simctl launch "$SIM_UDID" $BID -FastTabAppStoreDemo $DEMO -FastTabDemoScreen "$SCREEN" \
    -FastTabAppMode mac -FastTabStatsDemo YES -onboarding.v1.completed YES -AppleLanguages "(en)" -AppleLocale en_US \
    -IndieHangLog.sampleStacks YES -IndieHangLog.thresholdMs 100 >/dev/null
  W=0; for i in $(seq 1 30); do
    P=$(idb ui describe-point --udid "$SIM_UDID" 200 300 2>/dev/null | python3 -c "import json,sys; print(json.load(sys.stdin).get(\"role\"))" 2>/dev/null || echo none)
    [ "$P" != none ] && W=$(( $(date +%s) - T1 )) && break; sleep 1; done
  echo "PROBE warm: first app element under (200,300) after ${W}s (0 = never in 30 s)"
  sleep 5
  if [ -s "$D/Library/Logs/hangs.log" ]; then echo "PROBE warm hangs (stacks):"; sed -E "s/ \|\| /\n    || /g" "$D/Library/Logs/hangs.log" | cut -c1-900 | head -80; else echo "PROBE warm: no stall >250 ms"; fi
  # Pool stalls are allowed only after the first screen has settled (>= 1 s after "scene active").
  EARLY=$(grep "ReaderWebViewPool" "$D/Library/Logs/hangs.log" 2>/dev/null | grep -oE "[-+][0-9.]+s scene active" | awk "{v=\$1+0; if (v > -1.0) n++} END {print n+0}")
  POOL=$(grep "ReaderWebViewPool" "$D/Library/Logs/hangs.log" 2>/dev/null | grep -oE "stall=[0-9]+ms" | tr "\n" " ")
  if [ "$EARLY" -gt 0 ]; then echo "PROBE pool_stall FAIL: web view stall during launch (${POOL})"; FAIL=1
  else echo "PROBE pool_stall PASS: none during launch; later pool stalls: ${POOL:-none}"; fi
  xcrun simctl io "$SIM_UDID" screenshot /tmp/hero-probe.png >/dev/null 2>&1 && echo "PROBE screenshot /tmp/hero-probe.png"
  exit $FAIL
'
RC=$?
rm -rf "$DD"
exit $RC
