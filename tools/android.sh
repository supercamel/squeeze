#!/usr/bin/env bash
# Build an independent consumer of the published Android module.
set -euo pipefail
cd "$(dirname "$0")/.."
project="$PWD/build/android/consumer"
mkdir -p "$project/src"
install -m644 examples/android/sqgipkg.json "$project/"
install -m644 examples/android/src/*.nut "$project/src/"
cd "$project"
command=${1:-build}
if (($#)); then shift; fi
exec sqgipkg3 "$command" --platform android "$@"
