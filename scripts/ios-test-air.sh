#!/usr/bin/env bash
# Run the iPhone unit tests on the Air's shared simulator, e.g. from oracle:
#   air-run script scripts/ios-test-air.sh
# Same run as ios-test-pro.sh; derived data lives in the throwaway air-gate checkout and is
# deleted afterwards (disk over speed). Prints the log summary, since the log stays on the Air.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Arg `reset-storekit`: restart the simulator's storekitd inside the lease before testing.
[ "${1:-}" = reset-storekit ] && export IOS_TEST_RESET_STOREKIT=1
# Arg `ui`: run just the UI tests (FastTabMobileUITests). Plain word: air-gate allows no `:`.
[ "${1:-}" = ui ] && export IOS_TEST_ONLY=FastTabMobileUITests
# Arg `onboarding`: just the full-guide walk on both paths (release gate before TestFlight/App Store).
[ "${1:-}" = onboarding ] && export IOS_TEST_ONLY=FastTabMobileUITests/OnboardingWalkUITests
# Arg `firstpaint`: just the reader first-paint measurement (ReaderFirstPaintTests).
[ "${1:-}" = firstpaint ] && export IOS_TEST_ONLY=FastTabMobileTests/ReaderFirstPaintTests
export IOS_TEST_ANY_HOST=1 IOS_TEST_DD="${root}/build/DerivedData-ios-air"
bash "${root}/scripts/ios-test-pro.sh" "${root}"; rc=$?
# The full log stays on the Air; print the failing assertions so the caller can see why.
if [ "${rc}" -ne 0 ] && [ -f /tmp/ios-test-pro.log ]; then
  echo "--- failing assertions ---"
  grep -E ": error: " /tmp/ios-test-pro.log | cut -c1-600 | head -40
fi
# Skipped tests and why (XCTSkip message), so a skip is never mistaken for a pass.
if [ -f /tmp/ios-test-pro.log ]; then
  echo "--- skipped tests ---"
  grep -E "^== restarting storekitd|storekitd" /tmp/ios-test-pro.log | head -5
  grep -E "Test skipped|' skipped \(" /tmp/ios-test-pro.log | sort -u | cut -c1-400 | head -20
fi
# Diagnostics UI tests print (lines starting [uitest]).
[ -f /tmp/ios-test-pro.log ] && grep -h "\[uitest\]\|\[dragdbg\]" /tmp/ios-test-pro.log | cut -c1-20000 | head -60
# Before/after numbers some tests print (e.g. TranscriptPipelineCostTests).
[ -f /tmp/ios-test-pro.log ] && grep -h "\[measure\]" /tmp/ios-test-pro.log | sed 's/^.*\[measure\]/[measure]/' | sort -u | head -40
rm -rf "${IOS_TEST_DD}"
exit "${rc}"
