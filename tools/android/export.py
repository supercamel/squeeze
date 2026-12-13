"""Export Squeeze through Ooblerg's immutable Android module publisher."""
from pathlib import Path
import argparse
import hashlib
import json
import shutil
import subprocess
import tempfile

# The r10 wrapper descriptor records 0664, while the extracted license is
# 0644. Restore only that exact file's declared mode in a private export copy.
LICENSE = 'usr/share/licenses/sqgi-android-wrapper/LICENSE'
LICENSE_HASH = 'd4c13958edbbba95f6b72ca217c7924debff00795460c0f0f381b2a481c001b0'


def export(sdk, ooblerg, output):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp) / 'export'
        shutil.copytree(sdk, root, symlinks=True)
        base = Path(json.loads((root / '.sqgipkg-native-sdk.json').read_text())['base'])
        desc = 'sqgi-android-sdk.json'
        declared = json.loads((base / desc).read_text())['files'].get(LICENSE, {})
        composed = json.loads((root / desc).read_text())
        license_file = root / LICENSE
        if declared.get('mode') == 0o664 and composed['files'][LICENSE]['mode'] == 0o644:
            if (license_file.is_symlink() or license_file.stat().st_mode & 0o777 != 0o644
                or declared['sha256'] != LICENSE_HASH or composed['files'][LICENSE]['sha256'] != LICENSE_HASH
                or hashlib.sha256(license_file.read_bytes()).hexdigest() != LICENSE_HASH):
                raise ValueError('unexpected wrapper license')
            license_file.chmod(0o664)
            composed['files'][LICENSE]['mode'] = 0o664
            (root / desc).write_text(json.dumps(composed, indent=2, sort_keys=True, ensure_ascii=False)+'\n')
        subprocess.run(['python3', ooblerg / 'tools/android_modules.py', '--sdk', root,
                        '--output', output, '--sdk-id', 'noble-android-r10', '--release', 'squeeze-r1',
                        '--prefix', 'extras', '--version', '0.1.0',
                        '--metadata', Path(__file__).with_name('metadata.json')], check=True)


if __name__ == '__main__':
    p = argparse.ArgumentParser()
    p.add_argument('producer', type=Path)
    p.add_argument('ooblerg', type=Path)
    p.add_argument('output', type=Path)
    opts = p.parse_args()
    for abi in ['arm64-v8a', 'x86_64']:
        export(opts.producer / '.sqgipkg/android' / abi / 'native-sdk', opts.ooblerg, opts.output)
