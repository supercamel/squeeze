"""Build a standalone, loopback-only registration with sqgipkg3 on Linux."""
import argparse
import json
import platform
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PACKAGES = ["libglib2.0-0t64", "libgirepository-1.0-1", "libffi8", "libcairo2",
            "libllvm18", "libstdc++6", "libgcc-s1", "gir1.2-glib-2.0"]


def scaffold(work, name, version, assets):
    config = {
        "schema_version": 3, "name": name, "id": "xyz.ooblerg." + name.lower(),
        "version": version, "entry": "main.nut", "assets": assets,
        "targets": {
            "linux": {"arches": ["aarch64", "x86_64"], "baseline": "ubuntu-24.04",
                      "desktop": {"terminal": True, "categories": ["Development"]},
                      "deb_packages": PACKAGES},
            "windows": {"format": "installer", "console": True,
                        "installer": {"desktop_shortcut": False, "start_menu_shortcut": True}},
        },
    }
    (work / "sqgipkg.json").write_text(json.dumps(config))


def bundle(destination):
    src = destination / "src"
    src.mkdir(parents=True)
    for path in [ROOT / "VERSION", ROOT / "squeeze.nut", *ROOT.glob("src/*.nut"),
                 ROOT / "src/package.py"]:
        shutil.copyfile(path, destination / path.relative_to(ROOT))


def runtime(image):
    # Keep the type-2 runtime from the packager while replacing the SquashFS.
    with image.open("rb") as stream:
        data = stream.read(4 << 20)
    index = data.find(b"hsqs")
    while index >= 0 and data[index + 28:index + 32] != b"\x04\0\0\0":
        index = data.find(b"hsqs", index + 1)
    if index < 1 or data[8:11] != b"AI\x02":
        raise ValueError("expected a type-2 AppImage")
    return data[:index]


def appimage(stub, tree, output, prefix):
    # The prebuilt Linux SQGI in the catalogue predates Squeeze's array API.
    binaries = prefix / "bin"
    library = prefix / "lib/libsqgi.so.1"
    if (prefix / "squeeze/sqgicheck").is_file():  # Ubuntu private runtime
        binaries = prefix / "squeeze"
        library = binaries / "libsqgi.so.1"
    for binary in ("sqgi", "sqgicheck"):
        shutil.copy(binaries / binary, tree / "usr/bin")
    lib = tree / "usr/lib"
    # The Debian SDK also contains three extra copies of this same library.
    if (lib / "libLLVM.so.18.1").exists():
        shutil.rmtree(lib / "llvm-18", ignore_errors=True)
        (lib / "libLLVM-18.so").unlink(missing_ok=True)
    for path in lib.glob("libsqgi.so*"):
        path.unlink()
    shutil.copyfile(library, lib / "libsqgi.so.1")
    launcher = tree / "AppRun"
    launcher.write_text(launcher.read_text().replace(
        'exec "${HERE}/usr/bin/sqgi"', 'export PATH="${HERE}/usr/bin:$PATH"\nexec "${HERE}/usr/bin/sqgi"'))
    filesystem = tree.parent / "image.squashfs"
    subprocess.run(["mksquashfs", tree, filesystem, "-noappend",
                    "-comp", "zstd", "-Xcompression-level", "5", "-processors", "1", "-mem", "64M", "-no-progress",
                    "-all-root", "-quiet"], check=True)
    with output.open("wb") as stream, filesystem.open("rb") as data:
        stream.write(stub)
        shutil.copyfileobj(data, stream)
    output.chmod(0o755)


def main():
    parser = argparse.ArgumentParser(prog="squeeze package")
    parser.add_argument("app", type=Path)
    parser.add_argument("--name", required=True)
    parser.add_argument("--version", default="1.0.0")
    parser.add_argument("--target", choices=("linux", "windows"), default="linux")
    parser.add_argument("--output", type=Path, default=Path("dist"))
    args = parser.parse_args()
    if not re.fullmatch("[A-Za-z][A-Za-z0-9]{0,39}", args.name) or args.name.lower() == "squeeze":
        parser.error("choose a unique application name with letters and digits, starting with a letter")
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", args.version):
        parser.error("use a version such as 1.0.0")
    if args.app.suffix != ".nut" or not args.app.is_file():
        parser.error("expected a .nut application")
    linux = args.target == "linux"
    for tool in ["sqgipkg3", "sqgicheck", "mksquashfs" if linux else "makensis"]:
        if not shutil.which(tool):
            parser.error(f"install {tool} on the build host")
    name = args.name
    result = args.output.resolve() / (name + (".AppImage" if linux else "-Setup.exe"))
    result.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=result.parent) as temp:
        work = Path(temp)
        scaffold(work, name, args.version, ["squeeze", "site"])
        bundle(work / "squeeze")
        # sqgipkg3 compiles asset paths into bytecode. Never resolve a
        # packaged module relative to the build host's __FILE__.
        (work / "squeeze/squeeze.nut").write_text(
            'local root=import("GLib").getenv("SQGI_APP_SHARE")+"/squeeze/src/"\n'
            'return import(root+"modules.nut")(root)\n')
        (work / "site").mkdir()
        script = work / "site/app.nut"
        shutil.copyfile(args.app, script)
        subprocess.run(["sqgicheck", "--no-recursive", "--", script], check=True)
        (work / "main.nut").write_text('''local GLib=import("GLib"), Gio=import("Gio")
local share=GLib.getenv("SQGI_APP_SHARE")
local root=share+"/squeeze/src"
if (vargv.len() && (vargv.len()!=2 || vargv[0]!="--port")) throw "expected --port N"
import(root+"/commands.nut")(root,["run",share+"/site/app.nut"].extend(vargv),true)
''')
        out = work / "out"
        arch = platform.machine() if linux else "x86_64"
        subprocess.run(["sqgipkg3", "build", "-p", args.target, "-a", arch,
                        "-o", out, "--keep-staging"], cwd=work, check=True)
        artifact = out / result.name
        if linux:
            prefix = Path(shutil.which("sqgicheck")).resolve().parents[1]
            appimage(runtime(artifact), out / (name + ".AppDir"), artifact, prefix)
        artifact.replace(result)
    print("Built", result)


if __name__ == "__main__":
    main()
