"""Validate a Squeeze project and hand its distribution to sqgipkg3."""
import argparse
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
TEMPLATES = ROOT / "src/packaging"
SDK = Path(os.environ.get("SQUEEZE_SDK", "/usr/lib/squeeze-dev")).resolve()
ARCH = {"aarch64": "arm64", "x86_64": "amd64"}


def defaults(name, version):
    data = json.loads((TEMPLATES / "sqgipkg.json").read_text())
    data.update(name=name, version=version, id="org.example." + name.lower().replace("-", "_"))
    return data


def bundle(destination):
    """Only the Squirrel library goes into an application, never the deployment tools."""
    src = destination / "src"
    src.mkdir(parents=True)
    shutil.copyfile(ROOT / "squeeze.nut", destination / "squeeze.nut")
    for path in ROOT.glob("src/*.nut"):
        shutil.copyfile(path, src / path.name)


def stage_files(app, dependencies, target):
    if len(dependencies) > 32:
        raise ValueError("At most 32 dependencies are supported")
    seen = {"site.nut", "site.squeeze", "main.nut", "sqgipkg.json", "sqgipkg.lock.json"}
    if app.is_symlink():
        raise ValueError("Expected a regular application file")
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


def sdk_build(work, sdk, target, arch, name, env, prefix, interpreter="sqgi"):
    """Run sqgipkg3 against an offline runtime tree prepared by the release builder."""
    linux = target == "linux"
    key = ARCH[arch] if linux else "windows"
    tree = work / "out" / (name + ".AppDir" if linux else name)
    shutil.copytree(sdk / key, tree, symlinks=True)
    if linux:
        for old in tree.glob("xyz.ooblerg.squeeze.*"):
            old.unlink()
        (tree / ".DirIcon").unlink(missing_ok=True)
        binaries = prefix / "bin"
        library = prefix / "lib/libsqgi.so.1"
        if (prefix / "squeeze/sqgicheck").is_file():
            binaries = prefix / "squeeze"
            library = binaries / "libsqgi.so.1"
        for binary in ("sqgi", "sqgicheck"):
            shutil.copy(binaries / binary, tree / "usr/bin")
        shutil.copyfile(library, tree / "usr/lib/libsqgi.so.1")
    else:
        for path in tree.glob("Squeeze*"):
            path.rename(tree / (name + path.name[7:]))
    tools = sdk / "tools"
    if not tools.is_dir():
        raise ValueError("Update squeeze-dev to install the sqgipkg3 engine")
    subprocess.run([interpreter, TEMPLATES / "sdk.nut", tools, tree, "build", "-p", target,
                    "-a", arch, "--offline", "-o", "out"], cwd=work, env=env, check=True)
    if linux:
        tool = sdk / ("appimagetool-" + ARCH[platform.machine()])
        subprocess.run([tool, "--runtime-file", sdk / ("runtime-" + key),
                        "--mksquashfs-opt=-processors", "--mksquashfs-opt=1",
                        "--mksquashfs-opt=-mem", "--mksquashfs-opt=64M",
                        tree, work / "out" / (name + ".AppImage")],
                       env=dict(env, APPIMAGE_EXTRACT_AND_RUN="1", ARCH=arch), check=True)


def check_runtime(packager, target, arch, env, offline, refresh):
    """Refresh stale Ooblerg metadata without re-downloading the whole toolchain."""
    command = [packager, "packages", "-p", target, "-a", arch]
    for mode in (["--refresh"] if refresh else ["--offline", "--refresh"]):
        if mode == "--refresh" and offline:
            break
        result = subprocess.run([*command, mode], capture_output=True, text=True, env=env)
        if result.returncode:
            if mode == "--refresh":
                raise ValueError(result.stderr.strip() or result.stdout.strip() or "Cannot refresh SQGI packages")
            continue
        catalog = json.loads(result.stdout)
        for item in catalog.get("packages", []):
            if item["name"] == "sqgi" and compatible(item):
                return
    raise ValueError("SQGI 0.3.17 or later is required. Refresh the Ooblerg catalogue with --refresh.")


def compatible(item):
    match = re.match(r"(\d+)\.(\d+)\.(\d+)", item.get("version", ""))
    return match and tuple(map(int, match.groups())) >= (0, 3, 17)


def full_build(app, target, arch, env, args):
    lock = Path("sqgipkg.lock.json")
    if lock.is_symlink():
        raise ValueError("Expected a regular sqgipkg.lock.json")
    if (args.locked or args.write_lock) and lock.exists():
        shutil.copyfile(lock, app / lock.name)
    if args.locked:
        if not lock.is_file():
            raise ValueError("Missing sqgipkg.lock.json. Build with --write-lock first.")
        inputs = json.loads(lock.read_text())["targets"].get(target + "-" + arch, {})
        for key, item in inputs.items():
            if key.endswith(":sqgi") and not compatible(item["metadata"]):
                raise ValueError("Locked SQGI is too old. Rebuild with --write-lock.")
    else:
        check_runtime("sqgipkg3", target, arch, env, args.offline, args.refresh)
    flags = ["--" + f.replace("_", "-") for f in ("offline", "locked", "write_lock") if getattr(args, f)]
    subprocess.run(["sqgipkg3", "build", "-p", target, "-a", arch, "-o", "out", *flags],
                   cwd=app, check=True, env=env)


def main():
    parser = argparse.ArgumentParser(prog="squeeze package")
    parser.add_argument("app", nargs="?", type=Path)
    parser.add_argument("--name")
    parser.add_argument("--version")
    parser.add_argument("--target", choices=("linux", "windows"), default="linux")
    parser.add_argument("--arch")
    parser.add_argument("--output", type=Path, default=Path("dist"))
    parser.add_argument("--offline", action="store_true")
    parser.add_argument("--refresh", action="store_true")
    locks = parser.add_mutually_exclusive_group()
    locks.add_argument("--locked", action="store_true")
    locks.add_argument("--write-lock", action="store_true")
    args = parser.parse_args()
    project, config = {}, {}
    if not args.app:
        if not Path("squeeze.json").is_file():
            parser.error("Run squeeze new my-app, then cd my-app, or specify app.nut --name NAME.")
        project = json.loads(Path("squeeze.json").read_text())
        if not isinstance(project, dict) or not isinstance(project.get("dependencies"), list):
            parser.error("Expected a dependencies array in squeeze.json")
        if Path("sqgipkg.json").is_file():
            config = json.loads(Path("sqgipkg.json").read_text())
            if not isinstance(config, dict) or config.get("schema_version") != 3 or config.get("entry") != "main.nut":
                parser.error("Expected a v3 sqgipkg.json with entry main.nut")
        args.app = Path("site.nut")
    name = args.name or config.get("name", project.get("name"))
    version = args.version or config.get("version", project.get("version", "1.0.0"))
    if (not isinstance(name, str) or not re.fullmatch("[A-Za-z][A-Za-z0-9-]{0,39}", name)
            or name.lower() == "squeeze"):
        parser.error("choose a unique application name starting with a letter")
    if not isinstance(version, str) or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
        parser.error("use a version such as 1.0.0")
    if args.app.suffix != ".nut" or not args.app.is_file():
        parser.error("expected a .nut application")
    arch = args.arch or {"linux": platform.machine(), "windows": "x86_64"}[args.target]
    if arch not in {"linux": ARCH, "windows": ("x86_64",)}[args.target]:
        parser.error("unsupported target architecture")
    if args.locked and args.refresh:
        parser.error("cannot refresh locked inputs")
    if args.offline and args.refresh:
        parser.error("choose --offline or --refresh")
    if not shutil.which("sqgicheck") or not shutil.which("sqgi"):
        parser.error("missing SQGI tools. On Ubuntu run sudo apt install squeeze-dev")
    deps = project.get("dependencies", [])
    manifest = config or defaults(name, version)
    manifest.update(name=name, version=version)
    # Only declared application files travel to the isolated build directory.
    manifest["assets"] = [{"from": f, "to": str(Path(f).parent)} for f in ["site.nut", *deps] if isinstance(f, str)]
    modules = manifest.get("modules")
    if not isinstance(modules, list) or "squeeze" not in modules or not all(
            isinstance(m, str) and re.fullmatch("[A-Za-z][A-Za-z0-9_-]*", m) for m in modules):
        parser.error("declare squeeze and any installed Squirrel modules in sqgipkg.json")
    if set(manifest) - {"schema_version", "entry", "name", "version", "modules", "assets", "targets", "id", "icon"}:
        parser.error("use sqgipkg3 directly for custom build recipes")
    if "icon" in manifest and manifest["icon"] not in deps:
        parser.error("list the icon in squeeze.json dependencies")
    targets = manifest.get("targets")
    if not isinstance(targets, dict) or not isinstance(targets.get(args.target), dict):
        parser.error("declare the requested target in sqgipkg.json")
    windows = targets.get("windows", {})
    if not isinstance(windows, dict) or windows.get("format", "installer") != "installer":
        parser.error("use sqgipkg3 directly for Windows directory builds")
    installer = windows.get("installer", {})
    if not isinstance(installer, dict) or set(installer) - {"start_menu_shortcut", "desktop_shortcut", "side_by_side"}:
        parser.error("use sqgipkg3 directly for custom Windows installer settings")
    if not isinstance(manifest.get("id"), str) or not re.fullmatch(r"[a-zA-Z][a-zA-Z0-9_.-]+", manifest["id"]):
        parser.error("invalid application id")
    target = args.target
    key = ARCH.get(arch) if target == "linux" else target
    prepared = (SDK / key).is_dir() and not (args.locked or args.write_lock or args.refresh)
    if prepared:
        allowed = {"baseline", "desktop", "deb_packages", "arches"} if target == "linux" else {"format", "console", "installer"}
        if set(targets[target]) - allowed or (target == "linux" and
                targets[target].get("deb_packages", []) != defaults(name, version)["targets"][target]["deb_packages"]):
            parser.error("custom runtime dependencies require the full sqgipkg3 SDK")
    if not prepared and not shutil.which("sqgipkg3"):
        parser.error("Install sqgipkg3 for full SDK builds or sudo apt install squeeze-dev for desktop packaging")
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    lock = Path("sqgipkg.lock.json")
    with tempfile.TemporaryDirectory(dir=output) as temp:
        work = Path(temp)
        app = work / "project"
        stage_files(args.app, deps, app)
        entry = Path("main.nut") if config else TEMPLATES / "main.nut.in"
        if entry.is_symlink() or not entry.is_file():
            parser.error("expected a regular main.nut")
        shutil.copyfile(entry, app / "main.nut")
        scripts = sorted(p.relative_to(app) for p in app.rglob("*.nut"))
        for path in scripts:
            subprocess.run(["sqgicheck", "--no-recursive", "--", path], cwd=app, check=True)
        bundle(work / "modules/squeeze")
        for module in set(modules) - {"squeeze"}:
            roots = [Path("/usr/local/share/sqgi"), Path("/usr/share/sqgi")]
            if ROOT.parent.name == "sqgi":
                roots.insert(0, ROOT.parent)
            source = next((base / module for base in roots if (base / module / (module + ".nut")).is_file()), None)
            if not source:
                parser.error("missing installed Squirrel module " + module)
            for script in source.rglob("*.nut"):
                if not script.is_file() or script.resolve() != script:
                    raise ValueError(f"Expected a regular module script at {script}")
                destination = work / "modules" / module / script.relative_to(source)
                destination.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(script, destination)
        env = dict(os.environ, SQGI_APP_SHARE=str(work / "modules"))
        subprocess.run(["sqgi", TEMPLATES / "compile.nut", *[p for p in scripts if p != Path("main.nut")]],
                       cwd=app, check=True, env=env)
        (app / "sqgipkg.json").write_text(json.dumps(manifest, indent=2))
        if prepared:
            prefix = Path(shutil.which("sqgicheck")).resolve().parents[1]
            sdk_build(app, SDK, target, arch, name, env, prefix)
        else:
            full_build(app, target, arch, env, args)
        suffix = {"linux": ".AppImage", "windows": "-Setup.exe"}[target]
        artifacts = list((app / "out").glob("*" + suffix))
        if len(artifacts) != 1 or artifacts[0].is_symlink() or not artifacts[0].is_file() or not artifacts[0].stat().st_size:
            raise ValueError("sqgipkg3 did not produce the requested " + suffix)
        result = output / (name + suffix)
        artifacts[0].replace(result)
        if args.write_lock:
            shutil.copyfile(app / lock.name, lock)
    print("Built", result)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError) as exc:
        sys.exit(f"Squeeze: {exc}")
