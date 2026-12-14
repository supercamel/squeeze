# Install Squeeze with APT

[The Squeeze archive](https://squeeze.ooblerg.xyz/) serves Ubuntu 24.04 LTS packages for x86-64 (`amd64`) and AArch64 (`arm64`). Squeeze itself handles the HTTPS downloads.

## Add the Ubuntu repository

Check the signing key against the fingerprint below before trusting the archive. Use a terminal with `curl` and `gpg` installed.

~~~sh
(
  set -eu
  key=$(mktemp)
  trap 'rm -f "$key"' EXIT
  repo=https://squeeze.ooblerg.xyz/apt
  curl -fsS "$repo/squeeze-archive-keyring.gpg" -o "$key"
  expected=4C4D907E620B8E746E9B384777778DC945CD8297
  actual=$(gpg --batch --show-keys --with-colons "$key" | awk -F: '$1=="fpr"{print $10}')
  [ "$actual" = "$expected" ] || { echo 'Signing key mismatch' >&2; exit 1; }
  sudo install -m 0644 "$key" /etc/apt/keyrings/squeeze.gpg
  echo "deb [signed-by=/etc/apt/keyrings/squeeze.gpg] $repo noble main" |
    sudo tee /etc/apt/sources.list.d/squeeze.list
  sudo apt update
  sudo apt install squeeze
)
~~~

If you previously installed from the local demo repository, replace its source and disposable key with the above ones. Continue with the [setup wizard](service.md#try-it-on-loopback). Future versions are available through normal APT updates. See the [operations guide](operations.md#upgrade-and-rollback) before changing a running server.

The remaining instructions are for maintainers and local verification.

## Prepare a local archive

[Build the Ubuntu package](service.md#build-the-package) for the target CPU. On the build machine install the archive tools and run these commands from the checkout.

~~~sh
sudo apt install apt-utils dpkg-dev gnupg
deb=build/squeeze_$(cat VERSION)_$(dpkg --print-architecture).deb
tests/apt.sh "$deb"
tools/build-apt.sh --demo build/apt "$deb"
tar -C build -czf build/squeeze-apt.tar.gz apt
~~~

Choose a new output directory for each run. The builder generates a disposable signing key valid for 14 days, checks both signatures, prints the fingerprint and deletes the private key. The test downloads the package using isolated APT lists, compares it byte for byte and checks that APT rejects modified metadata. A new demo build has a different key.

## Install from the local directory

Copy the archive through a trusted channel to a clean test guest with Ubuntu package sources available for dependencies. Check the fingerprint against the build output before trusting the key. Start with an unused `/srv/apt` directory.

~~~sh
sudo tar -C /srv -xzf squeeze-apt.tar.gz
gpg --show-keys --fingerprint /srv/apt/squeeze-archive-keyring.gpg
~~~

Scope the key to this source. Ubuntu still verifies its own dependencies with its usual keys.

~~~sh
sudo install -m 0644 /srv/apt/squeeze-archive-keyring.gpg /etc/apt/keyrings/squeeze.gpg
echo 'deb [signed-by=/etc/apt/keyrings/squeeze.gpg] file:/srv/apt noble main' |
  sudo tee /etc/apt/sources.list.d/squeeze.list
sudo apt update
apt-cache policy squeeze
sudo apt install squeeze
squeeze version
~~~

Continue with [interactive setup](service.md#try-it-on-loopback). To retire the disposable repository remove its `squeeze.list` and scoped `squeeze.gpg` files and run `sudo apt update`. This leaves the installed package in place.

## Prepare a release

The base URL is `https://squeeze.ooblerg.xyz/apt`. The following command prepares a set of files locally.

A release needs a stable signing key, a separately authenticated fingerprint, and a new version number for each distinct package build. Keep the private key on the signing machine. Pass the full 40-character OpenPGP fingerprint in place of `--demo` and supply one or more built packages. Include previous packages when supporting downgrades.

~~~sh
tools/build-apt.sh "$SIGNING_FINGERPRINT" build/release-apt build/squeeze_*.deb
~~~

Only the public key, `dists/` and `pool/` belong on the web host. The builder indexes the supplied arm64 and amd64 packages separately. Stage the complete tree, keep old pool files available during updates and verify HTTPS and both signatures. Keep the demo key and archive local.

## Automatic releases

The Ubuntu archive follows signed version tags, such as `v0.2.0`. Work on `main` can continue between releases. The publisher requires a matching `VERSION`, a tag pointing into the history of `main`, and the [pinned signing fingerprint](../../packaging/ubuntu/archive/key.fingerprint). Each version must be greater than the current one. Fix a published package by incrementing its version.

The ARM64 build workstation runs `squeeze-release.timer` in the user session. Every 15 minutes it checks the Git tags, exports a clean source tree, builds natively for ARM64 and cross-compiles for x86-64. It runs local package and APT tests, retains earlier packages for downgrades and signs the APT metadata and a separate `apt-noble` Git commit. The service needs the workstation online with its user manager running and Git push access available. Check `journalctl --user -u squeeze-release.service` if a tag has yet to appear.

The web host runs `squeeze-archive.timer` every ten minutes. It fetches the public package branch, verifies the Git signature against a separately provisioned key and requires a descendant of the current commit. It checks the APT signatures, both package indexes and package checksums, then runs the amd64 package checks in a temporary directory. The final step switches a directory symlink atomically. The website and APT metadata change together without restarting the listeners. Check `journalctl -u squeeze-archive.service` on the host. A failed update leaves the previous snapshot available.

This process publishes packages. It leaves installation and restart decisions with each system administrator. Keep the signing key backed up separately, monitor its expiry and provision a replacement trust anchor on the server and clients before rotating the key.
