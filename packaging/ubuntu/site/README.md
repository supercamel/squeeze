# Ooblerg listener upgrades

These files are for the Ooblerg release host only. The archive builder publishes packages independently of the running website. The timer checks the signed local APT repository every 30 minutes with up to two minutes of jitter.

The two existing systemd units keep their users, credentials, socket permissions and TLS provider. Each starts the package's private interpreter. A read-only bind mount in that unit maps the package module to the import path used by the private site scripts. The original on-disk module remains available for recovery. The stock `squeeze.service` stays disabled. From Squeeze 0.6.0, the private listeners share `site.nut` and use Squeeze’s GIO proxy and file handlers. The HTTPS unit loads the host’s hybrid TLS provider from `/usr/local/lib/squeeze-site/gio`.

The catalogue lives in `/opt/ooblerg/server`. The host’s `/opt/ooblerg/SITE.md` lists source and published paths. A package override at `/etc/systemd/system/ooblerg-server.service.d/50-squeeze-package.conf` opts the catalogue into the transaction. It runs the package runtime on loopback, with the original data directory and service account. Use a compatible catalogue and Squeeze 0.6.0 or newer before opting in.

## Provision

Provision the host’s tested `libgioopenssl.so` in `/usr/local/lib/squeeze-site/gio/` before activation. The same module is used for candidate tests and live HTTPS. The host must already have the Squeeze archive, its pinned public key, the two custom listeners and their loopback candidate mode. Check the existing production endpoints first. The activation step can briefly interrupt downloads. Only enable it in an approved deployment window.

~~~sh
cd packaging/ubuntu/site
sudo install -d /usr/local/lib/squeeze-site
sudo install -m755 update check /usr/local/lib/squeeze-site/
sudo install -m644 squeeze-site-update.{service,timer} /etc/systemd/system/
sudo systemctl daemon-reload
sudo /usr/local/lib/squeeze-site/check
sudo /usr/local/lib/squeeze-site/update --check
sudo systemctl start squeeze-site-update.service
sudo systemctl enable --now squeeze-site-update.timer
~~~

## What happens on an update

APT uses a separate file source, index cache and trusted key for the local archive. APT verifies the signed metadata, then the updater verifies the downloaded package against its SHA-256 digest. The package and activation state live under `/var/lib/squeeze-site`. It refuses a downgrade or an installation that would change additional packages. Install any new prerequisites deliberately before retrying.

Before installation, a transient unprivileged service unpacks the exact package, starts copies of the site scripts on loopback with a disposable certificate, and checks the main website, redirects, both backend health endpoints, HTTP and HTTPS catalogue bytes, ranged downloads and installer. A failed trial leaves the live listeners running. With the catalogue override present, the trial starts the candidate catalogue on port 18787 with temporary metrics. The private site selects this port when `SQUEEZE_CANDIDATE=1` and `OOBLERG_CANDIDATE=1`. The check requires catalogue events and verifies that all three processes run without libsoup. An unchanged version needs no restart.

The updater records the pending change, installs the candidate, restarts the opted-in catalogue and the two public listeners and repeats the checks against the real listeners. On failure it restores the cached previous package and checks the listeners again. On the first cutover it can remove the two package overrides and return to the original module. An interrupted activation runs recovery on the next invocation before accessing the archive. A release that failed activation stays blocked until a newer version arrives or an operator explicitly retries.

## Operations

~~~sh
systemctl list-timers squeeze-site-update.timer
journalctl -u squeeze-site-update.service -n 80
sudo /usr/local/lib/squeeze-site/check
sudo /usr/local/lib/squeeze-site/update --check
~~~

To pause future upgrades, stop the timer. Check the state of the oneshot service before performing maintenance. Preserve the cached packages and any pending transaction. After correcting a failed activation, run `sudo /usr/local/lib/squeeze-site/update --retry`. Run `python3 tests/site-update.py` from the repository root for simulated recovery tests without touching the server.
