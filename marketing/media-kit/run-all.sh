#!/usr/bin/env bash
# Whole media kit: shoot on the Air, render on the VM.   ./run-all.sh [--dmg FastTab-1.7.0.dmg]
set -euo pipefail
cd "$(dirname "$0")"
./shoot.sh "$@" all
./render.sh all
