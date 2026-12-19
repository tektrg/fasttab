#!/usr/bin/env bash

set -euo pipefail
# iPhone and Mac must share one iCloud environment, or they never see each other.
bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/check-cloudkit-env.sh"

# Builds a fresh release binary and refreshes dist/FastTab.app in place.
# Preserves the existing bundle's Info.plist, Resources (icon) and embedded
# Sparkle.framework; replaces only the executable and re-signs.
#
# Usage:
#   scripts/fasttab-build-mac-app.sh
#
# Always relaunches the app after refreshing the bundle. Pass --no-open to
# skip that (e.g. for scripted builds where nothing should pop to front).

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${repo_root}"
rm -f "dist/FastTab.app.commit"   # a failed build must not leave the old stamp on a half-built bundle

APP="dist/FastTab.app"
# Git-tracked so a dist/ wipe cannot lose it. iCloud env = Production (owner 2026-11-30):
# the everyday Mac build must share data with the TestFlight/App Store iPhone app.
ENTITLEMENTS="scripts/FastTab.entitlements"

[[ -d "${APP}" ]] || { echo "build-app: ${APP} not found (expected an existing bundle to refresh)" >&2; exit 1; }

# Only FastTab's products: a broken AgentBar (same package) must not block a FastTab deploy.
for product in FastTab FastTabNativeHost FastTabMCP; do
  echo "==> swift build -c release --product ${product}"
  swift build -c release --product "${product}"
done

BIN="$(swift build -c release --show-bin-path)/FastTab"
[[ -f "${BIN}" ]] || { echo "build-app: built binary not found at ${BIN}" >&2; exit 1; }

# Terminate the instance running THIS checkout's bundle and WAIT for it to actually exit before
# touching the bundle's executable. Overwriting/re-signing the binary in
# place while a live process still has it mapped trips the kernel's code
# integrity check on the next page-in — SIGKILL "Code Signature Invalid" —
# which looks like a random crash, not a build issue. Escalate to SIGKILL
# ourselves if a hung main run loop ignores SIGTERM.
# Only this bundle (2026-11-17, same as build-agentbar-app.sh): a bare `pkill -x FastTab` from a
# worktree build also killed the production FastTab running from the main checkout's dist/.
own="^${repo_root}/${APP}/Contents/MacOS/FastTab( .*)?$"
if pkill -f "${own}" 2>/dev/null; then
  echo "==> Stopping running instance before install"
  for _ in $(seq 1 20); do          # up to ~5s for a graceful exit
    pgrep -f "${own}" >/dev/null || break
    sleep 0.25
  done
  if pgrep -f "${own}" >/dev/null; then
    echo "==> Old instance ignored SIGTERM; force-killing"
    pkill -9 -f "${own}" 2>/dev/null || true
    sleep 0.5
  fi
fi

echo "==> Installing binary into bundle"
cp "${BIN}" "${APP}/Contents/MacOS/FastTab"

# Second executable: the native-messaging host relay. It is signed separately
# below (see the inside-out signing block) — never by a --deep sweep of the app.
HOST_BIN="$(swift build -c release --show-bin-path)/FastTabNativeHost"
if [[ -f "${HOST_BIN}" ]]; then
  echo "==> Installing native host binary into bundle"
  rm -f "${APP}/Contents/MacOS/FastTabNativeHost"
  cp "${HOST_BIN}" "${APP}/Contents/MacOS/FastTabNativeHost"
else
  echo "build-app: FastTabNativeHost binary not found (skipping host install)" >&2
fi

# Third executable: the reader comment MCP server that agent clients launch by path.
MCP_BIN="$(swift build -c release --show-bin-path)/FastTabMCP"
if [[ -f "${MCP_BIN}" ]]; then
  echo "==> Installing reader MCP helper into bundle"
  rm -f "${APP}/Contents/MacOS/fasttab-mcp"
  cp "${MCP_BIN}" "${APP}/Contents/MacOS/fasttab-mcp"
else
  echo "build-app: FastTabMCP binary not found (skipping MCP helper install)" >&2
fi

# Reader window resources, shared with the iPhone app (single copy under ios/).
echo "==> Installing reader resources"
for res in Readability.js reader_template.html; do
  cp "ios/FastTabMobile/Resources/${res}" "${APP}/Contents/Resources/${res}"
done
# Privacy manifest (usage events: FastTabTelemetry; see marketing/app-privacy.md).
cp "Sources/FastTab/Resources/PrivacyInfo.xcprivacy" "${APP}/Contents/Resources/PrivacyInfo.xcprivacy"

# SwiftPM resource bundles (IndieTable's table-core.js for Settings > Highlights, ...). Without
# them the app traps on first use outside the build Mac. Must precede the final codesign.
echo "==> Installing SwiftPM resource bundles"
scripts/install-resource-bundles.sh "$(swift build -c release --show-bin-path)" "${APP}"

# SwiftPM does not add the bundle's Frameworks dir to the rpath, so the embedded
# Sparkle.framework can't be found at runtime. Add it (idempotent).
if ! otool -l "${APP}/Contents/MacOS/FastTab" | grep -q "@executable_path/../Frameworks"; then
  echo "==> Adding @executable_path/../Frameworks rpath"
  install_name_tool -add_rpath "@executable_path/../Frameworks" "${APP}/Contents/MacOS/FastTab"
fi

scripts/fasttab-sign-mac-app.sh "${APP}"   # Developer ID by default; fails loudly otherwise

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP}/Contents/Info.plist")"
echo "==> Done. ${APP} refreshed (v${version})"
scripts/deploy-stamp.sh write FastTab   # which commit this bundle is (deploy guard)

if [[ "${1:-}" != "--no-open" ]]; then
  echo "==> Relaunching app"
  open "${APP}"
fi
