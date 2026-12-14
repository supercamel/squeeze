# Squeeze

Squeeze is an HTTPS reverse proxy and HTTP server library for [SQGI Squirrel](https://github.com/supercamel/sqgi). It lets you build a JSON API, serve a browser app, or add a local web interface to a GTK app without running a separate web server.

[**Read the Docs**](https://squeeze.readthedocs.io/en/latest/) · [Runnable examples](examples/README.md) · [API index](https://squeeze.readthedocs.io/en/latest/reference/api/)

## Why use Squeeze?

- **Share one HTTPS port across services.** [Configure the Ubuntu front end](docs/deploy/service.md) with a short Squirrel script that maps each hostname to a local app.
- **Control what goes in and out of an API.** Declare which fields a route accepts and returns. Squeeze checks incoming JSON and sends only the fields you chose.
- **Send live updates.** Use WebSockets or stream a response as data becomes available.
- **Share state with a desktop app.** Squeeze uses GTK's existing event loop. In the [counter example](examples/README.md#gtk4-desktop-counter), a button click and an HTTP request can both update the same counter.

## Put an app behind HTTPS on Ubuntu

On Ubuntu 24.04 for x86-64 or ARM64, [review the installer](https://squeeze.ooblerg.xyz/install.sh) or [configure APT manually](docs/deploy/apt.md).

```sh
curl -fsS https://squeeze.ooblerg.xyz/install.sh | sh
```

With an HTTP app on port 8081 ([try this example](docs/deploy/service.md#try-it-on-loopback)), run `sudo squeeze init` and accept the defaults. Then run `sudo squeeze enable`. Try the local site with `curl -fsS --cacert /etc/squeeze/fullchain.pem https://localhost:8443/`. The wizard also supports multiple subdomains, private VPN access and [automatic HTTPS](docs/deploy/service.md#automatic-https-for-public-names).

## Try it locally

[Download the developer CLI](https://squeeze.ooblerg.xyz/#desktop) for Linux x86-64, Linux ARM64 or Windows x64. It includes SQGI. Open it to try the localhost demo, or [run and package your own app](docs/start/portable.md).

Here's a complete Squeeze app. The `:name` part of the URL becomes `req.params.name`, and the string you return is what the browser displays.

```squirrel
return function(app) {
    app.get("/hello/:name", { public = true }, @(req) "Hello, " + req.params.name + "!\n")
}
```

**Windows x64** — [Install `squeeze` with Ooblerg](https://squeeze.readthedocs.io/en/latest/start/windows/), which also installs SQGI. Save the code above as `site.nut`. Open a new PowerShell window in that folder and run

```powershell
squeeze run site.nut
```

**Linux** — [Set up SQGI with GLib and GIO](https://squeeze.readthedocs.io/en/latest/start/install/) and make sure `sqgi` is on your PATH. You can run the [included example](examples/01-basics/greetings.nut) without compiling anything.

```sh
git clone https://github.com/supercamel/squeeze.git
cd squeeze
./tools/squeeze run examples/01-basics/greetings.nut
```

**On either platform**, open [http://127.0.0.1:8080/hello/Sam](http://127.0.0.1:8080/hello/Sam). You should see **Hello, Sam!** Try changing `Sam` in the URL, then press **Ctrl+C** in the terminal to stop the server.

## Next steps

- [Build your first JSON API](https://squeeze.readthedocs.io/en/latest/start/tutorial/) or try the [task list and browser poll](examples/README.md#3-complete-apps).
- [Route subdomains to different services](docs/deploy/proxy.md) with a single HTTPS reverse proxy.
- [Embed Squeeze in an existing app](https://squeeze.readthedocs.io/en/latest/start/embed/) and let your app run the event loop.
- See the [technical reference](REFERENCE.md) for protocol support, worker configuration, tests and benchmarks.

## Security and testing

Squeeze was built with help from frontier AI models and follows a security-first design. For example, every production route must declare who can access it, even when the route is public.

Defensive testing is ongoing. The [regression suite](SECURITY-REGRESSIONS.md) checks how Squeeze handles malformed requests, denied access and interrupted uploads, drawing on lessons from real incidents in other web servers and frameworks.

`squeeze run` listens only on your machine. Before making a service public, review the [production guide](PRODUCTION.md) and [operating limits](LIMITS.md).
