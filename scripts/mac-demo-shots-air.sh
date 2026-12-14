#!/usr/bin/env bash
# Screenshot every Fast Tab Mac screen in demo mode (made-up data only), no clicks.
# Run on the Air in a GUI session (herdr pane): screencapture needs the logged-in screen
# and Screen Recording permission for the terminal.
#   scripts/mac-demo-shots-air.sh <out dir> [screen...]   (default: every MacDemoScreen value)
# Needs dist/FastTab.app in this checkout (or TEMPLATE_APP=<bundle> to copy one in) as the
# bundle to refresh. Each app window is shot alone (-l), never the desktop.
set -euo pipefail
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
OUT="${1:?usage: $0 <out dir> [screen...]}"; shift
SCREENS="${*:-commandbar search bookmarks history highlights settings}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"
if [ ! -d "$ROOT/dist/FastTab.app" ]; then
  [ -n "${TEMPLATE_APP:-}" ] && [ -d "$TEMPLATE_APP" ] || { echo "no dist/FastTab.app; set TEMPLATE_APP" >&2; exit 1; }
  mkdir -p "$ROOT/dist"; cp -R "$TEMPLATE_APP" "$ROOT/dist/FastTab.app"
fi
# SKIP_BUILD=1 reuses the bundle already in dist/ (re-shooting only).
[ -n "${SKIP_BUILD:-}" ] || (cd "$ROOT" && FASTTAB_ALLOW_DEV_SIGN=1 scripts/fasttab-build-mac-app.sh --no-open)
APP="$ROOT/dist/FastTab.app"
# The bundle's provisioning profile lists only the Pro, so on the Air macOS kills the app at launch
# ("No matching profile found"). Demo mode never uses iCloud: re-sign locally, without entitlements.
rm -f "$APP/Contents/embedded.provisionprofile"
codesign --force --deep -s - "$APP"
TMPD="$(mktemp -d)"
trap 'rm -rf "$TMPD"' EXIT
cat > "$TMPD/winid.swift" <<'SWIFT'
import CoreGraphics
let pid = Int(CommandLine.arguments[1])!
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
let mine = list.filter { ($0[kCGWindowOwnerPID as String] as? Int) == pid }
func area(_ w: [String: Any]) -> Double {
  let r = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
  return (r["Width"] ?? 0) * (r["Height"] ?? 0)
}
// The command bar draws inside a full-screen overlay window (layer 25); prefer it when shown.
let overlay = mine.first { ($0[kCGWindowLayer as String] as? Int) == 25 }
if let best = overlay ?? mine.max(by: { area($0) < area($1) }), let id = best[kCGWindowNumber as String] as? Int { print(id) }
SWIFT
for s in $SCREENS; do
  # Through LaunchServices (`open -n`): a bare exec makes SwiftUI also open the Settings window.
  open -n "$APP" --args -ApplePersistenceIgnoreState YES -FastTabAppStoreDemo YES -FastTabDemoScreen "$s"
  sleep "${WAIT:-7}"
  pid="$(pgrep -nf "$APP/Contents/MacOS/FastTab" || true)"
  id="$([ -n "$pid" ] && swift "$TMPD/winid.swift" "$pid" 2>/dev/null || true)"
  if [ -n "$id" ] && screencapture -x -o -l "$id" "$OUT/fasttab-mac-$s.png"; then echo "shot $s"
  else echo "NO SHOT for $s (no window, or Screen Recording permission missing)" >&2; fi
  [ -n "$pid" ] && kill "$pid" 2>/dev/null; sleep 1
done
