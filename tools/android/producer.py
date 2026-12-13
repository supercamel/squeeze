"""Stage the pinned Squeeze sources as a Meson runtime-data module."""
import argparse
import json
from pathlib import Path
import shutil
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def prepare(dest):
    # Only the producer owns Squeeze sources. The example itself must load
    # compiled runtime assets in the same way that a catalog consumer does.
    dest.mkdir(parents=True)
    example = ROOT / "examples/android"
    shutil.copytree(example / "src", dest / "src")
    config = json.loads((example / "sqgipkg.json").read_text())
    android = config["platforms"]["android"]
    del android["packages"]
    android["sdk"] = "noble-android-r10"
    config["native"] = [{"name": "squeeze", "dir": "module", "build_system": "meson"}]
    (dest / "sqgipkg.json").write_text(json.dumps(config, indent=2) + "\n")
    native = dest / "module"
    (native / "src").mkdir(parents=True)
    shutil.copyfile(HERE / "meson.build", native / "meson.build")
    meta = json.loads((HERE / "metadata.json").read_text())
    commit = meta["squeeze"]["source_origin"]["commit"]

    def git(*args):
        return subprocess.check_output(["git", *args], cwd=ROOT)

    paths = git("ls-tree", "-r", "--name-only", commit, "--", "src").decode().splitlines()
    for path in ["squeeze.nut", *paths]:
        if path.endswith(".nut"):
            (native / path).write_bytes(git("show", f"{commit}:{path}"))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path, help="new producer project directory")
    prepare(parser.parse_args().destination)
