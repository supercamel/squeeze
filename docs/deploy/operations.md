# Operate the HTTPS service

## Inspect the running service

| Command | What it tells you |
|---|---|
| `squeeze version` | Squeeze and SQGI versions |
| `sudo squeeze sites` | Hosts and origins in the active service. With no running service, the output is labelled as pending |
| `squeeze sites --pending` | Host mappings from the script on disk |
| `sudo squeeze config --live` | Active configuration for the current systemd process |
| `sudo squeeze config --diff` | Changes from the running configuration to the proposed script |
| `squeeze config --dump` | Resolved configuration with private key paths redacted |
| `sudo -u squeeze squeeze check` | Whether the service account can load the proposed configuration and resources, without starting workers or binding ports |
| `sudo -u squeeze squeeze doctor` | Module availability, port conflicts, certificate and key checks, expiry, application files and TCP reachability for every origin |
| `squeeze status` | systemd state, process and last service messages |
| `sudo squeeze logs -f` | Startup, reload and bounded security events |
| `sudo cat /run/squeeze/metrics.json` | Active connections, admission and rate counters, updated every five seconds |

The service publishes its resolved configuration at `/run/squeeze/active.json` on startup and successful reload. The CLI checks the recorded process ID against systemd. The diff compares resolved, redacted settings. It omits comments, private key path changes and file contents. Check expiry and test a new TLS connection after rotating a certificate.

Run `sudo squeeze doctor` to check privileged ports before startup. Repeat as the service account to catch file permission problems. A low port may require the bind capability supplied by the unit. Use `sudo squeeze logs -n 100` to see recent messages.

The on-disk view can differ from the running service after a rejected change. Check the reload result and make a request. A successful TCP probe only proves the backend accepts connections. Test its application health endpoint separately. A 421 usually means the authority or port did not match a configured site. For 502 check the origin and its HTTP response. For 504 inspect response-header latency and the site's handler deadline.

The unit runs as `squeeze` with the capability to bind low ports, a read-only system filesystem and a private temporary directory. Keep deployment files outside home directories. The service signals readiness after preparing resources and binding listeners. systemd restarts failed processes with a rate limit. A normal stop closes listeners and allows active exchanges up to ten seconds to drain.

## Manage startup

| Command | Effect |
|---|---|
| `sudo squeeze enable` | Check the script, start the service or reload it if active, then enable startup on boot |
| `sudo squeeze reload` | Apply changes without closing active requests |
| `sudo squeeze restart` | Stop and start the service, including changes to listener ports or the installed runtime |
| `sudo squeeze disable` | Stop the service and renewal timer and turn off automatic startup |

Enable, reload and restart resolve the script as the service account, prepare any requested certificates, then run `check` as that account before asking systemd to apply the change. A successful command enables the renewal timer for ACME sites or disables it when none remain. Restart interrupts service and can fail to bind a new port. Check first with `doctor`.

## Add a site or rotate keys

Keep a copy of the previous script and credentials. Add the new mapping and ensure the certificate covers its name. For a separate SNI certificate, put these registrations inside the server function.

~~~squirrel
server.proxy("third.example.com", "http://localhost:8083")
server.certificate("third.example.com", "tls/third-chain.pem", "tls/third-key.pem")
~~~

The default pair covers sites without an explicit certificate. With named certificates, clients must send a known TLS server name. Deploy replacement files under new paths, make the keys readable by the service group and update the script.

~~~sh
sudo squeeze config --diff
sudo -u squeeze squeeze check
sudo squeeze reload
squeeze status
~~~

The new routing table and credentials activate together. A request already admitted keeps its selected handler. New handshakes use the new certificate. The old worker pools have time to finish admitted requests. A failed reload returns a nonzero status and leaves the previous snapshot in service. Restore the on-disk files before rebooting. Changing a listening address, HTTPS port or redirect port requires a restart.

## Automatic certificates with DNS validation

This is opt-in. Enabling issuance accepts the ACME subscriber agreement through Certbot and allows the configured DNS plugin to create challenge records. Use a domain and DNS account you administer. A private site can keep its HTTP listener off the public internet while its DNS challenge is publicly verifiable.

The package includes Certbot as a dependency. Install either `python3-certbot-dns-cloudflare` or `python3-certbot-dns-rfc2136`. Store the provider credentials in `/etc/squeeze/dns-cloudflare.ini` or `/etc/squeeze/dns-rfc2136.ini`, owned by root with mode 0600. Follow the [Cloudflare](https://certbot-dns-cloudflare.readthedocs.io/en/stable/) or [RFC 2136](https://certbot-dns-rfc2136.readthedocs.io/en/stable/) plugin instructions. Keep credentials out of the script.

Register each certificate alongside the corresponding site. Choose `cloudflare` or `rfc2136`.

~~~squirrel
server.acme("logs.example.com", { email = "admin@example.com", dns = "cloudflare" })
~~~

When authorised to issue certificates, enable the service. For an existing installation use `sudo squeeze reload` instead. Both commands request missing certificates before checking TLS files. This also applies to [public HTTP validation](service.md#automatic-https-for-public-names).

~~~sh
sudo squeeze enable
systemctl list-timers squeeze-acme.timer
sudo journalctl -u squeeze-acme-prepare.service
sudo journalctl -u squeeze-acme.service
~~~

The timer checks twice a day with a random delay of up to one hour. Finish or revert pending script changes promptly. With a running service the scheduled job stops if the resolved script differs from the active snapshot. After fixing an error, run `sudo systemctl start squeeze-acme.service` to retry.

The job uses its own Certbot state in `/var/lib/squeeze-acme`. It retains certificates until renewal is due, stages new pairs beneath `/etc/squeeze/tls`, validates the configuration as the service account and reloads an active service. Failed validation or reload restores the previous links. Monitor expiry with `doctor`. Back up the state and restrict access to old key files. To stop scheduled issuance, disable the timer with `sudo systemctl disable --now squeeze-acme.timer`.

## Move from Apache

1. Inventory each virtual host, alias, TLS pair, redirect, access rule, authentication provider, header override and upload limit. Record the working Apache configuration and rollback commands.
2. Translate each exact `ServerName` plus a root `ProxyPass` into `server.proxy`. Use `server.static_site` for a small public document root. See the [Squirrel script examples](service.md#write-a-service-script).
3. Run Squeeze on an isolated address or port 8443. Test each name with `curl --resolve`, including login, cookie isolation, uploads, redirects, WebSockets and backend failure. Verify browser origins, CSP and HTTP/2 against real clients.
4. Check for unsupported Apache features before scheduling a cutover. There is no automatic translation for `.htaccess`, arbitrary rewrite rules, Apache authentication modules, PHP handlers or path-based proxy mounts. Keep those services on Apache until their requirements are addressed.
5. With approval and a maintenance window, transfer the listener or load balancer, check every hostname and monitor the journal. Keep Apache available for rollback. If checks fail, return the listener and traffic to Apache and verify the original responses.

## Upgrade and rollback

Save the installed package, the full `/etc/squeeze` tree, application releases and their manifests together. Test the replacement package and script in a staging VM. Use `sudo apt install ./squeeze_NEW_ARCH.deb` on the target, run `check` as the service account and schedule `sudo squeeze restart` to pick up the new runtime. A reload alone keeps the existing process. Verify `squeeze version`, `status`, `doctor` and real requests.

For a configuration-only rollback restore the previous files, check and reload. For a runtime rollback restore the matching script and applications, install the retained package using `sudo apt install --allow-downgrades ./squeeze_OLD_ARCH.deb`, check and restart. Preserve any still-valid renewed certificates. Package removal leaves administrator-managed configuration and keys in place.
