#!/usr/bin/env bash
# Run the iPhone unit tests on the Air's shared simulator, e.g. from oracle:
#   air-run script scripts/ios-test-air.sh
# Same run as ios-test-pro.sh; derived data lives in the throwaway air-gate checkout and is
# deleted afterwards (disk over speed). Prints the log summary, since the log stays on the Air.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export IOS_TEST_ANY_HOST=1 IOS_TEST_DD="${root}/build/DerivedData-ios-air"
bash "${root}/scripts/ios-test-pro.sh" "${root}"; rc=$?
rm -rf "${IOS_TEST_DD}"
exit "${rc}"
