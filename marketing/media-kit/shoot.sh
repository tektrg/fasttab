#!/usr/bin/env bash
# Shoot the raw media on the Air, from the VM. Raw files land in raw/ (git-ignored).
#   ./shoot.sh [--dmg FastTab-1.7.0.dmg] [all | app recording switcher edge actions | reader iphone]
# app       build committed HEAD on the Air (air-run), or copy the app out of --dmg
# recording/switcher/edge/actions/reader   Mac captures (herdr pane on the Air GUI session)
# iphone    iPhone "Mac tabs" screen (air-run, holds the shared simulator)
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; cd "$HERE"
source lib/air.sh
DMG=""; [[ "${1:-}" == --dmg ]] && { DMG="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"; shift 2; }
STEPS="${*:-all}"; [[ "$STEPS" == all ]] && STEPS="app recording switcher edge actions"
has() { [[ " $STEPS " == *" $1 "* ]]; }
mkdir -p raw

if has app; then
  if [[ -n "$DMG" ]]; then
    ssh pro "ssh trungs-air 'mkdir -p $AIR_KIT && cat > $AIR_KIT/FastTab.dmg'" < "$DMG"
    air "set -e; M=\$(mktemp -d); hdiutil attach -nobrowse -readonly -mountpoint \$M $AIR_KIT/FastTab.dmg >/dev/null; rm -rf $AIR_KIT/FastTab.app; cp -R \$M/FastTab.app $AIR_KIT/; hdiutil detach \$M >/dev/null; rm -f $AIR_KIT/FastTab.dmg; echo dmg:$(basename "$DMG") > $AIR_KIT/FastTab.app.commit"
  else
    air-run script scripts/media-kit-build-app-air.sh
  fi
fi

MAC=""; for a in recording switcher edge actions reader; do has "$a" && MAC="$MAC $a"; done
if [[ -n "$MAC" ]]; then
  tar -cf - --exclude=raw -C "$HERE" . | ssh pro "ssh trungs-air 'rm -rf $AIR_KIT/pipeline && mkdir -p $AIR_KIT/pipeline && tar -xf - -C $AIR_KIT/pipeline'"
  pane="$(air_pane)"
  air_run "$pane" "bash $AIR_KIT/pipeline/lib/shoot-air.sh $AIR_KIT/FastTab.app $AIR_KIT/raw$MAC" \
    || { echo "shoot: Mac captures failed (see pane $AIR_TAB_LABEL on the Air)" >&2; exit 1; }
fi
has iphone && air-run script scripts/media-kit-iphone-air.sh

# Pull raw captures back, then delete them on the Air (disk).
ssh pro "ssh trungs-air 'cd $AIR_KIT && cp FastTab.app.commit raw/ 2>/dev/null; tar -cf - raw'" | tar -xf - -C "$HERE"
air "rm -rf $AIR_KIT/raw"
ls -la raw
