"""Check developer packaging without a network or an installed cross compiler."""
import json
import os
import shutil
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'src'))
from package import bundle, TEMPLATES
sys.path.insert(0, str(ROOT / 'packaging/portable'))
from build import runtime


with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    app = work / 'squeeze'
    bundle(app)
    shutil.copyfile(ROOT / "VERSION", app / "VERSION")
    shutil.copytree(TEMPLATES, app / 'src/packaging')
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
    # Model only the external build command. The project generator, file
    # selection, static checker and bytecode compiler are the real ones.
    cli = [str(ROOT / 'tools/squeeze')]
    subprocess.run(cli + ['new', 'my-app'], cwd=tmp, check=True)
    project = work / 'my-app'
    manifest = json.loads((project / 'sqgipkg.json').read_text())
    assert manifest['modules'] == ['squeeze'] and manifest['entry'] == 'main.nut'
    if shutil.which("sqgipkg3"):
        for target in ('linux', 'windows'):
            plan = subprocess.check_output(['sqgipkg3', 'explain', '-p', target, '--json'],
                                           env=env, cwd=project, text=True)
            assert json.loads(plan)['configurations'][0]['modules'] == ['squeeze']
    (project / '.env').write_text('private')
    (project / 'site.nut').write_text('throw "do not execute at build time"')
    tools = work / 'bin'
    tools.mkdir()
    stub = tools / 'sqgipkg3'
    stub.write_text('''#!/usr/bin/env python3
from pathlib import Path
import json, os, sys
if sys.argv[1] == "packages":
    print(json.dumps({"packages":[{"name":"sqgi","version":"0.3.19-alpha"}]}))
    sys.exit()
assert sys.argv[1] == "build"
target = sys.argv[sys.argv.index("-p")+1]
doc = json.loads(Path("sqgipkg.json").read_text())
assert doc["modules"] == ["squeeze"]
assert (Path(os.environ["SQGI_APP_SHARE"])/"squeeze/squeeze.nut").is_file()
assert Path("site.nut").read_bytes()[:2] == bytes([250,250])
assert not any(Path(f).exists() for f in (".env","deploy.sh","test.nut"))
if doc["name"] == "my-app": assert Path("public/welcome.txt").is_file()
out = Path(sys.argv[sys.argv.index("-o")+1])
out.mkdir()
suffix = {"windows":"-Setup.exe","linux":".AppImage"}[target]
(out / (doc["name"]+suffix)).write_text(doc["version"])
if "--write-lock" in sys.argv:
    Path("sqgipkg.lock.json").write_text('{"targets":{"linux-aarch64":{}}}')
if "--locked" in sys.argv:
    assert Path("sqgipkg.lock.json").is_file()
''')
    stub.chmod(0o755)
    env = dict(os.environ, PATH=str(tools)+os.pathsep+os.environ['PATH'], SQUEEZE_SDK=str(work / 'empty'))

    def package(*args, ok=True):
        result = subprocess.run(cli + ['package', *args], cwd=project, env=env, capture_output=True)
        assert (result.returncode == 0) == ok, (result.stdout, result.stderr)

    package('--arch', 'aarch64', '--write-lock')
    package('--arch', 'aarch64', '--locked')
    package('--target', 'android', ok=False)
    package('--target', 'windows', '--version', '2.0.0')
    package('site.nut', '--name', 'Example')
    assert (project / 'dist/my-app-Setup.exe').read_text() == '2.0.0'
    assert (project / 'dist/Example.AppImage').is_file()
    (project / 'main.nut').unlink()
    (project / 'sqgipkg.json').unlink()
    package()  # Pre-v3 Squeeze projects still work.
    welcome = project / 'public/welcome.txt'
    welcome.unlink()
    welcome.symlink_to(project / '.env')
    package('--version', '3.0.0', ok=False)
    assert (project / 'dist/my-app.AppImage').read_text() == '1.0.0'
print('PASS portable CLI, v3 manifests, packaging, legacy projects and file selection')
