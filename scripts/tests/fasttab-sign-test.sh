#!/usr/bin/env bash
# Tests that scripts/fasttab-sign-mac-app.sh never quietly signs Fast Tab Mac with a development cert
# (dev-signed = iCloud Development = iPhone shows "Mac offline"; 2026-12-13 regression from an Air build).
# Stubs `security` (identities) and `codesign` (records the identity) on PATH; temp dirs only.
# Usage: scripts/tests/fasttab-sign-test.sh   (PASS/FAIL per case, exit 1 on any FAIL)
set -uo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
sign="${repo_root}/scripts/fasttab-sign-mac-app.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/fasttab-sign-test.XXXXXX")"
trap 'rm -rf "${T}"' EXIT
fails=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1: $2"; fails=$((fails + 1)); }

# setup <devid-profile:yes|no> <devid-cert:yes|no>
setup() {
  rm -rf "${T}/w"; mkdir -p "${T}/w/bin" "${T}/w/App.app/Contents/MacOS"
  printf '<?xml version="1.0"?><plist version="1.0"><dict><key>Entitlements</key><dict/>%s</dict></plist>' \
    "$([[ $1 == yes ]] && echo '<key>ProvisionsAllDevices</key><true/>')" > "${T}/w/profile.plist"
  : > "${T}/w/profile"
  local ids='  1) DEVHASH "Apple Development: Someone (TEAM)"'
  [[ $2 == yes ]] && ids="${ids}
  2) DEVIDHASH \"Developer ID Application: Someone (TEAM)\""
  printf '%s\n' "${ids}" > "${T}/w/ids"
  cat > "${T}/w/bin/security" <<STUB
#!/bin/sh
case "\$1" in cms) cat "${T}/w/profile.plist";; find-identity) cat "${T}/w/ids";; esac
STUB
  cat > "${T}/w/bin/codesign" <<STUB
#!/bin/sh
prev=""; for a in "\$@"; do [ "\$prev" = "--sign" ] && echo "\$a" >> "${T}/w/signed"; prev="\$a"; done
case "\$1" in -dvv) id=\$(tail -1 "${T}/w/signed" 2>/dev/null)
  [ "\$id" = DEVIDHASH ] && echo "Authority=Developer ID Application: Someone (TEAM)" >&2 || echo "Authority=Apple Development: Someone (TEAM)" >&2;; esac
exit 0
STUB
  chmod +x "${T}/w/bin/"*
}
run() { PATH="${T}/w/bin:${PATH}" FASTTAB_PROVISION_PROFILE="${T}/w/profile" HOME="${T}/w" "$@" "${sign}" "${T}/w/App.app" > "${T}/w/out" 2>&1; }

setup yes yes; run env
if [[ $? == 0 ]] && ! grep -qv DEVIDHASH "${T}/w/signed"; then pass "devid profile + cert -> everything signed Developer ID"; else fail devid "$(cat "${T}/w/out")"; fi

setup yes yes; run env FASTTAB_SIGN_IDENTITY=DEVHASH
if [[ $? == 0 ]] && ! grep -q DEVHASH "${T}/w/signed"; then pass "FASTTAB_SIGN_IDENTITY (dev, as prod-push exports) cannot downgrade"; else fail override "$(cat "${T}/w/out")"; fi

setup yes no; run env
if [[ $? != 0 ]] && [[ ! -s "${T}/w/signed" ]] && grep -q "no 'Developer ID Application' certificate" "${T}/w/out"; then pass "no Developer ID cert -> loud failure, nothing signed"; else fail nocert "$(cat "${T}/w/out")"; fi

setup no yes; run env
if [[ $? != 0 ]] && [[ ! -s "${T}/w/signed" ]] && grep -q "not the Developer ID profile" "${T}/w/out"; then pass "development profile -> loud failure"; else fail devprofile "$(cat "${T}/w/out")"; fi

setup no no; run env FASTTAB_ALLOW_DEV_SIGN=1
if [[ $? == 0 ]] && grep -q "WARNING: development signing" "${T}/w/out"; then pass "explicit FASTTAB_ALLOW_DEV_SIGN=1 -> dev build with warning"; else fail allowdev "$(cat "${T}/w/out")"; fi

exit $(( fails > 0 ))
