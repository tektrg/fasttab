# Drive the Air from the VM (sourced). The Air is reached through the Pro; GUI work (screen
# capture) runs in a herdr pane on the Air. Same pattern as markdown-lite-mac/marketing/demo/lib/air.sh.
AIR_HOME=/Users/wifey
AIR_HERDR=$AIR_HOME/.local/bin/herdr
AIR_KIT=$AIR_HOME/fasttab-media
AIR_TAB_LABEL=fasttab-media-shoot

air() { ssh pro "ssh trungs-air $(printf '%q' "$*")"; }

air_pane() {
  local id
  id="$(air "$AIR_HERDR tab list" | python3 -I -c '
import json,sys
for t in json.load(sys.stdin)["result"]["tabs"]:
    if t["label"]=="'"$AIR_TAB_LABEL"'": print(t["tab_id"]); break')"
  if [[ -z "$id" ]]; then
    air "$AIR_HERDR tab create --cwd $AIR_HOME --label $AIR_TAB_LABEL --no-focus" \
      | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["result"]["root_pane"]["pane_id"])'
  else
    air "$AIR_HERDR pane list --tab $id" 2>/dev/null | python3 -I -c '
import json,sys
d=json.load(sys.stdin)["result"]; p=d.get("panes",d)
print(p[0]["pane_id"])' 2>/dev/null || echo "${id%:t*}:p${id##*:t}"
  fi
}

# Runs a command in the Air pane, waits for its exit marker, returns its exit status.
air_run() {
  local pane="$1" cmd="$2" timeout_ms="${3:-900000}" marker="KIT_EXIT_$RANDOM$RANDOM"
  air "$AIR_HERDR pane run $pane $(printf '%q' "$cmd; echo ${marker:0:5}\"\"${marker:5}=\$?")" >/dev/null
  air "$AIR_HERDR pane wait-output $pane --match '$marker=' --timeout $timeout_ms" >/dev/null || true
  local out; out="$(air "$AIR_HERDR pane read $pane --source recent-unwrapped --lines 60")"
  echo "$out" | grep -v "$marker" | tail -30 >&2
  echo "$out" | grep -q "^$marker=0\s*$"
}

# Screen capture needs a GUI app with Screen Recording permission. The herdr server runs
# detached (no permission, "could not create image from display"), so captures run in a
# Terminal.app window instead: a .command file, log + exit code polled over ssh.
air_gui_run() {
  local cmd="$1" t=0 f="$AIR_KIT/gui-run"
  air "rm -f $f.log $f.exit; printf '%s\n' '#!/bin/bash' $(printf '%q' "($cmd) > $f.log 2>&1; echo \$? > $f.exit; exit") > $f.command; chmod +x $f.command; open -a Terminal $f.command"
  while ! air "test -f $f.exit" 2>/dev/null; do sleep 5; t=$((t+5)); [[ $t -gt 900 ]] && { echo "air_gui_run: timeout" >&2; return 1; }; done
  air "tail -30 $f.log" >&2
  [[ "$(air "cat $f.exit")" == 0 ]]
}
