#!/bin/bash
# Install the reviewed sqgipkg3 runtime trees once, outside each application.
set -euo pipefail
cd "$(dirname "$0")/.."
sdk=${1:?path to the prepared sqgipkg3 SDK}
arch=${SQUEEZE_TARGET:-$(dpkg --print-architecture)}
version=$(cat VERSION)
[[ $arch == amd64 || $arch == arm64 ]]
mkdir -p build
root=$(mktemp -d build/sdk.XXXXXXXX)
trap 'rm -r -- "$root"' EXIT
install -d "$root/DEBIAN" "$root/usr/lib/squeeze-dev" "$root/usr/share/doc/squeeze-dev"
install -m644 packaging/ubuntu/copyright "$root/usr/share/doc/squeeze-dev/"
cp -R "$sdk/$arch" "$sdk/runtime-$arch" "$sdk/windows" "$root/usr/lib/squeeze-dev/"
tools=$root/usr/lib/squeeze-dev/tools
install -d "$tools"
cp -R "$sdk/tools/sqgipkg3_lib" "$sdk/tools/sqgipkg_lib" "$tools/"
install -m644 "$sdk/tools/LICENSE" "$root/usr/share/doc/squeeze-dev/SQGI-LICENSE"
install -m755 "$sdk/appimagetool-$arch" "$root/usr/lib/squeeze-dev/appimagetool-$arch"
chmod -R u+rwX,go+rX,go-w "$root/usr/lib/squeeze-dev"
cat > "$root/DEBIAN/control" <<CONTROL
Package: squeeze-dev
Version: $version
Architecture: $arch
Section: devel
Priority: optional
Maintainer: Squeeze contributors <squeeze@localhost>
Depends: squeeze (= $version), nsis, libglib2.0-bin
Description: Squeeze offline application packaging tools
 Includes preassembled sqgipkg3 runtime trees for Linux and Windows.
CONTROL
dpkg-deb -Zzstd -z5 --threads-max=1 --root-owner-group --build "$root" "build/squeeze-dev_${version}_$arch.deb"
