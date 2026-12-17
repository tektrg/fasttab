#!/usr/bin/env bash
# Runs ON the Air, in a GUI herdr pane (screen capture needs the logged-in screen).
#   shoot-air.sh <FastTab.app> <raw dir> [recording switcher reader]
# Stages made-up pages in a throwaway Chrome profile and in Safari, hides every other app
# (terminal included) and records/shoots only the browser area or the app's own window.
# The app runs in demo mode (MacDemoMode): no real tabs, accounts or names.
set -euo pipefail
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
APP="${1:?usage: shoot-air.sh <FastTab.app> <raw dir> [assets]}"; RAW="${2:?raw dir}"; shift 2
ASSETS="${*:-recording switcher reader}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
STAGE="$HERE/demo/stage.json"; PORT=8765; DBG=9333
W="$HOME/fasttab-media/work"
die() { echo "shoot-air: $*" >&2; exit 1; }
j() { /usr/bin/python3 -I -c "import json,sys; d=json.load(open('$STAGE')); $1"; }

[ -d "$APP" ] || die "no app at $APP"
free_gb=$(df -g / | awk 'NR==2{print $4}'); [ "$free_gb" -ge 10 ] || die "only ${free_gb} GB free on the Air (need 10)"
rm -rf "$W"; mkdir -p "$W" "$RAW"; RAW="$(cd "$RAW" && pwd)"
swiftc -O -o "$W/stage" "$HERE/lib/stage.swift" 2>/dev/null || die "stage helper did not compile"
S="$W/stage"
if "$S" locked; then die "Air screen is locked (or no GUI session): unlock it and re-run"; fi

BID="$(defaults read "$APP/Contents/Info" CFBundleIdentifier)"
JUMPS="$(getconf DARWIN_USER_TEMP_DIR)FastTabDemo/$BID/jumps.tsv"
CH="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
SAFARI_WAS_RUNNING=$(pgrep -x Safari >/dev/null && echo 1 || echo 0)
HIDDEN=""; PIDS=""
cleanup() {
  set +e
  pkill -f "$APP/Contents/MacOS/FastTab"
  for p in $PIDS; do kill "$p" 2>/dev/null; done
  [ "$SAFARI_WAS_RUNNING" = 0 ] && pkill -x Safari
  [ -n "$HIDDEN" ] && "$S" unhide $HIDDEN
  sleep 1; rm -rf "$W"
  echo "shoot-air: cleaned up (apps unhidden: ${HIDDEN:-none})"
}
trap cleanup EXIT

# --- stage: made-up pages, Chrome (throwaway profile), Safari ---------------------------
/usr/bin/python3 -I "$HERE/lib/stage-server.py" "$STAGE" "$PORT" & PIDS="$PIDS $!"
read -r SX SY SW SH < <("$S" screen)
M=40; RX=$((SX+M)); RY=$((SY+M)); RW=$((SW-2*M)); RH=$((SH-2*M))
CH_URLS=(); while read -r u; do CH_URLS+=("${u/https:/http:}"); done < <(j "
s=d['chrome_start_tab']; [print(t['url']) for t in sorted(d['chrome'], key=lambda t: t['url']!=s)]")
"$CH" --user-data-dir="$W/chrome" --no-first-run --no-default-browser-check \
  --disable-features=HttpsUpgrades,HttpsFirstBalancedModeAutoEnable --hide-crash-restore-bubble \
  --host-resolver-rules="MAP * 127.0.0.1:$PORT" --remote-debugging-port=$DBG \
  --window-position=$RX,$RY --window-size=$RW,$RH "${CH_URLS[@]}" >/dev/null 2>&1 & CHPID=$!; PIDS="$PIDS $CHPID"
# Safari: context tabs only; the jump target opens as the jump itself.
SA_URLS=(); while read -r u; do SA_URLS+=("http://127.0.0.1:$PORT/${u#https://}"); done < <(j "
q=d['queries'][0]; s=d['safari_start_tab']
[print(t['url']) for t in sorted(d['safari'], key=lambda t: t['url']!=s) if q.lower() not in t['title'].lower()]")
open -a Safari "${SA_URLS[@]}"
sleep 6
SAPID="$(pgrep -x Safari)"
timeout 8 osascript -e "tell application \"Safari\" to set bounds of front window to {$RX, $RY, $((RX+RW)), $((RY+RH))}" 2>/dev/null \
  || echo "shoot-air: note: could not size the Safari window (no Automation permission); kept its size"
HIDDEN="$("$S" hide-others "$CHPID" "$SAPID" | tr '\n' ' ')"
sleep 1

chrome_jump() {  # bring the demo Chrome tab with this host+path forward
  local want="${1#https://}" id
  id="$(curl -s "localhost:$DBG/json/list" | /usr/bin/python3 -I -c "
import json,sys
for t in json.load(sys.stdin):
    if t.get('type')=='page' and t['url'].split('://',1)[-1].rstrip('/')=='$want'.rstrip('/'): print(t['id']); break")"
  [ -n "$id" ] && curl -s "localhost:$DBG/json/activate/$id" >/dev/null
  "$S" activate "$CHPID"
}
watch_jumps() {  # the demo app logs each tab it opens; perform it in the staged browser
  local n=0 m line b u
  while sleep 0.05; do
    [ -f "$JUMPS" ] || continue
    m=$(wc -l < "$JUMPS")
    while [ "$n" -lt "$m" ]; do
      n=$((n+1)); line="$(sed -n "${n}p" "$JUMPS")"; b="${line%%$'\t'*}"; u="${line#*$'\t'}"
      case "$b" in
        Safari) open -a Safari "http://127.0.0.1:$PORT/${u#https://}" ;;
        *Chrome*) chrome_jump "$u" ;;
      esac
      echo "jump: $b $u"
    done
  done
}
launch_app() {  # demo mode only, never the owner's data
  rm -f "$JUMPS"
  open -n "$APP" --args -ApplePersistenceIgnoreState YES -FastTabAppStoreDemo YES "$@"
}
stop_app() { pkill -f "$APP/Contents/MacOS/FastTab" || true; sleep 1.5; }

for a in $ASSETS; do
  case "$a" in
    recording)
      "$S" activate "$CHPID"; chrome_jump "$(j "print(d['chrome_start_tab'])")"; sleep 1
      SECS="$(j "print(d['recording']['seconds'])")"
      rm -f "$RAW/recording.mov"
      screencapture -v -V "$SECS" -x -R "$RX,$RY,$RW,$RH" "$RAW/recording.mov" & REC=$!
      sleep 0.5
      launch_app -FastTabDemoScreen commandbar -FastTabDemoType "$(j "print(','.join(d['queries']))")"
      watch_jumps & WJ=$!
      wait "$REC" || true; kill "$WJ" 2>/dev/null || true
      stop_app
      [ -s "$RAW/recording.mov" ] && echo "shot recording" || echo "NO RECORDING (Screen Recording permission?)" >&2 ;;
    switcher)
      "$S" activate "$CHPID"; chrome_jump "$(j "print(d['chrome_start_tab'])")"; sleep 1
      launch_app -FastTabDemoScreen commandbar; sleep 7
      screencapture -x -R "$RX,$RY,$RW,$RH" "$RAW/switcher.png" && echo "shot switcher"
      stop_app ;;
    reader)
      launch_app -FastTabDemoScreen reader; sleep 8
      pid="$(pgrep -nf "$APP/Contents/MacOS/FastTab" || true)"
      id="$([ -n "$pid" ] && "$S" winid "$pid" || true)"
      if [ -n "$id" ] && screencapture -x -l "$id" "$RAW/reader.png"; then echo "shot reader"; else echo "NO SHOT reader" >&2; fi
      stop_app ;;
    *) die "unknown asset $a" ;;
  esac
done
echo "$RX $RY $RW $RH" > "$RAW/stage-rect.txt"
ls -la "$RAW"
