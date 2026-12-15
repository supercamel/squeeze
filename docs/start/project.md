# From a folder to a running site

[Install Squeeze with APT](../deploy/apt.md) on Ubuntu 24.04 or [download the developer CLI](portable.md#use-the-same-commands-as-the-tutorials) for Linux or Windows. Both can create and run the same project. Use the Ubuntu service package on the machine that will host it.

## Start a project

~~~sh
squeeze new my-blog
cd my-blog
squeeze dev
~~~

Open the URL printed in the terminal. Try `/api/hello/Sam` for JSON. Edit `public/welcome.txt`, save and refresh. A code or asset change starts a new copy of the app, so in-memory data resets. If a syntax error breaks registration, the last working version keeps serving while you fix it. Press Ctrl+C to stop.

The development server listens on loopback. It tries port 8080 and picks a free port if that one is busy. Use `--port 3000` to require a particular port. The terminal shows requests and errors. Use trusted code only. The development server runs in your process with your permissions.

| Project file | Purpose |
| --- | --- |
| `site.nut` | Register the routes and read the welcome text at startup |
| `public/welcome.txt` | A text asset read by the root route |
| `squeeze.json` | Project name and list of runtime files for development, deployment and packaging |
| `sqgipkg.json` | Desktop name, version, application ID, Squirrel modules and packaging options |
| `main.nut` | Start the packaged desktop app on loopback |
| `test.nut` | Exercise the greeting handler without opening a port |
| `AGENTS.md` | Give coding assistants the entry points, route guidance and verification commands. This file stays in the project directory. |
| `deploy.sh` | Run tests, build and invoke the Ubuntu deployment command |

List each additional runtime file in `dependencies` using paths relative to the project. Keep secrets outside this list. The `public` directory only contains assets that your routes explicitly serve. Declaring a dependency does not create a route.

## Check your work

~~~sh
squeeze test
squeeze build
squeeze deploy --domain localhost --dry-run
~~~

The first command executes your test code. The second checks syntax and records file hashes in `site.squeeze` without starting the app. Linux uses `sqgicheck` when installed. The last command on Ubuntu verifies the deployment inputs without installing anything. Run the build again after edits. For an existing single file use `squeeze run file.nut` or `squeeze build file.nut`.

## Deploy on Ubuntu

On the target machine, work from a trusted copy of the project. Run `squeeze test` and `squeeze build` as your own user. Then choose one of the following paths on a fresh Squeeze installation.

**Private trial** on the same machine

~~~sh
sudo squeeze deploy --domain localhost
curl -fsS --cacert /etc/squeeze/fullchain.pem https://localhost:8443/api/hello/Sam
~~~

This uses a seven-day local test certificate and binds to loopback. A browser on a different computer cannot reach it directly.

**Public site** with a domain pointing to this machine and ports 80 and 443 available

~~~sh
sudo squeeze deploy --domain blog.example.com
~~~

Replace the sample domain. Supply your contact email and review the certificate authority agreement prompt. For noninteractive use, pass `--email YOUR_EMAIL --agree-tos` only if you authorise certificate issuance and accept the CA subscriber agreement. Squeeze sets up automatic HTTPS and renewal. Confirm with `sudo squeeze doctor` and open the public URL.

Deployment installs a verified release under `/srv/squeeze/HOST/`, stages the registration in `/etc/squeeze/server.nut` and uses supervised workers. Existing deployments can be updated with the same command after rebuilding. On Linux, `sh deploy.sh --domain HOST` combines the steps. Previous release folders remain available for rollback.

Deployment can add an application to a compatible public Squirrel configuration with automatic HTTPS. It refuses pending changes, a conflicting manual site, or a switch from the private listener to a public listener. For other configurations, follow [the service guide](../deploy/service.md#add-static-files-and-squirrel-applications). Review the [production guide](../deploy/production.md) before hosting real traffic.

## Distribute a desktop app

On your Ubuntu build machine, install the optional tools once. The developer package includes the prepared Linux and Windows runtimes.

~~~sh
sudo apt install squeeze-dev
squeeze package
squeeze package --target windows
~~~

Find the AppImage and per-user Windows installer in `dist/`. Both include the route code and the files listed in the project. See [packaging options](portable.md#package-your-own-app) for details.
