#!/usr/bin/env bash
# Keep the Android application self-contained without duplicating library sources in Git.
set -euo pipefail
cd "$(dirname "$0")/.."
stage="$PWD/build/android/example"
mkdir -p "$stage"
rm -rf "$stage/src"
install -d "$stage/src/squeeze/src"
install -m644 examples/android/README.md examples/android/sqgipkg.json "$stage/"
install -m644 examples/android/*.nut "$stage/src/"
install -m644 squeeze.nut "$stage/src/squeeze/"
install -m644 src/*.nut "$stage/src/squeeze/src/"
cd "$stage"
if [[ ${1:-} == stage ]]; then exit 0; fi
if [[ ${1:-} == package ]]; then
    archive=squeeze-android-0.1.0-source.tar.gz
    tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --mode=u+rwX,go+rX,go-w \
        -cf - README.md sqgipkg.json src | gzip -n >"../$archive"
    cd ..
    sha256sum "$archive" | tee "$archive.sha256"
    exit 0
fi
command=${1:-build}
if (($#)); then shift; fi
exec sqgipkg "$command" --platform android "$@"
