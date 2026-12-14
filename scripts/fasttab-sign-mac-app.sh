#!/usr/bin/env bash
# Signs dist/FastTab.app (or $1) inside-out. Called by fasttab-build-mac-app.sh; safe to run alone
# to re-sign an existing bundle without a Swift build.
#
# Developer ID is the default and the only quiet path (2026-12-13: an Air build signed with the
# development cert put the Mac on iCloud Development, so the iPhone showed "Mac offline").
# A Developer ID profile + no Developer ID cert = hard failure. Dev signing only with
# FASTTAB_ALLOW_DEV_SIGN=1, and it still warns loudly.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${repo_root}"
APP="${1:-dist/FastTab.app}"
ENTITLEMENTS="scripts/FastTab.entitlements"
source "${repo_root}/scripts/lib/signing-keychain.sh"
unlock_signing_keychain
pinned_identity="$(pinned_signing_identity)"
DEV_IDENTITY="${FASTTAB_SIGN_IDENTITY:-${pinned_identity:-SELAV8N2B9}}"
SIGN_IDENTITY=""
[[ -d "${APP}" ]] || { echo "sign-app: ${APP} not found" >&2; exit 1; }

# Embed provisioning profile for CloudKit / restricted entitlements if available
PROFILE="${FASTTAB_PROVISION_PROFILE:-dist/embedded.provisionprofile}"
if [[ -f "${PROFILE}" ]]; then
  echo "==> Embedding provisioning profile from ${PROFILE}"
  cp "${PROFILE}" "${APP}/Contents/embedded.provisionprofile"
elif [[ -f "${HOME}/Downloads/FastTab_Mac_Development.provisionprofile" ]]; then
  echo "==> Embedding provisioning profile from Downloads"
  cp "${HOME}/Downloads/FastTab_Mac_Development.provisionprofile" "${APP}/Contents/embedded.provisionprofile"
fi

is_devid_profile() {
  [[ -f "$1" ]] && [[ "$(security cms -D -i "$1" 2>/dev/null | plutil -extract ProvisionsAllDevices raw -o - - 2>/dev/null)" == "true" ]]
}
if is_devid_profile "${APP}/Contents/embedded.provisionprofile" && [[ "${FASTTAB_ALLOW_DEV_SIGN:-0}" != 1 ]]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit}')"
  if [[ -z "${SIGN_IDENTITY}" ]]; then
    echo "sign-app: FAILED - the profile is Developer ID but no 'Developer ID Application' certificate is in the keychain." >&2
    echo "sign-app: a development-signed Mac app silently uses iCloud Development and the iPhone shows 'Mac offline'." >&2
    echo "sign-app: build on a Mac with the Developer ID cert (the Pro), or set FASTTAB_ALLOW_DEV_SIGN=1 for a deliberate dev build." >&2
    exit 1
  fi
  echo "==> Developer ID profile: signing with the Developer ID certificate (iCloud Production)"
else
  [[ "${FASTTAB_ALLOW_DEV_SIGN:-0}" == 1 ]] || {
    echo "sign-app: FAILED - embedded profile is not the Developer ID profile (dist/embedded.provisionprofile should be 'FastTab Mac Developer ID')." >&2
    echo "sign-app: set FASTTAB_ALLOW_DEV_SIGN=1 for a deliberate development build (iCloud Development)." >&2
    exit 1; }
  SIGN_IDENTITY="${DEV_IDENTITY}"
  echo "!!! WARNING: development signing (FASTTAB_ALLOW_DEV_SIGN=1): this Mac app uses iCloud DEVELOPMENT; TestFlight/App Store iPhones will show it offline." >&2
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

authority="$(codesign -dvv "${APP}" 2>&1 | awk -F= '/^Authority=/ {print $2; exit}')"
echo "==> Signed by: ${authority}"
if [[ "${authority}" != "Developer ID Application:"* && "${FASTTAB_ALLOW_DEV_SIGN:-0}" != 1 ]]; then
  echo "sign-app: FAILED - final signature is '${authority}', not Developer ID" >&2; exit 1
fi
