"""Build a standalone, loopback-only registration with sqgipkg3 on Linux."""
import argparse
import json
import os
import platform
import sys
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
                 ROOT / "src/package.py", ROOT / "src/installer.nsi"]:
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


def windows(tree, output, version, title="Squeeze"):
    # NSIS needs an explicit uninstall list so other files are never removed.
    deletes = []
    for path in sorted(tree.rglob('*'), reverse=True):
        name = str(path.relative_to(tree)).replace('/', '\\').replace('$', '$$')
        deletes.append(('RMDir' if path.is_dir() else 'Delete') + ' "$INSTDIR\\' + name + '"')
    (tree.parent / 'remove.nsh').write_text('\n'.join(deletes) + '\n')
    template = (ROOT / "src/installer.nsi").read_text()
    (tree.parent / "installer.nsi").write_text(template.replace("@NAME@", title))
    subprocess.run(['makensis', '-V2', '-DVERSION=' + version, 'installer.nsi'],
                   cwd=tree.parent, check=True)
    shutil.move(tree.parent / "Squeeze-Setup.exe", output / (title + "-Setup.exe"))


def project(args):
    if args.app:
        return []
    args.app = Path("site.nut")
    if not Path("squeeze.json").is_file():
        raise ValueError("Run squeeze new my-app, then cd my-app, or specify app.nut --name NAME.")
    data = json.loads(Path("squeeze.json").read_text())
    if not isinstance(data, dict) or not isinstance(data.get("dependencies"), list):
        raise ValueError("Expected a dependencies array in squeeze.json")
    args.name = args.name or data.get("name")
    args.version = args.version or data.get("version")
    return data["dependencies"]


def stage_files(app, dependencies, target):
    if len(dependencies) > 32:
        raise ValueError("At most 32 dependencies are supported")
    seen = {"site.nut", "site.squeeze"}
    target.mkdir()
    shutil.copyfile(app, target / "site.nut")
    for item in dependencies:
        if (not isinstance(item, str) or item.lower() in seen or len(item) > 512 or
                not all(re.fullmatch(r"[a-zA-Z0-9_-][a-zA-Z0-9_.-]*", part)
                        and not part.endswith(".") for part in item.split("/"))):
            raise ValueError("Invalid or duplicate project file")
        seen.add(item.lower())
        path = app.parent / item
        if not path.is_file() or path.resolve() != app.parent.resolve() / item:
            raise ValueError(f"Expected a regular project file at {item}")
        (target / item).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(path, target / item)


def template(work, arch, linux):
    # The Ubuntu SDK preassembles the sqgipkg3 trees. Standalone SDK users
    # can still provision them on demand with their installed packager.
    sdk = Path(os.environ.get("SQUEEZE_SDK", "/usr/lib/squeeze-dev"))
    target = {"aarch64": "arm64", "x86_64": "amd64"}[arch] if linux else "windows"
    tree = work / "Squeeze"
    if (sdk / target).is_dir():
        shutil.copytree(sdk / target, tree, symlinks=True)
        return (sdk / ("runtime-" + target)).read_bytes() if linux else None
    if not shutil.which("sqgipkg3"):
        raise ValueError("Install the packaging tools with sudo apt install squeeze-dev")
    scaffold(work, "Squeeze", "0.0.0", [])
    (work / "main.nut").write_text('local GLib=import("GLib"), Gio=import("Gio")\n')
    out = work / "out"
    subprocess.run(["sqgipkg3", "build", "-p", "linux" if linux else "windows",
                    "-a", arch, "-o", out, "--keep-staging"], cwd=work, check=True)
    (out / ("Squeeze.AppDir" if linux else "Squeeze")).rename(tree)
    share = (tree / "usr" if linux else tree) / "share/sqgi/app"
    shutil.rmtree(share)
    return runtime(out / "Squeeze.AppImage") if linux else None


def main():
    parser = argparse.ArgumentParser(prog="squeeze package")
    parser.add_argument("app", nargs="?", type=Path)
    parser.add_argument("--name")
    parser.add_argument("--version")
    parser.add_argument("--target", choices=("linux", "windows"), default="linux")
    parser.add_argument("--output", type=Path, default=Path("dist"))
    args = parser.parse_args()
    dependencies = project(args)
    name, version = args.name, args.version or "1.0.0"
    if (not isinstance(name, str) or not re.fullmatch("[A-Za-z][A-Za-z0-9-]{0,39}", name)
            or name.lower() == "squeeze"):
        parser.error("choose a unique application name starting with a letter")
    if not isinstance(version, str) or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
        parser.error("use a version such as 1.0.0")
    if args.app.suffix != ".nut" or not args.app.is_file():
        parser.error("expected a .nut application")
    linux = args.target == "linux"
    for tool in ["sqgicheck", "mksquashfs" if linux else "makensis"]:
        if not shutil.which(tool):
            parser.error(f"missing {tool}. On Ubuntu run sudo apt install squeeze-dev")
    result = args.output.resolve() / (name + (".AppImage" if linux else "-Setup.exe"))
    result.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=result.parent) as temp:
        work = Path(temp)
        stage_files(args.app, dependencies, work / "site")
        for script in sorted((work / "site").rglob("*.nut")):
            subprocess.run(["sqgicheck", "--no-recursive", "--", script], check=True)
        stub = template(work, platform.machine() if linux else "x86_64", linux)
        tree = work / "Squeeze"
        share = (tree / "usr" if linux else tree) / "share/sqgi/app"
        bundle(share / "squeeze")
        (work / "site").rename(share / "site")
        (share / "main.cnut").write_text('''local share=import("GLib").getenv("SQGI_APP_SHARE")
local root=share+"/squeeze/src"
if (vargv.len() && (vargv.len()!=2 || vargv[0]!="--port")) throw "expected --port N"
import(root+"/commands.nut")(root,["run",share+"/site/site.nut"].extend(vargv),true)
''')
        if linux:
            desktop = tree / "xyz.ooblerg.squeeze.desktop"
            desktop.write_text(desktop.read_text().replace("Name=Squeeze", "Name=" + name))
            prefix = Path(shutil.which("sqgicheck")).resolve().parents[1]
            appimage(stub, tree, work / result.name, prefix)
        else:
            for path in tree.glob("Squeeze*"):
                path.rename(path.with_name(name + path.name[7:]))
            windows(tree, work, version, name)
        (work / result.name).replace(result)
    print("Built", result)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"Squeeze: {exc}")
