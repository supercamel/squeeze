"""Check developer packaging without a network or an installed cross compiler."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'src'))
from package import bundle, runtime


with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    app = work / 'squeeze'
    bundle(app)
    assert not (app / 'src/admin.py').exists()
    stub = b'\x7fELF' + bytes(4) + b'AI\x02' + b'hsqs' + bytes(100)
    image = work / 'test'
    image.write_bytes(stub + b'hsqs' + bytes(24) + b'\x04\0\0\0')
    assert runtime(image) == stub
    image.write_bytes(stub)
    try:
        runtime(image)
    except ValueError:
        pass
    else:
        raise AssertionError('missing SquashFS accepted')

    env = dict(os.environ, SQGI_APP_SHARE=tmp)
    cli = ['sqgi', ROOT / 'packaging/portable/main.nut']
    for command, expected in [('version', 'Squeeze ' + (ROOT / 'VERSION').read_text().strip()),
                              ('--help', 'squeeze demo')]:
        output = subprocess.check_output(cli + [command], env=env, cwd=tmp, text=True)
        assert expected in output and 'squeeze enable' not in output
    bad = subprocess.run(cli + ['init'], env=env, cwd=tmp, capture_output=True)
    assert bad.returncode != 0
    script = work / 'site.nut'
    script.write_text('throw "the packager must never execute the app"')
    for name in ('../outside', 'Squeeze', 'x;echo', 'two words'):
        bad = subprocess.run([ROOT / 'tools/squeeze', 'package', script, '--name', name],
                             cwd=tmp, capture_output=True)
        assert bad.returncode != 0 and b'choose a unique' in bad.stderr
    assert not (work / 'dist').exists()
print('PASS portable CLI, image layout and app name validation')
