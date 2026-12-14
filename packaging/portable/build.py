"""Assemble fresh CLI packages from a checkout and sqgipkg3 runtime trees."""
import argparse
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[1] / 'src'))
from package import ROOT, appimage, bundle, runtime, scaffold


def prepare(sdk, target):
    """Provision once per SDK update. Never use an application checkout as an asset."""
    arch = {'arm64': 'aarch64', 'amd64': 'x86_64', 'windows': 'x86_64'}[target]
    platform = 'windows' if target == 'windows' else 'linux'
    sdk.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as temp:
        work = Path(temp)
        scaffold(work, 'Squeeze', '0.0.0', [])
        (work / 'main.nut').write_text('local GLib=import("GLib"), Gio=import("Gio")\n')
        out = work / 'out'
        subprocess.run(['sqgipkg3', 'build', '-p', platform, '-a', arch, '-o', out,
                        '--keep-staging'], cwd=work, check=True)
        if platform == 'linux':
            (sdk / ('runtime-' + target)).write_bytes(runtime(out / 'Squeeze.AppImage'))
            tree = out / 'Squeeze.AppDir'
            shutil.copytree(tree, sdk / target, symlinks=True, ignore=shutil.ignore_patterns(
                'app', 'llvm-18', 'libLLVM-18.so', 'libsqgi.so*'))
            (sdk / target / 'usr/bin/sqgi').unlink()
        else:
            shutil.copytree(out / 'Squeeze', sdk / target, ignore=shutil.ignore_patterns('app'))


def windows(tree, output, version):
    # NSIS needs an explicit uninstall list so other files are never removed.
    deletes = []
    for path in sorted(tree.rglob('*'), reverse=True):
        name = str(path.relative_to(tree)).replace('/', '\\').replace('$', '$$')
        deletes.append(('RMDir' if path.is_dir() else 'Delete') + ' "$INSTDIR\\' + name + '"')
    (tree.parent / 'remove.nsh').write_text('\n'.join(deletes) + '\n')
    shutil.copy(HERE / 'installer.nsi', tree.parent)
    subprocess.run(['makensis', '-V2', '-DVERSION=' + version, 'installer.nsi'],
                   cwd=tree.parent, check=True)
    shutil.move(tree.parent / 'Squeeze-Setup.exe', output / 'Squeeze-Setup.exe')


def build(sdk, target, output, prefix):
    version = (ROOT / 'VERSION').read_text().strip()
    if not re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', version):
        raise ValueError('invalid version')
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output) as temp:
        tree = Path(temp) / 'Squeeze'
        shutil.copytree(sdk / target, tree, symlinks=True)
        share = (tree if target == 'windows' else tree / 'usr') / 'share/sqgi/app'
        bundle(share / 'squeeze')
        shutil.copyfile(HERE / 'main.nut', share / 'main.cnut')
        if target == 'windows':
            windows(tree, output, version)
        else:
            name = 'Squeeze-' + ('x86_64' if target == 'amd64' else 'aarch64') + '.AppImage'
            stub = (sdk / ('runtime-' + target)).read_bytes()
            appimage(stub, tree, tree.parent / name, prefix)
            (tree.parent / name).replace(output / name)


if __name__ == '__main__':
    cli = argparse.ArgumentParser()
    cli.add_argument('action', choices=['prepare', 'build'])
    cli.add_argument('sdk', type=Path)
    cli.add_argument('target', choices=['amd64', 'arm64', 'windows'])
    cli.add_argument('--output', type=Path, default=Path('dist'))
    cli.add_argument('--prefix', type=Path, default=Path('/usr/local'))
    args = cli.parse_args()
    if args.action == 'prepare':
        prepare(args.sdk.resolve(), args.target)
    else:
        build(args.sdk.resolve(), args.target, args.output.resolve(), args.prefix.resolve())
