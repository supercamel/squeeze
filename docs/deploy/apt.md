# Install Squeeze with APT

[The Squeeze archive](https://squeeze.ooblerg.xyz/) serves Ubuntu 24.04 LTS packages for x86-64 (`amd64`) and AArch64 (`arm64`). Squeeze itself handles the HTTPS downloads.

## Install in one command

~~~sh
bash -o pipefail -c 'curl -fsS https://squeeze.ooblerg.xyz/install.sh | sh'
~~~

[Read the installer](https://squeeze.ooblerg.xyz/install.sh) before running it. It checks the Ubuntu release, processor architecture and signing key file, then adds a scoped APT source and installs Squeeze. It needs `curl` and administrator privileges. Repeating the command installs the latest published version. A new installation leaves the service disabled.

Run `squeeze --version` to verify the installation. On a standard Noble system the installer refreshes only Squeeze and Ubuntu, so an unrelated repository with a missing signing key won’t block installation. Other repositories keep their cached indexes.

To try it with a local application on port 8081, run `sudo squeeze init` and accept the defaults, then run `sudo squeeze enable`. See the [setup guide](service.md#try-it-on-loopback) to check the result.

## Install desktop packaging tools

Run `sudo apt install squeeze-dev` on a build machine with this repository enabled. Both architectures include a prepared native Linux AppImage runtime and the Windows x64 runtime from sqgipkg3. The package installs NSIS and squashfs-tools. A server that only hosts applications needs just `squeeze`. See [the project walkthrough](../start/project.md).

## Add the Ubuntu repository manually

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
  for source in /etc/apt/sources.list.d/squeeze.list /etc/apt/sources.list.d/ubuntu.sources; do
    [ -s "$source" ] || continue
    sudo apt-get -o Dir::Etc::sourcelist="$source" -o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=false -o APT::Update::Error-Mode=any update
  done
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

Ooblerg checks GitHub for new signed source tags every 15 minutes. The server has two Ubuntu 24.04 development environments with pinned SQGI 0.3.17 runtimes, one for each CPU architecture. It builds the native components and assembles both packages itself. GitHub holds the project source. The server stores the resulting files in `/srv/squeeze-archive`.

1. The `squeeze-build` account verifies the tag against a pinned public key and checks that its commit belongs to `main`. It extracts that commit into a temporary directory, builds for amd64, then cross-compiles for arm64. The compiler runs one job at a time with CPU and memory limits. A smoke test runs against the unpacked native package.
2. A separate `squeeze-archive` account checks the signed tag, versions and package architectures again. Its signing service runs without network access. It keeps older package versions, signs both APT indexes, checks the signatures and compares the published files with the inputs.
3. The publisher moves one symlink to activate the complete directory. A failure before this step leaves the previous archive in service. No listener restart is required. Publishing a package never installs it on client systems.

For diagnostics, run `systemctl list-timers squeeze-build.timer` and `journalctl -u squeeze-build.service -u squeeze-archive.service` on the host. Administrators can retry a check with `systemctl start squeeze-build.service`. The signing job is triggered automatically on success. Maintain the toolchains, pinned trust anchor and signing account separately from the source checkout. Back up the signing key offline and plan its rotation before expiry.

## How desktop releases follow APT

After a successful archive check, `squeeze-portable-build.service` exports the active release commit from the local Git mirror. It runs offline with the build account and pre-provisioned sqgipkg3 runtime trees. Each release assembles new AppImages with the same SQGI 0.3.17 runtimes as APT and rebuilds the per-user NSIS installer. Native x86-64, QEMU ARM64 and the extracted Windows launcher under Wine must each pass version, help, manifest and loopback HTTP checks.

The isolated `squeeze-portable-publish.service` compares the revision with the active APT release, signs the SHA-256 list including the version and commit, verifies the signature and atomically switches the downloads directory. Failed builds leave the previous desktop set active. The next timer run retries. APT publication completes independently.

For setup and logs see the [release host instructions](https://github.com/supercamel/squeeze/blob/main/packaging/portable/README.md). [Download and verify the developer CLI](../start/portable.md).
