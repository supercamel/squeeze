# Desktop release host

The [APT release services](../../docs/deploy/apt.md) own the Git mirror, trust anchor and active revision. Leave their timer enabled. The desktop builder consumes the same revision offline. No CI upload, Git binary branch or signing key on the build account is required.

## Provision the SDK

Use a trusted Ubuntu 24.04 SDK workstation with SQGI and sqgipkg3 0.3.17, MinGW-w64, NSIS, squashfs-tools and the sqgipkg3 Linux cross-build prerequisites. Prepare empty runtime trees in a new directory.

Use a clean SDK directory. Point `--sqgi-source` at the checkout matching the installed packager. Obtain the two reviewed [appimagetool binaries](https://github.com/AppImage/appimagetool/releases) in advance. Each target needs its own architecture's binary for offline use.

~~~sh
python3 packaging/portable/build.py prepare build/sdk amd64 --sqgi-source ../sqgi --appimagetool ./appimagetool-x86_64.AppImage
python3 packaging/portable/build.py prepare build/sdk arm64 --appimagetool ./appimagetool-aarch64.AppImage
python3 packaging/portable/build.py prepare build/sdk windows
~~~

Review the generated lock files for each target. `tools/` contains the matching sqgipkg3 resolver, staging engine, installer generator and SQGI license. Include it and both executable `appimagetool-*` files with the runtime trees. The offline builder invokes the engine against those trees with the real manifest and application module. AppImage assembly uses the pinned runtime file. Windows packaging uses the engine's own installer and uninstall rules.

Review the runtime sources, versions and checksums before installing the resulting trees and AppImage runtimes as root-owned, read-only inputs under `/opt/squeeze-release/portable`. Keep the APT build sysroots in `/opt/squeeze-release/{amd64,arm64}`. The APT build also invokes `tools/build-developer.sh /opt/squeeze-release/portable` once per target, producing the optional `squeeze-dev` package. Install the matching archive build, publish, smoke.sh and build-apt.sh scripts in `/usr/local/lib/squeeze-archive` before releasing. The Linux build uses each sysroot's `usr/local` SQGI binaries and library. To change runtime versions, update the smoke test's expected version and test the new trees before replacing either SDK.

The x86-64 release host also needs Python 3, mksquashfs, unsquashfs, qemu-aarch64-static, NSIS with an amd64 stub, 7z and Wine64. To test one target on that host from a clean checkout as an ordinary user, run

~~~sh
python3 packaging/portable/build.py build /opt/squeeze-release/portable amd64 \
    --prefix /opt/squeeze-release/amd64/usr/local --output build/desktop
python3 packaging/portable/smoke.py build/desktop/Squeeze-x86_64.AppImage "$(cat VERSION)"
~~~

## Connect the existing timer

Run as root after reviewing the publisher and unit files. These files are maintained separately from the signed Git releases.

~~~sh
base=/usr/local/lib/squeeze-archive
install -d -o squeeze-archive -g squeeze-archive -m755 /srv/squeeze-archive/downloads
install -m755 packaging/portable/build "$base/portable-build"
install -m755 packaging/portable/publish "$base/portable-publish"
install -m644 packaging/portable/smoke.py "$base/"
install -m644 packaging/portable/*.service packaging/ubuntu/archive/squeeze-archive.service /etc/systemd/system/
systemctl daemon-reload
systemctl start squeeze-build.service
journalctl -u squeeze-portable-build.service -u squeeze-portable-publish.service
~~~

The build has CPU and memory limits and a private network. The publisher alone can sign and change the downloads directory. It keeps versioned directories and switches `current` only after all checks pass. An unchanged revision skips the build. The timer retries failures. If a published version needs correcting, release a new signed tag with a higher version.

Map only the three named artifacts, `SHA256SUMS`, `SHA256SUMS.asc` and `release.txt` under `/downloads/` to `/srv/squeeze-archive/downloads/current/`. Allow GET and HEAD with range support and revalidation. Install the updated archive HTML template only once these routes work. The installer is per-user. AppImages and installers are updated manually by the recipient.
