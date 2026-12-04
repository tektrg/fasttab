#!/usr/bin/env bash
# Run the iPhone app's unit tests (FastTabMobileTests) on the Pro's shared simulator.
#
# Usage (on the Pro):  scripts/ios-test-pro.sh [checkout-dir]     (default: this repo)
#   checkout-dir: a checkout with ../IndieLibKit next to it (a worktree at
#   ~/01_Project/wt-<slug>/command-bar-macos works).
# From the Air:  ssh mbp-m4 '~/01_Project/<wt>/command-bar-macos/scripts/ios-test-pro.sh'
#
# Why a script: the tests must run SIGNED. `CODE_SIGNING_ALLOWED=NO` strips the iCloud
# entitlement, SyncConsumer builds a CKContainer at launch and the test host traps before
# any test runs ("Early unexpected exit ... signal trap"). Holds the one shared simulator
# via mac-sim. Output: /tmp/ios-test-pro.log; exit code = xcodebuild's.
set -uo pipefail

export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
export MAC_SIM_OWNER="${MAC_SIM_OWNER:-claude-ios-test-$$}"

root="$(cd "${1:-$(dirname "${BASH_SOURCE[0]}")/..}" && pwd)"
log=/tmp/ios-test-pro.log
: > "${log}"
dd="${IOS_TEST_DD:-${root}/build/DerivedData-ios}"

[[ "$(hostname -s)" != *Air* || -n "${IOS_TEST_ANY_HOST:-}" ]] || { echo "run this on the Pro (the Air has no iOS simulator)" >&2; exit 2; }
command -v mac-sim >/dev/null || { echo "mac-sim not on PATH" >&2; exit 2; }
[[ -d "${root}/../IndieLibKit" ]] || { echo "missing ${root}/../IndieLibKit (ios/project.yml needs it)" >&2; exit 2; }

free_gb=$(( $(df -k / | awk 'NR==2{print $4}') / 1048576 ))
(( free_gb >= 2 )) || { echo "only ${free_gb} GB free; a test build needs ~2 GB (clear stale build files first)" >&2; exit 2; }

# Optional speed-up: a fresh derived-data dir downloads every package (~1 GB). If the Pro's main
# checkout still has a package cache, clone it (APFS clone, ~free). Without one the build just
# downloads (override the seed: IOS_TEST_PACKAGE_SEED).
seed="${IOS_TEST_PACKAGE_SEED:-$HOME/01_Project/command-bar-macos/ios/build/SourcePackages}"
if [[ ! -d "${dd}/SourcePackages" && -d "${seed}" ]]; then
  mkdir -p "${dd}" && cp -c -R "${seed}" "${dd}/SourcePackages" || exit 1
fi

# UI-never-waits rule 3: refuse a diff that adds slow work on the main thread (before the long build).
bash "${root}/scripts/lint-main-thread.sh" || exit 1

cd "${root}/ios" && xcodegen generate -q || exit 1

# The shared simulator is usually slimmed (services off to save RAM). NaturalVoiceStoreKitTests need
# storekitd. Re-enabling it means re-slimming + rebooting the shared device for every project, so
# this script never does that: it detects the gap, says so in the log, and skips only those tests.
inner="$(mktemp -t ios-test-inner)"
trap 'rm -f "${inner}"' EXIT
cat > "${inner}" <<'INNER'
#!/usr/bin/env bash
skip=()
if ! simslim doctor "$SIM_UDID" --requires storekit >> "$IOS_TEST_LOG" 2>&1; then
  echo "!! storekit is disabled on the shared simulator: SKIPPING NaturalVoiceStoreKitTests (2 tests). To run them: simslim on $SIM_UDID --except storekit, only while nobody else holds the simulator." >> "$IOS_TEST_LOG"
  skip=(-skip-testing:FastTabMobileTests/NaturalVoiceStoreKitTests)
fi
arch -arm64 xcodebuild -project FastTabMobile.xcodeproj -scheme FastTabMobile \
  -destination "id=$SIM_UDID" -derivedDataPath "$IOS_TEST_DD" "${skip[@]}" test >> "$IOS_TEST_LOG" 2>&1
INNER
IOS_TEST_LOG="${log}" IOS_TEST_DD="${dd}" mac-sim run --label "fasttab: iOS unit tests" -- bash "${inner}"
rc=$?

echo "ios tests rc=${rc} (log: ${log})"
grep -A30 '^Failing tests:' "${log}" | sed '/^$/q'
grep -m3 -E 'error:|BUILD FAILED|signal trap' "${log}"
grep -m1 '^!! storekit' "${log}"
grep -E 'Executed [0-9]+ tests, with' "${log}" | tail -1
# Freeze log (IndieHangLog): under tests the app prints every main-thread stall >250 ms.
# Baseline 2026-12-05: ~10 stalls (0.4-7 s, mostly launch) per run, so the hard fail is opt-in
# (IOS_TEST_FAIL_ON_STALL=1) until that baseline is fixed; then make it the default.
if grep -q 'INDIE_HANG_STALL' "${log}"; then
  echo "main-thread stalls during the test run (UI-never-waits): $(grep -c INDIE_HANG_STALL "${log}")"
  grep 'INDIE_HANG_STALL' "${log}" | head -10
  [[ -n "${IOS_TEST_FAIL_ON_STALL:-}" && "${rc}" -eq 0 ]] && rc=1
fi
exit "${rc}"
