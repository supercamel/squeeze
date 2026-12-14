#!/usr/bin/env bash
# Only run after ubuntu-service.py in a fresh, disposable VM. The fake CA
# creates local certificates and retrieves each public proof over loopback.
set -euo pipefail
[[ ${1:-} == --disposable-vm && $EUID == 0 && $(systemd-detect-virt --vm) =~ ^(kvm|qemu)$ ]]
cd /etc/squeeze
cmp server.nut /usr/share/sqgi/squeeze/examples/service/server.nut
[[ ! -e tls && ! -e /var/lib/squeeze-acme ]]
work=$(mktemp -d /usr/local/lib/squeeze-test.XXXXXX)
cp server.nut "$work/original"
units=(squeeze-acme.service squeeze-acme-prepare.service)
restore() {
    squeeze disable || true
    cp "$work/original" server.nut
    for unit in "${units[@]}"; do
        rm -f "/run/systemd/system/$unit.d/test-ca.conf"
    done
    systemctl daemon-reload
    rm -rf -- "$work" /etc/squeeze/tls /var/lib/squeeze-acme
    squeeze enable
}
squeeze disable
trap restore EXIT
cat > "$work/issuer" <<'PY'
#!/usr/bin/python3
from http.client import HTTPConnection
from pathlib import Path
import subprocess
import sys
args = sys.argv
host = args[args.index("-d") + 1]
assert host in ("logs.example.com", "cloud.example.com")
assert "--keep-until-expiring" in args
if "--webroot" in args:
    root = Path(args[args.index("--webroot-path") + 1])
    path = ".well-known/acme-challenge/mock_Proof-123"
    proof = root / path
    proof.parent.mkdir(parents=True, exist_ok=True)
    proof.write_text("mock.challenge")
    client = HTTPConnection("127.0.0.1", 80, timeout=4)
    client.request("GET", "/" + path, headers={"Host": host})
    response = client.getresponse()
    assert (response.status, response.read()) == (200, b"mock.challenge")
    proof.unlink()
else:
    assert "--standalone" in args and host == "logs.example.com"
dest = Path(args[args.index("--config-dir") + 1]) / "live" / host
dest.mkdir(parents=True, exist_ok=True)
subprocess.run(["openssl", "req", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
                "-x509", "-days", "2", "-nodes", "-subj", "/CN=" + host, "-addext",
                "subjectAltName=DNS:" + host, "-keyout", dest / "privkey.pem",
                "-out", dest / "fullchain.pem"], check=True)
PY
sed "s|/usr/bin/certbot|$work/issuer|g" /usr/libexec/squeeze/acme >"$work/acme"
grep -q "$work/issuer" "$work/acme"
chmod 755 "$work"/{acme,issuer}
for unit in "${units[@]}"; do
    dir=/run/systemd/system/$unit.d
    mkdir -p "$dir"
    opt=
    if [[ $unit == *-prepare.service ]]; then opt=--prepare-only; fi
    printf '[Service]\nExecStart=\nExecStart=%s/acme %s\n' "$work" "$opt" > "$dir/test-ca.conf"
done
systemctl daemon-reload
cat >server.nut <<'NUT'
return function(server) {
    server.acme("admin@example.com")
    server.proxy("logs.example.com", "http://localhost:8081")
}
NUT
squeeze enable
systemctl is-active --quiet squeeze-acme.timer
curl -sSI --noproxy '*' -H 'Host: logs.example.com' http://127.0.0.1/ | grep -i '^location: https://logs.example.com/'
sed -i '/^}/i\    server.proxy("cloud.example.com", "http://localhost:8082")' server.nut
old=$(readlink tls/logs.example.com/current)
if systemctl start squeeze-acme.service; then
    echo "Renewal applied pending script changes" >&2
    exit 1
fi
[[ $(readlink tls/logs.example.com/current) == "$old" ]]
[[ ! -e tls/cloud.example.com/current ]]
squeeze reload
squeeze sites | grep cloud.example.com
old=$(readlink tls/logs.example.com/current)
systemctl start squeeze-acme.service
[[ $(readlink tls/logs.example.com/current) != "$old" ]]
echo "PASS mock HTTP bootstrap, redirect, staged host proof and scheduled certificate rotation"
