#!/usr/bin/env bash
# Called by the Ooblerg custom recipe from a pinned Squeeze source checkout.
set -euo pipefail
cd "$(dirname "$0")/.."
target=${1:?expected target triple}
prefix=${2:?expected package prefix}
: "${DESTDIR:?set DESTDIR to an empty staging directory}"
case "$target:$prefix" in
    x86_64-linux-gnu:/usr|aarch64-linux-gnu:/usr|x86_64-w64-mingw32:/mingw64) ;;
    *) echo "Unsupported Ooblerg target or prefix" >&2; exit 2 ;;
esac
root=$DESTDIR$prefix
out=build/ooblerg-$target
gir=$root/share/gir-1.0
typelib=$root/lib/girepository-1.0
module=$root/share/sqgi/squeeze
install -d "$module/src" "$root/share/doc/squeeze" "$typelib" "$gir"
install -Dm644 examples/service/server.nut "$module/examples/service/server.nut"
install -m644 VERSION squeeze.nut "$module/"
install -m644 src/*.nut src/*.py "$module/src/"
install -d "$module/src/packaging"
install -m644 src/packaging/* "$module/src/packaging/"
install -m644 README.md REFERENCE.md PRODUCTION.md LIMITS.md SECURITY-REGRESSIONS.md "$root/share/doc/squeeze/"
demos=$root/share/doc/squeeze/examples
install -d "$demos/embedded"
install -m644 examples/01-basics/hello.nut "$demos/site.nut"
install -m644 examples/03-apps/embedded/{main.nut,sqgipkg.json} "$demos/embedded/"
if [[ $target == x86_64-w64-mingw32 ]]; then
    # Generate the fixed-width interface metadata with native tools. Only
    # the target compiler sees the MinGW headers and libraries.
    host=$out/host
    env -i PATH=/usr/bin:/bin LC_ALL=C.UTF-8 \
        PKG_CONFIG_PATH="${SQUEEZE_HOST_PKG_CONFIG_PATH:-}" \
        make BUILD="$host" QUICHE= "$host/SqMux-1.0.gir"
    env -i PATH=/usr/bin:/bin LC_ALL=C.UTF-8 make WIN_BUILD="$host" "$host/SqWin-1.0.gir"
    make WIN_BUILD="$out" WIN_CXX="${CXX:-x86_64-w64-mingw32-g++}" WIN_QUICHE= \
        "$out/libsqwin.dll" "$out/libsqmux.dll"
    install -d "$root/bin"
    install -m644 tools/squeeze.cmd "$root/bin/"
    for part in win mux; do
        name=Sq${part^}-1.0
        dll=libsq$part.dll
        install -m755 "$out/$dll" "$root/bin/"
        sed "s/shared-library=\"libsq$part.so\"/shared-library=\"$dll\"/" "$host/$name.gir" >"$gir/$name.gir"
        /usr/bin/g-ir-compiler --shared-library="$dll" "$gir/$name.gir" -o "$typelib/$name.typelib"
    done
else
    install -Dm755 tools/squeeze "$root/bin/squeeze"
    scanner=g-ir-scanner
    if [[ -n ${OOBLERG_ARM64_HELPERS:-} ]]; then scanner=$OOBLERG_ARM64_HELPERS/arm64-scanner; fi
    make BUILD="$out" QUICHE= GI_SCANNER="$scanner" CXXFLAGS="${CXXFLAGS:-} -O2" all guard
    install -m755 "$out"/libsq{mux,guard}.so "$root/lib/"
    install -m644 "$out"/Sq{Mux,Guard}-1.0.gir "$gir/"
    install -m644 "$out"/Sq{Mux,Guard}-1.0.typelib "$typelib/"
fi
