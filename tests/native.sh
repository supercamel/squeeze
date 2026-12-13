#!/usr/bin/env bash
# Build these standalone executables separately so sanitizer runtimes never
# need to be loaded into the user's SQGI interpreter.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
export LD_LIBRARY_PATH="$PWD/build${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
flags=(-std=c++17 -Wall -Wextra -D_GLIBCXX_ASSERTIONS)
bridge=(-Lbuild -lsqmux)
suffix=""
if [[ ${1:-} != --sanitize ]]; then ./tests/elf.sh; fi
if [[ ${1:-} == --sanitize ]]; then
    suffix="-sanitized"
    flags+=(-O1 -g -fno-omit-frame-pointer -no-pie -fsanitize=address,undefined -fno-sanitize-recover=all)
    bridge=(native/session.cpp native/http2.cpp)
fi
for name in codec session; do
    exe="build/test-$name$suffix"
    "${CXX:-c++}" "${flags[@]}" "tests/$name.cpp" "${bridge[@]}" -o "$exe" \
        $(pkg-config --cflags --libs gio-2.0 libnghttp2)
    "$exe"
done
