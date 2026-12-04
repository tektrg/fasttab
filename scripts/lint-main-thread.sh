#!/usr/bin/env bash
# Fails when this branch or the working tree ADDS slow work on the main thread (UI-never-waits rule 3).
# Logic is shared: agent-skills global/claude/bin/lint-main-thread-io (every Swift repo can call it).
# Range: MAIN_THREAD_LINT_RANGE, else origin/main..HEAD, else the last commit; plus uncommitted changes.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
lint="$(command -v lint-main-thread-io || true)"
[[ -n "$lint" ]] || lint="$HOME/01_Project/agent-skills/global/claude/bin/lint-main-thread-io"
if [[ ! -x "$lint" ]]; then echo "WARNING: lint-main-thread-io not installed (agent-skills global/claude/install.sh); skipped" >&2; exit 0; fi
range="${MAIN_THREAD_LINT_RANGE:-}"
if [[ -z "$range" ]]; then
  if git -C "$root" rev-parse -q --verify origin/main >/dev/null && [[ "$(git -C "$root" rev-parse HEAD)" != "$(git -C "$root" rev-parse origin/main)" ]]; then range="origin/main..HEAD"; else range="HEAD~1..HEAD"; fi
fi
rc=0
python3 "$lint" --root "$root" --range "$range" || rc=1
python3 "$lint" --root "$root" || rc=1
exit $rc
