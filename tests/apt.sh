#!/usr/bin/env bash
# Verify local signing, APT resolution and download without modifying system sources.
set -euo pipefail
export LC_ALL=C
[[ $# == 1 ]] || { echo "Usage: tests/apt.sh path/to/squeeze.deb" >&2; exit 2; }
root=$(cd "$(dirname "$0")/.." && pwd)
deb=$(realpath "$1")
arch=$(dpkg-deb -f "$deb" Architecture)
dir=$(mktemp -d)
trap 'rm -r -- "$dir"' EXIT
cd "$dir"
"$root/tools/build-apt.sh" --demo "$dir/repo" "$deb"
suite=$dir/repo/dists/noble
key=$dir/repo/squeeze-archive-keyring.gpg
mkdir -p lists/partial archives/partial
touch status
echo "deb [arch=$arch signed-by=$key] file:$dir/repo noble main" >squeeze.list
apt_local() {
    apt-get -o APT::Architecture="$arch" -o Dir::Etc::sourcelist="$dir/squeeze.list" -o Dir::Etc::sourceparts=- \
        -o Dir::State::lists="$dir/lists" -o Dir::State::status="$dir/status" \
        -o Dir::Cache="$dir" -o Dir::Cache::archives="$dir/archives" \
        -o APT::Update::Error-Mode=any -o Acquire::Languages=none "$@"
}
apt_local update
apt_local download "squeeze:$arch=$(dpkg-deb -f "$deb" Version)"
cmp "$deb" ./squeeze_*.deb
sed -i 's/^Origin: Squeeze$/Origin: Changed/' "$suite/InRelease"
if apt_local update >rejected.log 2>&1; then
    echo 'APT accepted modified release metadata' >&2
    exit 1
fi
grep -Eq 'BADSIG|invalid signature|signatures were invalid' rejected.log || { cat rejected.log; exit 1; }
echo 'PASS signed APT download and rejection of changed metadata'
