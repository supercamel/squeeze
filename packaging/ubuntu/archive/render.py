"""Render installation instructions directly from a signed Squeeze release."""
import html
import shutil
from pathlib import Path
import subprocess
import sys

root = Path(sys.argv[1]).resolve()
repo = root / 'apt'
key = repo / 'squeeze-archive-keyring.gpg'
release = repo / "dists/noble"
subprocess.run(['gpgv', '--keyring', key, release/'InRelease'], check=True)
fprs = subprocess.check_output(['gpg','--batch','--with-colons','--show-keys',key], text=True)
fingerprint = next(i.split(':')[9] for i in fprs.splitlines() if i.startswith("fpr:"))
if fingerprint != Path(__file__).with_name('key.fingerprint').read_text().strip():
    sys.exit('unexpected archive key')
fields = dict(line.split(': ',1) for line in (release/'Release').read_text().splitlines() if ': ' in line)
arches = sorted(fields['Architectures'].split())
if arches != ['amd64', 'arm64']:
    sys.exit('both Ubuntu architectures must be present')
names = {'amd64': 'x86-64 (amd64)', 'arm64': 'AArch64 (arm64)'}
version = sys.argv[2]
links = []
for arch in arches:
    url = f'apt/pool/main/s/squeeze/squeeze_{version}_{arch}.deb'
    if not (root/url).is_file():
        sys.exit('missing '+url)
    links.append(f'<a href="/{url}">{arch} .deb</a>')
commands = f"""(
  set -eu
  key=$(mktemp)
  trap 'rm -f "$key"' EXIT
  repo=https://squeeze.ooblerg.xyz/apt
  curl -fsS "$repo/squeeze-archive-keyring.gpg" -o "$key"
  expected={fingerprint}
  actual=$(gpg --batch --show-keys --with-colons "$key" | awk -F: '$1=="fpr"{{print $10}}')
  [ "$actual" = "$expected" ] || {{ echo 'Signing key mismatch' >&2; exit 1; }}
  sudo install -m 0644 "$key" /etc/apt/keyrings/squeeze.gpg
  echo "deb [signed-by=/etc/apt/keyrings/squeeze.gpg] $repo noble main" |
    sudo tee /etc/apt/sources.list.d/squeeze.list
  for source in /etc/apt/sources.list.d/squeeze.list /etc/apt/sources.list.d/ubuntu.sources; do
    [ -s "$source" ] || continue
    sudo apt-get -o Dir::Etc::sourcelist="$source" -o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=false -o APT::Update::Error-Mode=any update
  done
  sudo apt install squeeze
)"""
page = Path(__file__).with_name('index.html').read_text()
for k,v in {'VERSION':version, 'ARCHES':' · '.join(names[a] for a in arches),
            'INSTALL':html.escape(commands), 'DEBS':' '.join(links)}.items():
    page = page.replace('@'+k+'@',v)
(root/'index.html').write_text(page)
for name in ('install.sh','copy.js'):
    shutil.copyfile(Path(__file__).with_name(name), root/name)
