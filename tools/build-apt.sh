#!/usr/bin/env bash
# Make a complete offline repository. Nothing is uploaded or installed.
set -euo pipefail
export LC_ALL=C
umask 022
if (( $# < 3 )); then
    echo "Usage: $0 --demo|SIGNING_FINGERPRINT NEW_DIRECTORY PACKAGE.deb [...]" >&2
    exit 2
fi
key=$1
dest=$(realpath -m "$2")
shift 2
[[ ! -e "$dest" && ! -L "$dest" ]] || { echo "Choose a new output directory" >&2; exit 2; }
mkdir -p "$(dirname "$dest")"
work=$(mktemp -d "$(dirname "$dest")/.apt-build.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
if [[ $key == --demo ]]; then
    export GNUPGHOME=$work/signing
    mkdir -m 700 "$GNUPGHOME"
    gpg --batch --pinentry-mode loopback --passphrase '' --quick-gen-key \
        'Squeeze disposable local test archive' rsa3072 sign 14d
    key=$(gpg --batch --with-colons --list-keys | awk -F: '$1=="fpr" && !key {print $10; key=1}')
elif ! [[ $key =~ ^[0-9a-fA-F]{40}$ ]]; then
    echo "Expected the full signing key fingerprint or --demo" >&2
    exit 2
fi
root=$work/repo
pool=pool/main/s/squeeze
mkdir -p "$root/$pool"
declare -A arches
for deb in "$@"; do
    package=$(dpkg-deb -f "$deb" Package)
    [[ $package == squeeze || $package == squeeze-dev ]] || exit 2
    arch=$(dpkg-deb -f "$deb" Architecture)
    version=$(dpkg-deb -f "$deb" Version)
    [[ $arch == amd64 || $arch == arm64 ]] || exit 2
    file=$root/$pool/${package}_${version}_${arch}.deb
    [[ ! -e $file ]] || { echo "Duplicate package version" >&2; exit 2; }
    install -m644 "$deb" "$file"
    arches[$arch]=1
done
cd "$root"
suite=dists/noble
for arch in "${!arches[@]}"; do
    binary=$suite/main/binary-$arch
    mkdir -p "$binary"
    dpkg-scanpackages -m -a "$arch" pool /dev/null >"$binary/Packages"
    grep -qx "Architecture: $arch" "$binary/Packages"
    gzip -9nc "$binary/Packages" >"$binary/Packages.gz"
done
apt-ftparchive \
    -o APT::FTPArchive::Release::Origin=Squeeze \
    -o APT::FTPArchive::Release::Label=Squeeze \
    -o APT::FTPArchive::Release::Suite=noble \
    -o APT::FTPArchive::Release::Codename=noble \
    -o APT::FTPArchive::Release::Architectures="${!arches[*]}" \
    -o APT::FTPArchive::Release::Components=main release "$suite" >"$work/Release"
mv "$work/Release" "$suite/"
gpg --batch --export-options export-minimal --export "$key" >squeeze-archive-keyring.gpg
gpg --batch -u "$key" --digest-algo SHA256 --clearsign -o "$suite/InRelease" "$suite/Release"
gpg --batch -u "$key" --digest-algo SHA256 --armor --detach-sign -o "$suite/Release.gpg" "$suite/Release"
gpgv --keyring "$root/squeeze-archive-keyring.gpg" "$suite/InRelease"
gpgv --keyring "$root/squeeze-archive-keyring.gpg" "$suite/Release.gpg" "$suite/Release"
if [[ ${GNUPGHOME:-} == "$work/signing" ]]; then gpgconf --kill gpg-agent; fi
cd "$work"
mv -T "$root" "$dest"
echo "Archive $dest"
echo "Key fingerprint $key"
