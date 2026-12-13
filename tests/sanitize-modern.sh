#!/usr/bin/env bash
# Exercise the instrumented C++ bridge through the real SQGI interpreter.
set -euo pipefail
cd "$(dirname "$0")/.."
make
dir=$(mktemp -d "$PWD/build/sanitize.XXXXXXXX")
trap 'rm -rf -- "$dir"' EXIT
make BUILD="$dir" CXXFLAGS="-O1 -g -fno-omit-frame-pointer -fsanitize=address,undefined -fno-sanitize-recover=all" "$dir/libsqmux.so"
./tests/elf.sh "$dir/libsqmux.so"
export SQUEEZE_SQGI="$(command -v sqgi)"
export SQUEEZE_ASAN="$("${CXX:-c++}" -print-file-name=libasan.so)"
[[ -f $SQUEEZE_ASAN ]] || { echo "GCC libasan required" >&2; exit 1; }
# Preload ASan only in the test server.
cat >"$dir/sqgi" <<'WRAPPER'
#!/usr/bin/env bash
export LD_PRELOAD="$SQUEEZE_ASAN${LD_PRELOAD:+:$LD_PRELOAD}"
export ASAN_OPTIONS=detect_leaks=0:halt_on_error=1
exec "$SQUEEZE_SQGI" "$@"
WRAPPER
chmod +x "$dir/sqgi"
export PATH="$dir:$PATH"
export SQUEEZE_REQUIRED_BRIDGE="$dir/libsqmux.so"
export GI_TYPELIB_PATH="$PWD/build${GI_TYPELIB_PATH:+:$GI_TYPELIB_PATH}"
export LD_LIBRARY_PATH="$dir${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
if [[ -n ${QUICHE:-} ]]; then export SQUEEZE_H3=1; else unset SQUEEZE_H3; fi
python3 tests/modern.py
