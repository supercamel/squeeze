"""Assemble fresh CLI packages from a checkout and sqgipkg3 runtime trees."""
import argparse
import json
import os
import platform as host_platform
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[1] / 'src'))
from package import ARCH, ROOT, TEMPLATES, bundle, defaults, sdk_build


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


def prepare(sdk, target, source, image_tool):
    """Provision once per SDK update. Never use an application checkout as an asset."""
    arch = {'arm64': 'aarch64', 'amd64': 'x86_64', 'windows': 'x86_64'}[target]
    platform = 'windows' if target == 'windows' else 'linux'
    sdk.mkdir(parents=True, exist_ok=True)
    # Pin the resolver and staging libraries alongside the matching CLI.
    if source is not None:
        tools = sdk / "tools"
        tools.mkdir(exist_ok=True)
        for folder in ("sqgipkg3_lib", "sqgipkg_lib"):
            shutil.copytree(source / "tools" / folder, tools / folder,
                            ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
        shutil.copyfile(source / "LICENSE", tools / "LICENSE")
    if not (sdk / "tools/sqgipkg3_lib/resolve.nut").is_file():
        raise ValueError("Provide --sqgi-source on the first prepare call")
    if platform == "linux":
        if image_tool is None:
            raise ValueError("Provide the target architecture's --appimagetool")
        shutil.copy(image_tool, sdk / ("appimagetool-" + target))
    with tempfile.TemporaryDirectory() as temp:
        work = Path(temp)
        doc = defaults('Squeeze', '0.0.0')
        doc.update(id='xyz.ooblerg.squeeze', modules=[], assets=[])
        (work / 'sqgipkg.json').write_text(json.dumps(doc))
        (work / 'main.nut').write_text('local GLib=import("GLib"), Gio=import("Gio")\n')
        out = work / 'out'
        subprocess.run(['sqgipkg3', 'build', '-p', platform, '-a', arch, '-o', out,
                        '--keep-staging', '--refresh', '--write-lock'], cwd=work, check=True)
        shutil.copyfile(work / 'sqgipkg.lock.json', sdk / (target + '.lock.json'))
        if platform == 'linux':
            (sdk / ('runtime-' + target)).write_bytes(runtime(out / 'Squeeze.AppImage'))
            tree = out / 'Squeeze.AppDir'
            shutil.copytree(tree, sdk / target, symlinks=True, ignore=shutil.ignore_patterns(
                'app', 'llvm-18', 'libLLVM-18.so', 'libsqgi.so*'))
            (sdk / target / 'usr/bin/sqgi').unlink()
        else:
            shutil.copytree(out / 'Squeeze', sdk / target, ignore=shutil.ignore_patterns('app'))


def build(sdk, target, output, prefix):
    version = (ROOT / 'VERSION').read_text().strip()
    if not re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', version):
        raise ValueError('invalid version')
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output) as temp:
        work = Path(temp).resolve()
        bundle(work / 'modules/squeeze')
        shutil.copyfile(HERE / 'main.nut', work / 'main.nut')
        manifest = defaults("Squeeze", version)
        manifest.update(id='xyz.ooblerg.squeeze', assets=[])
        for file in [ROOT / 'VERSION', ROOT / 'src/package.py', *sorted(TEMPLATES.glob('*'))]:
            rel = file.relative_to(ROOT)
            (work / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(file, work / rel)
            manifest["assets"].append({"from": str(rel), "to": str(Path("squeeze") / rel.parent)})
        (work / "sqgipkg.json").write_text(json.dumps(manifest))
        arch = {'arm64': 'aarch64', 'amd64': 'x86_64', 'windows': 'x86_64'}[target]
        platform = 'windows' if target == 'windows' else 'linux'
        env = dict(os.environ, SQGI_APP_SHARE=str(work / "modules"))
        # Use the builder's native SQGI even for a cross-compiled release.
        host = sdk.parent / ARCH[host_platform.machine()] / "usr/local"
        interpreter = "sqgi"
        if (host / "bin/sqgi").is_file():
            interpreter = host / "bin/sqgi"
            env["LD_LIBRARY_PATH"] = str(host / "lib")
        sdk_build(work, sdk, platform, arch, "Squeeze", env, prefix, interpreter)
        if target == "windows":
            name = "Squeeze-Setup.exe"
            (work / "out" / name).replace(output / name)
        else:
            (work / "out/Squeeze.AppImage").replace(output / ("Squeeze-" + arch + ".AppImage"))


if __name__ == '__main__':
    cli = argparse.ArgumentParser()
    cli.add_argument('action', choices=['prepare', 'build'])
    cli.add_argument('sdk', type=Path)
    cli.add_argument('target', choices=['amd64', 'arm64', 'windows'])
    cli.add_argument('--output', type=Path, default=Path('dist'))
    cli.add_argument('--prefix', type=Path, default=Path('/usr/local'))
    cli.add_argument('--sqgi-source', type=Path)
    cli.add_argument('--appimagetool', type=Path)
    args = cli.parse_args()
    if args.action == 'prepare':
        prepare(args.sdk.resolve(), args.target, args.sqgi_source, args.appimagetool)
    else:
        build(args.sdk.resolve(), args.target, args.output.resolve(), args.prefix.resolve())
