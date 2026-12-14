# Run Squeeze without setting up a service

The developer CLI includes Squeeze and SQGI. It serves a demo or your own Squirrel file on loopback. Choose the [Ubuntu service](../deploy/apt.md) for public HTTPS, supervised workers, or updates through APT.

| Download | Start the demo |
| --- | --- |
| [Linux x86-64 AppImage](https://squeeze.ooblerg.xyz/downloads/Squeeze-x86_64.AppImage) | `chmod +x Squeeze-x86_64.AppImage` then `./Squeeze-x86_64.AppImage` |
| [Linux ARM64 AppImage](https://squeeze.ooblerg.xyz/downloads/Squeeze-aarch64.AppImage) | `chmod +x Squeeze-aarch64.AppImage` then `./Squeeze-aarch64.AppImage` |
| [Windows x64 installer](https://squeeze.ooblerg.xyz/downloads/Squeeze-Setup.exe) | Run Setup for your account, then open Squeeze from Start. |

Linux builds target Ubuntu 24.04. On a machine without FUSE, add `--appimage-extract-and-run` immediately after the AppImage filename. The installer leaves your Windows PATH alone. The Windows payload is tested under Wine. The installer has no Authenticode signature.

Open [the demo](http://127.0.0.1:8080/hello/Sam) and press Ctrl+C in the terminal when finished. If the port is busy, run the CLI with `demo --port 0` and use the printed address.

## Use the same commands as the tutorials

On Ubuntu with APT, `squeeze` is already on PATH. For the portable downloads, create a shortcut in your current terminal before changing directories.

~~~sh
# Linux, from the folder containing the executable AppImage
alias squeeze="$PWD/Squeeze-$(uname -m).AppImage"
~~~

~~~powershell
Set-Alias squeeze "$env:LOCALAPPDATA\Squeeze\Squeeze-console.exe"
~~~

Try [your first project](project.md) or run the single file below.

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

On Ubuntu 24.04 with the [APT repository](../deploy/apt.md) configured, run `sudo apt install squeeze-dev`. The package includes prepared sqgipkg3 runtimes and installs the tools for both targets. Packaging works offline after installation.

~~~sh
# Inside a generated project
squeeze package
squeeze package --target windows

# Or package one registration file
squeeze package site.nut --name Greetings --version 1.0.1
~~~

The default output directory is `dist`. Use `--output DIR` to change it. Linux builds target the host CPU. Windows installers target x64. The packaged app listens on loopback, accepts `--port N` and includes its runtime. A project includes the files declared in `squeeze.json`. An explicit script packages just that script. Keep secrets out of both.

### Customize a desktop package

`squeeze new` writes a standard version 3 `sqgipkg.json`. Set your own application `id` before publishing. Change the package name, version, Linux desktop categories or Windows shortcut settings there. Command-line `--name` and `--version` override the manifest for one build. Older projects without this file still use the values in `squeeze.json`.

Keep your routes in `site.nut`. The desktop entry point `main.nut` starts a loopback listener and prints the local URL. `squeeze package` checks the scripts with `sqgicheck` and generates the build's asset list from `site.nut` and the explicit `dependencies` in `squeeze.json`. It leaves your source files untouched. Additional installed Squirrel libraries can go in `modules` alongside `"squeeze"`. Native dependencies need a full SDK.

### Use the full sqgipkg3 toolchain

For cross builds, install SQGI 0.3.17 or later with `sqgicheck`, `sqgipkg3` and the [platform build tools](https://github.com/supercamel/sqgi/blob/master/docs/packaging/sqgipkg3.md). Run the following in your project to build for Linux x86-64. Use `aarch64` for ARM64.

~~~sh
squeeze package --arch x86_64 --write-lock
squeeze package --arch x86_64 --locked
~~~

Commit `sqgipkg.lock.json` to pin resolved packages. Keep the required archives available for future builds. Use separate output directories with `--output` when building for multiple Linux architectures. Use `--refresh` to update the Ooblerg catalogue. Refresh and lock options select the full packager. For offline desktop builds, use `squeeze-dev` with `squeeze package --offline`.

With the Squeeze module installed for SQGI you can also run `sqgipkg3 explain --json -p linux` or `sqgipkg3 build -p windows` directly. The direct commands read `assets` from `sqgipkg.json`, so list extra files there when using that workflow.

For an app that controls its own event loop see [embedding](embed.md). On [Android](../guides/gtk.md#android), run the server inside your app and stop it when the app shuts down.
