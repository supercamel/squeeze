# Squeeze

Squeeze is an HTTPS reverse proxy and HTTP server library for [SQGI Squirrel](https://github.com/supercamel/sqgi). It lets you build a JSON API, serve a browser app, or add a local web interface to a GTK app without running a separate web server.

[**Read the Docs**](https://squeeze.readthedocs.io/en/latest/) · [Runnable examples](examples/README.md) · [API index](https://squeeze.readthedocs.io/en/latest/reference/api/)

[Patchbay issue tracker](apps/patchbay/) · [Agent guide](AGENTS.md) · [SQGI skill](https://github.com/supercamel/sqgi/tree/master/skills/sqgi) · [Stockroom dashboard](https://github.com/supercamel/sqsql/tree/main/apps/stockroom) · [llms.txt](llms.txt)

## Why use Squeeze?

- **Share one HTTPS port across services.** [Configure the Ubuntu front end](docs/deploy/service.md) with a short Squirrel script that maps each hostname to a local app.
- **Control what goes in and out of an API.** Declare which fields a route accepts and returns. Squeeze checks incoming JSON and sends only the fields you chose.
- **Send live updates.** Use WebSockets or stream a response as data becomes available.
- **Share state with a desktop app.** Squeeze uses GTK's existing event loop. In the [counter example](examples/README.md#gtk4-desktop-counter), a button click and an HTTP request can both update the same counter.

## Build your first app

On Ubuntu 24.04 (x86-64 or ARM64), [review the installer](https://squeeze.ooblerg.xyz/install.sh) or [set up APT manually](docs/deploy/apt.md). On other Linux desktops and Windows x64, [download the developer CLI](docs/start/portable.md). Both include SQGI.

```sh
# Ubuntu 24.04
bash -o pipefail -c 'curl -fsS https://squeeze.ooblerg.xyz/install.sh | sh'
```

```sh
squeeze new my-blog
cd my-blog
squeeze dev
```

Open the URL printed in the terminal. Try `/api/hello/Sam` to see `{"hello":"Sam"}`. Edit `public/welcome.txt`, save and refresh. Try changing the JSON route in `site.nut`. A syntax error leaves the previous version running.

Prefer a single file? Save this as `site.nut` and run `squeeze run site.nut`.

```squirrel
return function(app) {
    app.get("/hello/:name", { public = true }, @(req) "Hello, " + req.params.name + "!\n")
}
```

## Explore a complete app

[Patchbay](apps/patchbay/) is a local issue tracker with a board, list, keyboard shortcuts and an authenticated JSON API backed by SQLite. With the Squeeze and sqsql modules installed, run `sqgi apps/patchbay/main.nut --demo` to try a disposable board. The [walkthrough](apps/patchbay/README.md) follows an edit from the browser through Squeeze to an async SQLite worker.

[![Patchbay issue tracker](apps/patchbay/board.png)](apps/patchbay/)

## Ship it

From a generated project on Ubuntu, run `squeeze test` and `squeeze build` to check the app and pin its files. Then pick a destination.

- **Desktop app** — Install `sudo apt install squeeze-dev`, then run `squeeze package` for a Linux AppImage or `squeeze package --target windows` for a Windows installer. Look in `dist/`. [Customize your sqgipkg3 package](docs/start/portable.md#customize-a-desktop-package).
- **HTTPS site** — On the target machine, [deploy the project](docs/start/project.md#deploy-on-ubuntu) with `sudo squeeze deploy --domain your.domain`. Try `--domain localhost` on a fresh installation for private HTTPS.
- **Existing backend** — Run `sudo squeeze init` and `sudo squeeze enable` to [reverse proxy an existing service](docs/deploy/service.md#try-it-on-loopback). The wizard supports multiple subdomains, VPNs and automatic certificates.

## Next steps

- [Build your first JSON API](https://squeeze.readthedocs.io/en/latest/start/tutorial/) or try the [task list and browser poll](examples/README.md#3-complete-apps).
- Store app data in a SQL database with [sqsql](https://sqsql.readthedocs.io/), a separate SQGI Squirrel library. See the [examples on GitHub](https://github.com/supercamel/sqsql).
- [Route subdomains to different services](docs/deploy/proxy.md) with a single HTTPS reverse proxy.
- [Embed Squeeze in an existing app](https://squeeze.readthedocs.io/en/latest/start/embed/) and let your app run the event loop.
- See the [technical reference](REFERENCE.md) for protocol support, worker configuration, tests and benchmarks.

## Security and testing

Squeeze was built with help from frontier AI models and follows a security-first design. For example, every production route must declare who can access it, even when the route is public.

Defensive testing is ongoing. The [regression suite](SECURITY-REGRESSIONS.md) checks how Squeeze handles malformed requests, denied access and interrupted uploads, drawing on lessons from real incidents in other web servers and frameworks.

`squeeze run` listens only on your machine. Before making a service public, review the [production guide](PRODUCTION.md) and [operating limits](LIMITS.md).
