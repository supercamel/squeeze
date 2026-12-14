"""Exercise the actual artifacts in a private network with loopback enabled."""
import argparse
import contextlib
import http.client
import os
from pathlib import Path
import platform
import re
import selectors
import signal
import subprocess
import tempfile

parser = argparse.ArgumentParser()
parser.add_argument('artifact', type=Path)
parser.add_argument('version')
args = parser.parse_args()
artifact = args.artifact.resolve()
windows = artifact.suffix == '.exe'


def check(*args):
    return subprocess.check_output([*command, *args], timeout=60, text=True)


def serve(*args):
    child = subprocess.Popen([*command, *args, '--port', '0'], stdout=subprocess.PIPE,
                             start_new_session=True)
    try:
        with selectors.DefaultSelector() as selector:
            selector.register(child.stdout, selectors.EVENT_READ)
            if not selector.select(timeout=45):
                raise TimeoutError('no listening address')
        line = child.stdout.readline().decode().strip()
        match = re.fullmatch(r'Listening on http://127\.0\.0\.1:(\d+)', line)
        if not match:
            raise RuntimeError(line)
        with contextlib.closing(http.client.HTTPConnection('127.0.0.1', int(match[1]), timeout=10)) as conn:
            conn.request('GET', '/hello/Sam')
            response = conn.getresponse()
            if response.status != 200 or response.read().strip() != b'Hello, Sam!':
                raise RuntimeError('unexpected demo response')
    finally:
        if child.poll() is None:
            os.killpg(child.pid, signal.SIGTERM)
        child.wait(timeout=10)


with tempfile.TemporaryDirectory() as tmp:
    os.chdir(tmp)
    os.environ.update(HOME=tmp, WINEDEBUG='-all', SQGI_JIT='0')
    if windows:
        subprocess.run(['7z', 'x', '-oextracted', artifact], check=True, stdout=subprocess.DEVNULL)
        command = ['wine', 'extracted/Squeeze-console.exe']
    elif platform.machine() == 'x86_64' and 'aarch64' in artifact.name:
        qemu = ['qemu-aarch64-static', '-L', '/opt/squeeze-release/arm64']
        offset = subprocess.check_output(qemu + [artifact, '--appimage-offset'], text=True).strip()
        subprocess.run(['unsquashfs', '-q', '-no-progress', '-processors', '1',
                        '-o', offset, artifact], check=True)
        usr = Path(tmp) / 'squashfs-root/usr'
        command = qemu + ['-E', f'LD_LIBRARY_PATH={usr}/lib',
                          '-E', f'GI_TYPELIB_PATH={usr}/lib/girepository-1.0',
                          '-E', f'SQGI_APP_SHARE={usr}/share/sqgi/app',
                          usr / 'bin/sqgi', usr / 'share/sqgi/app/main.cnut']
    else:
        command = [artifact]
        os.environ['APPIMAGE_EXTRACT_AND_RUN'] = '1'
    try:
        version = check('version').strip()
        if not version.startswith(f'Squeeze {args.version} (SQGI 0.3.17'):
            raise RuntimeError(version)
        print(artifact.name, version, flush=True)
        if 'squeeze run' not in check('--help'):
            raise RuntimeError('missing CLI')
        check('new', 'trial-app')
        if not Path('trial-app/public/welcome.txt').is_file():
            raise RuntimeError('missing project assets')
        Path('site.nut').write_text('return function(app) { app.get("/hello/:name", '
                                    '{public=true}, @(req) "Hello, "+req.params.name+"!") }\n')
        check('build', 'site.nut')
        if not Path('site.squeeze').is_file():
            raise RuntimeError('missing manifest')
        serve('run', 'site.nut')
        print('HTTP and manifest checks passed', flush=True)
    finally:
        if windows:
            subprocess.run(['wineserver', '-k'], timeout=10)
