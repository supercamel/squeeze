#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
lib=${1:-build/libsqmux.so}
readelf -lW "$lib" | awk '
    $1=="GNU_STACK" && $7=="RW" { stack=1 }
    $1=="GNU_RELRO" { relro=1 }
    END { if (!stack || !relro) { print "Expected RW stack and GNU_RELRO"; exit 1 } }
'
readelf -dW "$lib" | awk '
    /BIND_NOW|Flags:.* NOW/ { now=1 }
    END { if (!now) { print "Expected immediate binding"; exit 1 } }
'
echo "PASS ELF stack permissions, RELRO and immediate binding ($lib)"
