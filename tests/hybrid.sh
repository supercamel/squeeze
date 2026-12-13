#!/usr/bin/env bash
# Verify both the default launcher and explicit selection using real local TLS.
set -euo pipefail
cd "$(dirname "$0")/.."
unset SQUEEZE_TLS GIO_USE_TLS GIO_EXTRA_MODULES GIO_MODULE_DIR G_TLS_OPENSSL_CURVE_LIST SQUEEZE_HTTP1_ONLY
if [[ ! -f build/SqMux-1.0.typelib ]]; then export SQUEEZE_HTTP1_ONLY=1; fi
export SQUEEZE_REQUIRE_HYBRID=1
# The hybrid launcher must own GIO selection even in a shell configured
# for another TLS provider. The system launcher must leave that shell alone.
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
GIO_USE_TLS=gnutls GIO_MODULE_DIR="$tmp" GIO_EXTRA_MODULES="$tmp" G_TLS_OPENSSL_CURVE_LIST=X25519 \
    ./tools/with-tls python3 tests/tls_groups.py
GIO_EXTRA_MODULES="$tmp" SQUEEZE_TLS=hybrid ./tools/with-tls bash -c '
    [[ $GIO_MODULE_DIR == "$PWD/build/gio" && ! -v GIO_EXTRA_MODULES && $GIO_USE_TLS == openssl ]]
'
GIO_MODULE_DIR="$tmp" GIO_EXTRA_MODULES="$tmp" SQUEEZE_TLS=system ./tools/with-tls bash -c '
    [[ $GIO_MODULE_DIR == "$1" && $GIO_EXTRA_MODULES == "$1" ]]
' _ "$tmp"
mkdir -p "$tmp/tools" "$tmp/build/gio"
cp tools/with-tls "$tmp/tools/"
expect_refusal() {
    if SQUEEZE_TLS="$1" "$tmp/tools/with-tls" true 2>/dev/null; then
        echo "Launcher accepted unexpected backend configuration ($1)" >&2
        exit 1
    fi
}
expect_refusal auto
expect_refusal hybrid
expect_refusal unknown
ln -s "$PWD/build/gio/libgioopenssl.so" "$tmp/build/gio/libgioopenssl.so"
expect_refusal hybrid
mv "$tmp/build/gio" "$tmp/previous"
ln -s "$tmp/missing" "$tmp/build/gio"
expect_refusal auto
SQUEEZE_TLS=hybrid ./tools/run-sqgi -e '
    local G=import("Gio"), O=import("GObject")
    local actual=G.TlsBackend.get_default().get_server_connection_type()
    if (!actual || actual!=O.type_from_name("GTlsServerConnectionOpenssl")) throw "wrong GIO module"
'
# The override must still allow Ubuntu's backend. Also simulate a failed
# backend selection inside the server if GnuTLS is available.
SQUEEZE_TLS=system ./tools/run-sqgi -e '
    if (!import("Gio").TlsBackend.get_default().supports_tls()) throw "system TLS unavailable"
'
if GIO_USE_TLS=help sqgi -e 'import("Gio").TlsBackend.get_default()' 2>&1 | grep -w gnutls >/dev/null; then
    GIO_USE_TLS=gnutls SQUEEZE_TLS=hybrid sqgi -e '
        local S=import("./squeeze.nut")
        try {S.Server().tlsConfig({certificate="unused",private_key="unused"})}
        catch (e) {if (e=="Squeeze hybrid TLS backend unavailable") return; throw e}
        throw "unexpected fallback"
    '
fi
echo "PASS launcher and TLS backend selection"
