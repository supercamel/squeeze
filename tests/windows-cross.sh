#!/usr/bin/env bash
# Build the runtime with the same MinGW SDK as the Windows bindings.
set -euo pipefail
cd "$(dirname "$0")/.."
engine=$(realpath "${1:?supply the SQGI source directory}")
export SQGI_WINDOWS_SYSROOT="$PWD/build/windows-sdk"
python3 - "$engine" "$SQGI_WINDOWS_SYSROOT" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, str(Path(sys.argv[1]) / "tools/sqgipkg_lib/windows"))
import ooblerg
ooblerg.prepare(dict(root=sys.argv[2], cache="build/windows-cache",
    repository="https://ooblerg.xyz/v1", download=True, refresh=False,
    packages=["glib", "glib-introspection", "libgirepository-1.0", "libffi",
              "cairo", "nghttp2", "glib-networking"], build_packages=[]))
PY
prefix="$SQGI_WINDOWS_SYSROOT/mingw64"
cmake -S "$engine" -B build/windows-engine -G Ninja -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_TOOLCHAIN_FILE="$engine/tools/mingw/toolchain_mingw64.cmake" \
    -DSQ_ENABLE_JIT=OFF -DSQGI_ENABLE_KERNELS=OFF
cmake --build build/windows-engine --parallel 4 --target sqgi-bin
# GI scans the host bridge. The Windows typelibs use the DLL names.
make build/windows/SqWin-1.0.typelib build/windows/SqMux-1.0.gir
export PKG_CONFIG_SYSROOT_DIR="$SQGI_WINDOWS_SYSROOT"
export PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig:$prefix/share/pkgconfig"
make WIN_CXX="x86_64-w64-mingw32-g++ -isystem $prefix/include" \
    build/windows/libsqwin.dll build/windows/libsqmux.dll
g-ir-compiler --shared-library=libsqmux.dll build/windows/SqMux-1.0.gir \
    -o build/windows/SqMux-1.0.typelib
x86_64-w64-mingw32-g++ -std=c++17 -O2 -Wall -Wextra -Werror -static \
    tests/windows-container.cpp -o build/windows/container-test.exe -luserenv -ladvapi32
mkdir -p build/windows/runtime
cp build/windows-engine/sqgi.exe "$prefix"/bin/*.dll "$prefix"/bin/gspawn-win64-helper*.exe build/windows/runtime/
cp -r "$prefix/lib/girepository-1.0" "$prefix/lib/gio/modules" build/windows/runtime/
