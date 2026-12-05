#!/usr/bin/env bash
# Run this package's macOS tests for a few suites, for a remote caller.
# From oracle: `air-run script scripts/swift-test.sh AgentBarSettingsTests` (args = --filter patterns, joined with |).
# Build products are deleted afterwards (Air disk). Same shape as IndieLibKit/scripts/swift-test.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
# iPhone and Mac must share one iCloud environment, or they never see each other.
bash scripts/check-cloudkit-env.sh
filter="$(IFS='|'; echo "$*")"
trap 'rm -rf .build' EXIT
leak=../IndieLibKit/scripts/prefs-leak-check
prefs_state="$(mktemp)"; "$leak" before "$prefs_state"
set +e
log="$(mktemp)"
if [[ -n "$filter" ]]; then swift test --filter "$filter" > "$log" 2>&1; else swift test > "$log" 2>&1; fi
rc=$?
grep -E 'error:|✘|Test run with|[1-9][0-9]* failures|Issue ' "$log" | grep -v '^\[' | head -80
tail -15 "$log"; rm -f "$log"
"$leak" after "$prefs_state"; l=$?; rm -f "$prefs_state"
[[ "$rc" -ne 0 ]] && exit "$rc"; exit "$l"
