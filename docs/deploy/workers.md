# Workers and applications

Each worker runs its own SQGI process and GLib event loop. The parent owns a TCP listener and passes it to workers. A slow or restarting worker need not stop its peers. A table in one VM is invisible to other workers and disappears on restart. Plan shared persistence before moving an in-memory example into a pool.

## Choose an entry point

On Linux and Windows, SQGI 0.3.23 and later expose the running interpreter
to the supervisor. Squeeze captures the application worker's directory while
loading the module, so you can start a relocated bundle from any directory.
Use this runtime inside the package as well as updated Squeeze scripts.
Older source installations use the script's source name and search `PATH`
for `sqgi`. An embedded host without a script runner can use a standalone server.

- Use [`squeeze serve`](../reference/cli.md#build-and-serve) for a pinned, single-file loopback module.
- Use `S.Applications()` for one or more managed applications with separate listeners, resources and budgets.
- Use `S.Supervisor` for a custom worker script where you own startup policy and isolation.

For managed Linux apps, build `make guard` with libseccomp, install util-linux with `prlimit` and `setpriv`, and run as a non-root user. On Windows install SqWin and provision the [production AppContainer](../../PRODUCTION.md#windows-production). A platform requirement that fails prevents managed startup.

## Run two apps

~~~sh
./tools/run-sqgi examples/04-workers/applications.nut 8080 8081
~~~

Wait for both workers to start, then request `http://127.0.0.1:8080/` and `http://127.0.0.1:8081/`. Each module receives only its own configuration. The news worker reads a bulletin and the status worker receives a label.

[examples/04-workers/applications.nut](../../examples/04-workers/applications.nut)

The third argument `portable` in this example explicitly selects `production=false`. The two script pins are still checked. The Linux filter still applies. On Windows this mode allows testing outside an AppContainer.

## Application options

`apps.add(name, spec)` takes a unique name and a configuration table. It snapshots the configuration, binds a listener and returns the actual port. Finish adding services before calling `apps.run()`. Names and resource keys must be HTTP tokens of 1–64 bytes. The serialized startup record, including absolute paths, must fit in 64 KiB.

| Key | Contract |
|---|---|
| `script` | Required path to a trusted Squirrel module returning a synchronous [registration function](../reference/cli.md#run-a-module) |
| `production` | Defaults to `true`. Selecting `false` creates a strict standalone server in each worker |
| `sha256` | Required in production. Lowercase 64-digit hexadecimal digest of the script bytes |
| `dependencies` | Up to 32 additional file paths mapped to SHA-256 digests. The application still imports its dependencies |
| `host`, `port` | Default `127.0.0.1` and `0`. Use a concrete numeric IP. For external binds configure TLS and call `app.allow_hosts` in the three-argument registration function |
| `tls` | [Certificate and key](tls.md#listener-options), optional `minTls` and `http2` |
| `settings` | Up to 64 UTF-8 strings, each at most 4,096 bytes. Passed as the second registration argument |
| `files` | Up to 64 entries shaped like `{path="...", maxBytes=4096}`. Use `stream=true` for a download. Passed as [handles](../guides/files.md) in the third argument |
| `secrets` | Up to 16 names mapped to file paths. Retrieve a value once during registration with `app.take_secret(name)` |
| `upstreams` | Linux only. Up to four fixed `{host="127.0.0.1", port=9000}` endpoints. IPv6 `::1` also works. Each worker gets one preconnected socket per name through `app.upstream(name)` |
| `limits` | [Per-worker caps](../../LIMITS.md) |
| `budget` | Aggregate caps divided among this application's workers |
| `pool` | Process limits and recovery settings below |

Generate pins with `S.applicationDigest(path)` during trusted release preparation. Store the expected digest separately from writable content. The parent verifies pins before binding and each worker checks again before importing. Replacements reread files. See the [production profile](../../PRODUCTION.md) for registration order and resource lifetime.

## Size a pool

`S.partition(limits, budget, workers)` divides each budget by the worker count, rounds down and applies the smaller of that share and the per-worker limit. A budget of 101 connections for two workers permits up to 50 each. Spare slots cannot move between workers.

Production partitions `connections`, `handlers`, `handshakes`, `webSockets`, `bodyReaders`, `producers`, `requestBytes`, `outputBytes` and `codecBytes` using the server defaults unless overridden. Each total must be at least the number of workers. [Rate limits](../reference/rates.md) apply independently inside each process.

| Pool option | Default | Purpose |
|---|---:|---|
| `workers` | 2 | 1–64 slots, with at most 64 across all applications |
| `memoryMiB` | 1,024 | Total, at least 512 MiB per slot. Linux virtual address space or Windows committed memory |
| `cpuSeconds` | 600 | Lifetime CPU allowance divided across slots. Windows counts user CPU time |
| `openFiles` | 1,024 | Linux descriptor limit. Omit on Windows |
| `watchdogMs` | 5,000 | Heartbeat deadline |
| `graceMs` | 12,000 | Time allowed for worker shutdown |
| `recycleMs` | 3,600,000 | Target age for rolling replacement |
| `backoffMs` | 250 | Initial retry delay. Doubles up to 30 seconds |
| `quarantineAfter` | 5 | Consecutive failures before pausing a slot |
| `quarantineMs` | 60,000 | Pause before retrying a quarantined slot |

Use [readiness and restart counters](monitoring.md#readiness) to distinguish a successful bind from a healthy service.

## Low-level supervision

Use the same script for parent and child. `S.isWorker()` selects the branch. The parent calls `pool.listen(port, host)` then `pool.run()`. The child registers routes and hands the server to `S.worker`. Reserve worker stdin and stdout for the supervisor.

[examples/04-workers/workers.nut](../../examples/04-workers/workers.nut)

Only low-level pools accept `workerEnv`, a table of application strings with uppercase `APP_` names, and `linuxSandbox`, either `"read-only"` or `"preloaded"` on Linux. This example leaves the filter off unless requested. Managed applications fix both policies. Keep application paths under trusted control and use separate OS accounts for services with different trust boundaries.
