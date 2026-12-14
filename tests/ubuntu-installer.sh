#!/usr/bin/env bash
# Run as a sudo user in a fresh Noble VM. Optionally supply an installer to stage.
set -euo pipefail
[[ ${1:-} == --disposable-vm && $(systemd-detect-virt --vm) =~ ^(kvm|qemu)$ ]]
[[ ! -e /usr/bin/squeeze && ! -e /etc/squeeze/server.nut ]]
export LC_ALL=C
work=$(mktemp -d)
list=/etc/apt/sources.list.d/squeeze-test-unrelated.list
cache=/var/lib/apt/lists/squeeze-test-unrelated_Packages
[[ ! -e "$list" && ! -e "$cache" ]]
trap 'sudo rm -f "$list" "$cache"; rm -r -- "$work"' EXIT
chmod 755 "$work"
mkdir -p "$work/dists/noble"
curl -fsS https://squeeze.ooblerg.xyz/apt/dists/noble/InRelease -o "$work/dists/noble/InRelease"
# Model an unrelated source whose signing key is missing.
echo "deb [signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] file:$work noble main" |
    sudo tee "$list" >/dev/null
if sudo apt-get -o Dir::Etc::sourcelist="$list" -o Dir::Etc::sourceparts=- \
        -o APT::Get::List-Cleanup=false -o APT::Update::Error-Mode=any update >"$work/update" 2>&1; then
    echo 'Expected APT to reject the unrelated repository' >&2
    exit 1
fi
grep NO_PUBKEY "$work/update"
sudo touch "$cache"
if [[ -n ${2:-} ]]; then
    sh "$2"
else
    bash -o pipefail -c 'curl -fsS https://squeeze.ooblerg.xyz/install.sh | sh'
fi
[[ -f "$cache" && -s "$list" ]]
[[ $(dpkg-query -W -f='${Status}' squeeze) == 'install ok installed' ]]
[[ $(command -v squeeze) == /usr/bin/squeeze ]]
squeeze --version
[[ $(squeeze --version) == "$(squeeze version)" ]]
[[ $(systemctl is-active squeeze.service) == inactive ]]
[[ $(systemctl is-enabled squeeze.service) == disabled ]]
echo 'PASS Squeeze installed with a broken third-party APT source'
