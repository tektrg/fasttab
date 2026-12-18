#!/usr/bin/env bash
# Fails if an iOS app (.app folder or .ipa) links or references Screen Time (FamilyControls,
# ManagedSettings[UI], DeviceActivity) in its main binary or any embedded binary (extensions,
# frameworks). App Store review rejects such an app without the Family Controls entitlement
# (FastTab Reader 1.0.0 build 17, 2026-12-18). Run by scripts/fasttab-ios-testflight.sh.
#   scripts/check-no-screen-time.sh <App.app|App.ipa>
set -euo pipefail
target="${1:?usage: $0 <App.app|App.ipa>}"
pattern='FamilyControls|ManagedSettings|DeviceActivity'
tmp=""
trap '[[ -n "${tmp}" ]] && rm -rf "${tmp}"' EXIT
if [[ -f "${target}" && "${target}" == *.ipa ]]; then
  tmp="$(mktemp -d)"; unzip -q "${target}" -d "${tmp}"
  target="$(ls -d "${tmp}"/Payload/*.app | head -1)"
fi
[[ -d "${target}" ]] || { echo "not an .app folder or .ipa: ${1}" >&2; exit 2; }

found=0; checked=0
while IFS= read -r -d '' f; do
  file -b "${f}" | grep -q 'Mach-O' || continue
  checked=$((checked + 1))
  rel="${f#"${target}"/}"
  if hits="$(otool -L "${f}" | tail -n +2 | grep -E "${pattern}")"; then
    echo "LINKS Screen Time: ${rel}"; echo "${hits}" | sed 's/^/    /'; found=1
  fi
  if hits="$(nm -u "${f}" 2>/dev/null | grep -E "${pattern}" | head -5)"; then
    echo "IMPORTS Screen Time symbols: ${rel}"; echo "${hits}" | sed 's/^/    /'; found=1
  fi
  if hits="$(strings -a "${f}" | grep -E "/System/Library/Frameworks/(${pattern})[A-Za-z]*\.framework" | sort -u | head -5)"; then
    echo "REFERENCES Screen Time framework path: ${rel}"; echo "${hits}" | sed 's/^/    /'; found=1
  fi
done < <(find "${target}" -type f -print0)

(( checked > 0 )) || { echo "no Mach-O binaries found in ${1}" >&2; exit 2; }
if (( found )); then echo "FAIL: Screen Time found (${checked} binaries checked)" >&2; exit 1; fi
echo "ok: no Screen Time in ${checked} binaries"
