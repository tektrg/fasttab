#!/usr/bin/env bash
# Runs ON the Air, in a GUI herdr pane (screen capture needs the logged-in screen).
#   shoot-air.sh <FastTab.app> <raw dir> [recording switcher edge actions reader]
# Stages made-up pages in a throwaway Chrome profile and in Safari, hides every other app
# (terminal included) and records/shoots only the browser area or the app's own window.
# The app runs in demo mode (MacDemoMode): no real tabs, accounts or names.
set -euo pipefail
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
APP="${1:?usage: shoot-air.sh <FastTab.app> <raw dir> [assets]}"; RAW="${2:?raw dir}"; shift 2
ASSETS="${*:-recording switcher edge actions}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
STAGE="$HERE/demo/stage.json"; PORT=8765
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
# Chromium browsers (Chrome, Edge, Brave): one throwaway profile each, made-up pages only.
BNAME=(); BPID=(); BDBG=()   # bash 3.2 (macOS): indexed arrays, looked up by name
bidx() { local k; for k in "${!BNAME[@]}"; do [ "${BNAME[$k]}" = "$1" ] && { echo "$k"; return; }; done; return 1; }
NB=$(j "print(len(d['chromium']))")
for i in $(seq 0 $((NB-1))); do
  name="$(j "print(d['chromium'][$i]['app'])")"; dbg="$(j "print(d['chromium'][$i]['port_debug'])")"
  URLS=(); while read -r u; do URLS+=("${u/https:/http:}"); done < <(j "
b=d['chromium'][$i]; s=b['start_tab']; [print(t['url']) for t in sorted(b['tabs'], key=lambda t: t['url']!=s)]")
  "/Applications/$name.app/Contents/MacOS/$name" --user-data-dir="$W/profile-$i" --no-first-run --no-default-browser-check \
    --disable-features=HttpsUpgrades,HttpsFirstBalancedModeAutoEnable --hide-crash-restore-bubble --test-type \
    --host-resolver-rules="MAP * 127.0.0.1:$PORT" --remote-debugging-port="$dbg" \
    --window-position=$RX,$RY --window-size=$RW,$RH "${URLS[@]}" >/dev/null 2>&1 &
  BNAME+=("$name"); BPID+=($!); BDBG+=("$dbg"); PIDS="$PIDS $!"
  sleep 3
done
FRONT="$(j "print(d['front_at_start'])")"
# Safari: context tabs only; the jump target opens as the jump itself.
SA_URLS=(); while read -r u; do SA_URLS+=("http://127.0.0.1:$PORT/${u#https://}"); done < <(j "
q=d['queries'][0]; s=d['safari_start_tab']
[print(t['url']) for t in sorted(d['safari'], key=lambda t: t['url']!=s) if q.lower() not in t['title'].lower()]")
open -a Safari; sleep 4
for try in 1 2 3; do open -a Safari "${SA_URLS[@]}" && break; sleep 4; done
sleep 6
SAPID="$(pgrep -x Safari)"
# Sizing Safari needs Automation permission; never let a permission prompt hang the shoot.
osascript -e "tell application \"Safari\" to set bounds of front window to {$RX, $RY, $((RX+RW)), $((RY+RH))}" >/dev/null 2>&1 & OSA=$!
sleep 6; kill "$OSA" 2>/dev/null && echo "shoot-air: note: Safari window not resized (no Automation permission)"
HIDDEN="$("$S" hide-others ${BPID[@]} "$SAPID" | tr '\n' ' ')"
sleep 1

chromium_jump() {  # <browser name> <url>: bring that demo tab and its browser forward
  local k want="${2#https://}" dbg id
  k="$(bidx "$1")" || return 0; dbg="${BDBG[$k]}"
  id="$(curl -s "localhost:$dbg/json/list" | /usr/bin/python3 -I -c "
import json,sys
for t in json.load(sys.stdin):
    if t.get('type')=='page' and t['url'].split('://',1)[-1].rstrip('/')=='$want'.rstrip('/'): print(t['id']); break")"
  [ -n "$id" ] && curl -s "localhost:$dbg/json/activate/$id" >/dev/null
  "$S" activate "${BPID[$k]}"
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
        *) chromium_jump "$b" "$u" ;;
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

# Fresh browser profiles raise macOS notification-permission alerts; restarting Notification
# Center takes them off screen (they stay in the Center, unanswered).
sleep 3; killall NotificationCenter 2>/dev/null || true; sleep 2

for a in $ASSETS; do
  case "$a" in
    recording)
      chromium_jump "$FRONT" "$(j "print([b for b in d['chromium'] if b['app']=='$FRONT'][0]['start_tab'])")"; sleep 1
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
      chromium_jump "$FRONT" "$(j "print([b for b in d['chromium'] if b['app']=='$FRONT'][0]['start_tab'])")"; sleep 1
      launch_app -FastTabDemoScreen commandbar; sleep 7
      screencapture -x -R "$RX,$RY,$RW,$RH" "$RAW/switcher.png" && echo "shot switcher"
      stop_app ;;
    edge|actions)
      chromium_jump "$FRONT" "$(j "print([b for b in d['chromium'] if b['app']=='$FRONT'][0]['start_tab'])")"; sleep 1
      launch_app -FastTabDemoScreen "$a"; sleep 7
      if [ "$a" = edge ]; then R="$SX,$SY,$SW,$SH"; else R="$RX,$RY,$RW,$RH"; fi
      screencapture -x -R "$R" "$RAW/$a.png" && echo "shot $a"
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
