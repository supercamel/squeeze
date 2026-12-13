#!/usr/bin/env bash
# Build a project-local GIO module. Never install OpenSSL into the host.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
python3 -c 'from OpenSSL import SSL; assert hasattr(SSL.Connection, "get_group_name")' || {
    echo "Install tests/hybrid-requirements.txt in your test environment" >&2
    exit 1
}
cache="$root/build/hybrid"
mkdir -p "$cache"
tmp=$(mktemp -d "$cache/work.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
ssl=3.5.10
net=2.80.1
fetch() {
    local url="$1" digest="$2" archive="$cache/${1##*/}"
    if [[ ! -f "$archive" ]]; then
        curl --proto '=https' --proto-redir '=https' -fsSL --retry 2 "$url" -o "$tmp/download"
        echo "$digest  $tmp/download" | sha256sum -c
        mv "$tmp/download" "$archive"
    fi
    echo "$digest  $archive" | sha256sum -c
    tar -xf "$archive" -C "$tmp"
}
fetch "https://github.com/openssl/openssl/releases/download/openssl-$ssl/openssl-$ssl.tar.gz" \
    809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03
fetch "https://download.gnome.org/sources/glib-networking/${net%.*}/glib-networking-$net.tar.xz" \
    b80e2874157cd55071f1b6710fa0b911d5ac5de106a9ee2a4c9c7bee61782f8e
jobs=${JOBS:-$(nproc)}
export CFLAGS="-O2 -fstack-protector-strong -D_FORTIFY_SOURCE=3 -fPIC"
export LDFLAGS="-Wl,-z,relro,-z,now,-z,noexecstack,-z,defs,--exclude-libs,ALL"
(
    cd "$tmp/openssl-$ssl"
    ./Configure no-shared no-module no-engine no-tests --prefix="$tmp/ssl" --openssldir=/etc/ssl --libdir=lib
    make -j"$jobs" build_libs
    make -j"$jobs" install_dev
)
export PKG_CONFIG_PATH="$tmp/ssl/lib/pkgconfig"
[[ $(pkg-config --modversion openssl) == "$ssl" ]]
meson setup "$tmp/net" "$tmp/glib-networking-$net" --buildtype=release \
    -Dgnutls=disabled -Dopenssl=enabled -Dgnome_proxy=disabled -Dlibproxy=disabled
ninja -j "$jobs" -C "$tmp/net" tls/openssl/libgioopenssl.so
lib="$tmp/net/tls/openssl/libgioopenssl.so"
tests/elf.sh "$lib"
if readelf -dW "$lib" | grep -E 'NEEDED.*lib(ssl|crypto)\.'; then
    echo "Unexpected dependency on a host OpenSSL shared library" >&2
    exit 1
fi
# Publish only after GIO and an independent TLS client agree on the group.
export GI_TYPELIB_PATH="$root/build${GI_TYPELIB_PATH:+:$GI_TYPELIB_PATH}"
export LD_LIBRARY_PATH="$root/build${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
if [[ ! -f build/SqMux-1.0.typelib ]]; then export SQUEEZE_HTTP1_ONLY=1; fi
unset GIO_EXTRA_MODULES G_TLS_OPENSSL_CURVE_LIST
GIO_MODULE_DIR="$(dirname "$lib")" GIO_USE_TLS=openssl SQUEEZE_TLS=hybrid \
    SQUEEZE_REQUIRE_HYBRID=1 python3 tests/tls_groups.py
mkdir -p build/gio build/licenses
cp "$tmp/openssl-$ssl/LICENSE.txt" build/licenses/OpenSSL.txt
cp "$tmp/glib-networking-$net/COPYING" build/licenses/glib-networking.txt
mv "$lib" build/gio/libgioopenssl.so
echo "Installed GIO OpenSSL $ssl for tools/run-sqgi"
