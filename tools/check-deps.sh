#!/usr/bin/env bash
# Check the locally installed test clients and optional native build inputs.
set -euo pipefail
cd "$(dirname "$0")/.."
for dep in gio-2.0 libnghttp2; do
    version=$(pkg-config --modversion "$dep")
    echo "$dep $version"
done
python3 -m pip check
python3 - <<'PY'
from importlib.metadata import version
from pathlib import Path
for pin in Path("tests/requirements.txt").read_text().splitlines():
    if not pin or pin.startswith("#"):
        continue
    name, expected = pin.split("==")
    actual = version(name)
    if actual != expected:
        raise SystemExit(f"{name} {actual} installed, expected {expected}")
    print(name, actual)
PY
if [[ -n ${QUICHE:-} ]]; then
    source tools/quiche.env
    echo "$QUICHE_LOCK_SHA256  $QUICHE/Cargo.lock" | sha256sum -c
    python3 - "$QUICHE/target/release/libquiche.so" "$QUICHE_VERSION" <<'PY'
import ctypes
import sys
from pathlib import Path
lib = ctypes.CDLL(str(Path(sys.argv[1]).resolve(strict=True)))
lib.quiche_version.restype = ctypes.c_char_p
actual = lib.quiche_version().decode("ascii")
if actual != sys.argv[2]:
    raise SystemExit(f"quiche {actual} built, expected {sys.argv[2]}")
print("quiche", actual)
PY
fi
