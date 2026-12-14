#!/bin/bash
# Exercise the unpacked deb on its target CPU without installing a service.
set -euo pipefail
deb=$(realpath "$1")
[[ $(dpkg-deb -f "$deb" Architecture) == "$(dpkg --print-architecture)" ]]
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
dpkg-deb -x "$deb" "$work"
cd "$work"
cli=$work/usr/bin/squeeze
"$cli" version | grep -F "Squeeze $(dpkg-deb -f "$deb" Version) "
"$cli" new first-app
(cd first-app && "$cli" test && "$cli" build)
"$cli" init --non-interactive --config "$work/server.nut"
"$cli" sites --config "$work/server.nut" | grep -F 'cloud.example.com -> http://localhost:8082'
printf 'return function(app) { app.get("/", { public=true }, @(req) "hello") }\n' >site.nut
"$cli" build "$work/site.nut"
openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -x509 -days 1 \
    -keyout privkey.pem -out fullchain.pem -subj /CN=localhost -addext subjectAltName=DNS:localhost
echo 'return function(s) { s.https(0,{bind="127.0.0.1"}); s.proxy("localhost","http://localhost:8081") }' >server.nut
"$cli" check --config "$work/server.nut"
