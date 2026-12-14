# Run Squeeze without setting up a service

The developer CLI includes Squeeze and SQGI. It serves a demo or your own Squirrel file on loopback. Choose the [Ubuntu service](../deploy/apt.md) for public HTTPS, supervised workers, or updates through APT.

| Download | Start the demo |
| --- | --- |
| [Linux x86-64 AppImage](https://squeeze.ooblerg.xyz/downloads/Squeeze-x86_64.AppImage) | `chmod +x Squeeze-x86_64.AppImage` then `./Squeeze-x86_64.AppImage` |
| [Linux ARM64 AppImage](https://squeeze.ooblerg.xyz/downloads/Squeeze-aarch64.AppImage) | `chmod +x Squeeze-aarch64.AppImage` then `./Squeeze-aarch64.AppImage` |
| [Windows x64 installer](https://squeeze.ooblerg.xyz/downloads/Squeeze-Setup.exe) | Run Setup for your account, then open Squeeze from Start. |

Linux builds target Ubuntu 24.04. On a machine without FUSE, add `--appimage-extract-and-run` immediately after the AppImage filename. The installer leaves your Windows PATH alone. The Windows payload is tested under Wine. The installer has no Authenticode signature.

Open [the demo](http://127.0.0.1:8080/hello/Sam) and press Ctrl+C in the terminal when finished. If the port is busy, run the CLI with `demo --port 0` and use the printed address.

## Run your own app

Save this as `site.nut`.

~~~squirrel
return function(app) {
    app.get("/", { public = true }, @(req) "Hello from my app!\n")
}
~~~

From the folder containing that file, run the command for your platform.

~~~sh
./Squeeze-x86_64.AppImage run site.nut
~~~

~~~powershell
& "$env:LOCALAPPDATA\Squeeze\Squeeze-console.exe" run site.nut
~~~

Open [localhost](http://127.0.0.1:8080/). Try `--help` for available commands. The portable CLI can also create a manifest with `build`.

## Verify and update

Check `version` against the [current release and commit](https://squeeze.ooblerg.xyz/downloads/release.txt). To upgrade, stop the CLI, verify the new file and replace the AppImage or rerun Setup. The publisher rebuilds automatically. Your portable installation changes only when you replace it.

With GnuPG and GNU coreutils, run this in the folder containing your download. Use the exact filename for your platform. Verify the key fingerprint against the [project copy](https://github.com/supercamel/squeeze/blob/main/packaging/ubuntu/archive/key.fingerprint).

~~~sh
(
  set -eu
  file=Squeeze-x86_64.AppImage
  url=https://squeeze.ooblerg.xyz
  curl -fsS "$url/apt/squeeze-archive-keyring.gpg" -o squeeze.gpg
  test "$(gpg --batch --show-keys --with-colons squeeze.gpg | awk -F: '$1=="fpr"{print $10}')" = 4C4D907E620B8E746E9B384777778DC945CD8297
  for name in SHA256SUMS SHA256SUMS.asc release.txt; do
    curl -fsS "$url/downloads/$name" -o "$name"
  done
  gpgv --keyring "$PWD/squeeze.gpg" SHA256SUMS.asc SHA256SUMS
  test -f "$file"
  awk -v file="$file" '$2==file' SHA256SUMS | sha256sum -c -
  sha256sum -c --ignore-missing SHA256SUMS
)
~~~

On Windows, verify the detached signature with GnuPG and compare `Get-FileHash .\Squeeze-Setup.exe` in PowerShell to the installer entry. If a release changes while you download, fetch the files again.

## Package your own app

Use a Linux build host with Python 3, SQGI 0.3.17, `sqgicheck` and `sqgipkg3` on PATH. Install `squashfs-tools` for Linux or NSIS and the MinGW-w64 toolchain for Windows. The packager downloads dependencies into its SDK cache. From a Squeeze checkout, substitute `./tools/squeeze` for `squeeze`.

~~~sh
squeeze package site.nut --name Greetings
squeeze package site.nut --name Greetings --target windows --version 1.0.1
~~~

The default output directory is `dist`. Use `--output DIR` to change it. Linux builds target the host CPU. Windows installers target x64. Run `./dist/Greetings.AppImage --port 8081` or install `dist/Greetings-Setup.exe` on Windows. Each bundle runs the one registration file on loopback and includes the runtime. Keep secrets out of the file. Sibling files, assets and native extensions are excluded. Use [an embedded project](embed.md) for a larger application.
