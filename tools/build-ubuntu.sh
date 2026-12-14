#!/bin/bash
# Build on Ubuntu 24.04 with the SQGI runtime and development files installed.
set -euo pipefail
cd "$(dirname "$0")/.."
native=$(dpkg --print-architecture)
arch=${SQUEEZE_TARGET:-$native}
version=$(cat VERSION)
out=build/ubuntu-package
if [[ $arch != "$native" ]]; then
    : "${SQUEEZE_SYSROOT:?Cross-compilation needs a target sysroot}"
    out=build/ubuntu-$arch
fi
if [[ -n ${SQUEEZE_SYSROOT:-} ]]; then
    case "$arch" in
        amd64) triple=x86_64-linux-gnu ;;
        arm64) triple=aarch64-linux-gnu ;;
        *) exit 2 ;;
    esac
    sysroot=$(realpath "$SQUEEZE_SYSROOT")
    libs=$sysroot/usr/lib/$triple
    export PKG_CONFIG_LIBDIR="$sysroot/usr/local/lib/pkgconfig:$libs/pkgconfig:$sysroot/usr/share/pkgconfig"
    export PKG_CONFIG_SYSROOT_DIR="$sysroot"
    unset PKG_CONFIG_PATH CPPFLAGS LIBRARY_PATH
    export CXX=$triple-g++
    export CXXFLAGS="-O2 -g --sysroot=$sysroot -Wl,-rpath-link,$libs"
fi
sqgi=$(pkg-config --variable=prefix sqgi)
pkg-config --atleast-version=0.3.17 sqgi
mkdir -p "$out"
root=$(mktemp -d "$out/root.XXXXXXXX")
trap 'rm -r -- "$root"' EXIT
runtime=$root/usr/libexec/squeeze
module=$root/usr/share/sqgi/squeeze
docs=$root/usr/share/doc/squeeze
if [[ $arch != "$native" ]]; then
    # amd64 and arm64 share the same little-endian LP64 introspection
    # layout. Reuse the metadata built from this release's public headers.
    make BUILD="$out" QUICHE= "$out"/{squeeze-config,libsqguard.so,libsqmux.so,libsqfront.so}
    cp build/ubuntu-package/Sq{Guard,Mux,Front}-1.0.typelib "$out/"
else
    make BUILD="$out" QUICHE= service
fi
for exe in "$sqgi"/bin/{sqgi,sqgicheck} "$out"/{squeeze-config,libsqguard.so,libsqmux.so,libsqfront.so}; do
    case "$arch" in
        amd64) expected="X86-64" ;;
        arm64) expected="AArch64" ;;
        *) echo "Unsupported architecture $arch" >&2; exit 1 ;;
    esac
    LC_ALL=C readelf -h "$exe" | grep -q "Machine:.*$expected"
done
install -d "$runtime" "$module/src" "$module/examples/service" "$docs" "$root/DEBIAN" "$root/etc/squeeze"
install -Dm755 tools/squeeze "$root/usr/bin/squeeze"
install -m755 "$sqgi"/bin/{sqgi,sqgicheck} "$runtime"
install -m644 "$(pkg-config --variable=libdir sqgi)/libsqgi.so.1" "$runtime/"
install -m755 "$out"/squeeze-config packaging/ubuntu/{reload,acme} "$runtime/"
install -m644 "$out"/libsq{guard,mux,front}.so "$out"/Sq{Guard,Mux,Front}-1.0.typelib "$runtime/"
install -m644 VERSION squeeze.nut "$module/"
install -m644 src/*.nut src/*.py "$module/src/"
install -d "$module/src/packaging"
install -m644 src/packaging/* "$module/src/packaging/"
install -m644 examples/service/server.nut "$module/examples/service/"
install -m644 docs/deploy/{service,operations,apt}.md README.md PRODUCTION.md packaging/ubuntu/copyright "$docs/"
install -m644 examples/03-apps/proxy/backends.mjs "$docs/"
install -Dm644 packaging/ubuntu/squeeze.service "$root/usr/lib/systemd/system/squeeze.service"
install -m644 packaging/ubuntu/squeeze-acme.{timer,service} "$root/usr/lib/systemd/system/"
sed 's|^ExecStart=.*|& --prepare-only|' packaging/ubuntu/squeeze-acme.service > "$root/usr/lib/systemd/system/squeeze-acme-prepare.service"
install -m755 packaging/ubuntu/{postinst,prerm,postrm} "$root/DEBIAN/"
cat > "$root/DEBIAN/control" <<CONTROL
Package: squeeze
Version: $version
Architecture: $arch
Section: httpd
Priority: optional
Maintainer: Squeeze contributors <squeeze@localhost>
Depends: python3, certbot, adduser, init-system-helpers, systemd, util-linux, libglib2.0-0t64, gir1.2-glib-2.0, libgirepository-1.0-1, glib-networking, libnghttp2-14, libseccomp2, libllvm18, libcairo2, libffi8, libstdc++6, openssl, ca-certificates
Suggests: python3-certbot-dns-cloudflare, python3-certbot-dns-rfc2136
Description: HTTPS front end and Squirrel application server
 Includes a private SQGI runtime, static checker and isolated site builder.
CONTROL
dpkg-deb --threads-max=1 --root-owner-group --build "$root" "build/squeeze_${version}_${arch}.deb"
