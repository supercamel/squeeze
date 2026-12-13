#!/usr/bin/env bash
# Build the upstream C API. Cargo, a C++ toolchain, Perl, CMake and libclang are required.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD/build"
source tools/quiche.env
version=$QUICHE_VERSION
mkdir -p "$root"
archive="$root/quiche-$version.crate"
if [[ ! -f "$archive" ]]; then
    curl -fLSs "https://static.crates.io/crates/quiche/quiche-$version.crate" -o "$archive.part"
    mv "$archive.part" "$archive"
fi
echo "$QUICHE_SHA256  $archive" | sha256sum -c
tar -xzf "$archive" -C "$root"
(
    cd "$root/quiche-$version"
    echo "$QUICHE_LOCK_SHA256  Cargo.lock" | sha256sum -c
    cargo build --release --locked --features ffi
)
make QUICHE="$root/quiche-$version"
