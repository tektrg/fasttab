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
# Two certs share team id SELAV8N2B9 on the Air, so the bare id is "ambiguous": prefer the cert
# hash pinned in ~/.config/fasttab-signing.identity (same file prod-push.sh uses).
pinned_identity="$(cat "${HOME}/.config/fasttab-signing.identity" 2>/dev/null || true)"
SIGN_IDENTITY="${FASTTAB_SIGN_IDENTITY:-${pinned_identity:-SELAV8N2B9}}"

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
  cp "${HOST_BIN}" "${APP}/Contents/MacOS/FastTabNativeHost"
else
  echo "build-app: FastTabNativeHost binary not found (skipping host install)" >&2
fi

# Third executable: the reader comment MCP server that agent clients launch by path.
MCP_BIN="$(swift build -c release --show-bin-path)/FastTabMCP"
if [[ -f "${MCP_BIN}" ]]; then
  echo "==> Installing reader MCP helper into bundle"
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

# Embed provisioning profile for CloudKit / restricted entitlements if available
PROFILE="${FASTTAB_PROVISION_PROFILE:-dist/embedded.provisionprofile}"
if [[ -f "${PROFILE}" ]]; then
  echo "==> Embedding provisioning profile from ${PROFILE}"
  cp "${PROFILE}" "${APP}/Contents/embedded.provisionprofile"
elif [[ -f "${HOME}/Downloads/FastTab_Mac_Development.provisionprofile" ]]; then
  echo "==> Embedding provisioning profile from Downloads"
  cp "${HOME}/Downloads/FastTab_Mac_Development.provisionprofile" "${APP}/Contents/embedded.provisionprofile"
fi

# A Developer ID profile means Developer ID signing for everything in the bundle (see the
# entitlements note below for why the everyday build uses it).
if [[ -f "${APP}/Contents/embedded.provisionprofile" && -z "${FASTTAB_SIGN_IDENTITY:-}" ]] && \
   [[ "$(security cms -D -i "${APP}/Contents/embedded.provisionprofile" 2>/dev/null | plutil -extract ProvisionsAllDevices raw -o - - 2>/dev/null)" == "true" ]]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit}')"
  [[ -n "${SIGN_IDENTITY}" ]] || { echo "build-app: embedded profile is Developer ID but no 'Developer ID Application' certificate is in the keychain" >&2; exit 1; }
  echo "==> Developer ID profile: signing with the Developer ID certificate (iCloud Production)"
fi

# Inside-out signing: nested code first (each with only the entitlements it
# actually needs), then the outer bundle. Never use --deep to sign: --deep
# applies the SAME entitlements to every nested executable, which is what broke
# the Chrome extension — see the native-host note below.
echo "==> Re-signing nested code"
# Sparkle's helpers first, then the framework. A failure here must stop the
# build: an unsigned helper (e.g. Autoupdate) makes macOS refuse to launch the
# app ("Launch failed", POSIX 163) — this used to be swallowed by `|| true`.
SPARKLE="${APP}/Contents/Frameworks/Sparkle.framework"
if [[ -d "${SPARKLE}" ]]; then
  SPARKLE_CUR="${SPARKLE}/Versions/Current"
  for nested in "${SPARKLE_CUR}"/XPCServices/*.xpc "${SPARKLE_CUR}/Autoupdate" "${SPARKLE_CUR}/Updater.app"; do
    [[ -e "${nested}" ]] || continue
    codesign --force --options runtime --sign "${SIGN_IDENTITY}" "${nested}"
  done
  codesign --force --options runtime --sign "${SIGN_IDENTITY}" "${SPARKLE}"
fi

# The native-messaging host relay MUST be signed with NO entitlements.
# Chrome launches it directly by absolute path, so the app bundle's embedded
# provisioning profile does not apply to it, and its signing identifier
# (FastTabNativeHost) can never match the profile's app ID anyway. If it carries
# the app's profile-restricted entitlements (com.apple.application-identifier,
# com.apple.developer.icloud-*), AMFI SIGKILLs it the instant Chrome execs it —
# Chrome then reports "Native host has exited" and the extension never connects.
# The relay is a pure stdio<->Unix-socket byte pump: it needs no entitlements at
# all. Keep --options runtime though: hardened runtime is required to notarize.
if [[ -f "${APP}/Contents/MacOS/FastTabNativeHost" ]]; then
  echo "==> Re-signing native host (no entitlements — see comment above)"
  codesign --force --options runtime \
    --sign "${SIGN_IDENTITY}" \
    "${APP}/Contents/MacOS/FastTabNativeHost"
fi

# The MCP helper is launched by agent clients, outside the app: like the native host it
# must carry no entitlements, or AMFI kills it on exec.
if [[ -f "${APP}/Contents/MacOS/fasttab-mcp" ]]; then
  echo "==> Re-signing reader MCP helper (no entitlements)"
  codesign --force --options runtime \
    --sign "${SIGN_IDENTITY}" \
    "${APP}/Contents/MacOS/fasttab-mcp"
fi

# Entitlements follow the embedded profile (same rule as distribute.sh): a profile-restricted
# key the profile does not grant gets the app SIGKILLed by AMFI at launch, which looks like a
# random crash. Dev-only keys go too when the profile is Developer ID.
#
# Why Developer ID for the everyday build (2026-12-01): macOS gives a development-signed app
# iCloud's Development data whatever its icloud-container-environment says ("requested sandbox
# environment" in cloudd's log). Only Developer ID signing reaches Production, where the
# TestFlight/App Store iPhone app lives.
SIGNING_ENTITLEMENTS="$(mktemp -t FastTabEntitlements).plist"
EMBEDDED_PROFILE="${APP}/Contents/embedded.provisionprofile"
PROFILE_PLIST="$(mktemp -t FastTabProfile).plist"
: > "${PROFILE_PLIST}"
[[ -f "${EMBEDDED_PROFILE}" ]] && security cms -D -i "${EMBEDDED_PROFILE}" > "${PROFILE_PLIST}" 2>/dev/null || true
python3 -I - "${ENTITLEMENTS}" "${PROFILE_PLIST}" "${SIGNING_ENTITLEMENTS}" <<'FILTER'
import os, plistlib, sys
src, profile_path, out = sys.argv[1:4]
with open(src, "rb") as f:
    ent = plistlib.load(f)
profile = {}
if os.path.getsize(profile_path) > 0:
    with open(profile_path, "rb") as f:
        profile = plistlib.load(f)
granted = profile.get("Entitlements", {})
if profile.get("ProvisionsAllDevices"):  # Developer ID: no debugger, no Development container
    for key in ("com.apple.security.get-task-allow",
                "com.apple.developer.icloud-container-development-container-identifiers"):
        ent.pop(key, None)
def restricted(key):
    return key == "com.apple.application-identifier" or key == "keychain-access-groups" or key.startswith("com.apple.developer.")
for key in list(ent):
    if restricted(key) and key not in granted:
        ent.pop(key)
        print(f"    entitlement dropped (profile does not grant it): {key}")
    elif isinstance(granted.get(key), str) and granted[key] != "*" and isinstance(ent[key], str) and ent[key] != granted[key]:
        print(f"    entitlement {key}: {ent[key]} -> {granted[key]} (as the profile grants)")
        ent[key] = granted[key]
with open(out, "wb") as f:
    plistlib.dump(ent, f)
FILTER

echo "==> Re-signing app bundle"
codesign --force --options runtime \
  --entitlements "${SIGNING_ENTITLEMENTS}" \
  --sign "${SIGN_IDENTITY}" \
  "${APP}"

# --deep IS correct for verification (it walks nested code); it is only signing
# that must stay shallow.
echo "==> Verifying signature"
codesign --verify --deep --strict --verbose=2 "${APP}"

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP}/Contents/Info.plist")"
echo "==> Done. ${APP} refreshed (v${version})"
scripts/deploy-stamp.sh write FastTab   # which commit this bundle is (deploy guard)

if [[ "${1:-}" != "--no-open" ]]; then
  echo "==> Relaunching app"
  open "${APP}"
fi
