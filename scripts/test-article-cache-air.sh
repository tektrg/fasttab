#!/usr/bin/env bash
# Run the shared article-cache tests (IndieLibKit/IndieArticleCache) on the Air's macOS host:
#   air-run script scripts/test-article-cache-air.sh
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${root}/../IndieLibKit" && swift test --filter IndieArticleCacheTests 2>&1 | tail -40
exit "${PIPESTATUS[0]}"
