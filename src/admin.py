"""Interactive setup and local service management for the Linux launcher."""
import argparse
import difflib
import grp
import ipaddress
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent
CLI = ROOT.parent / "tools/squeeze"
if not CLI.exists():
    CLI = ROOT.parents[3] / "bin/squeeze"
CONFIG = Path("/etc/squeeze/server.nut")
UNIT = "squeeze.service"
CTL = "/usr/bin/systemctl"
TIMER = "squeeze-acme.timer"
SERVICE_USER = ["/usr/sbin/runuser", "-u", "squeeze", "--", "/usr/bin/squeeze"]
SNAPSHOT = Path("/run/squeeze/active.json")


def ask(label, default="", validate=str):
    while True:
        value = input(label + (f" [{default}]" if default else "") + " > ").strip() or default
        try:
            if value:
                return validate(value)
        except ValueError:
            pass
        print("Please enter a valid value.")


def choose(label, choices, default):
    def check(value):
        if value not in choices:
            raise ValueError()
        return value
    return ask(f"{label} ({'/'.join(choices)})", default, check)


def hostname(value):
    value = value.lower()
    if len(value) > 253 or not all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", part)
                                    for part in value.split(".")):
        raise ValueError()
    return value


def port(value):
    if not value.isdecimal() or not 1 <= int(value) <= 65535:
        raise ValueError()
    return int(value)


def email(value):
    if not re.fullmatch(r"[a-zA-Z0-9_+.][a-zA-Z0-9_+.-]*@[a-zA-Z0-9.-]+", value):
        raise ValueError()
    hostname(value.partition("@")[2])
    return value


def exclusive(path, data, mode=0o644, group=None):
    # Expose a finished file in one step. Never overwrite an existing path.
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as stream:
        tmp = Path(stream.name)
        try:
            stream.write(data)
            stream.flush()
            if group is not None:
                os.fchown(stream.fileno(), -1, group)
            os.fchmod(stream.fileno(), mode)
            os.link(tmp, path)
        finally:
            tmp.unlink(missing_ok=True)


def test_certificate(path, temp, sites, created):
    group = grp.getgrnam("squeeze").gr_gid if path == CONFIG and os.getuid() == 0 else None
    subprocess.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "ec", "-nodes",
                    "-pkeyopt", "ec_paramgen_curve:prime256v1", "-days", "7",
                    "-subj", "/CN=localhost", "-addext",
                    "subjectAltName=" + ",".join("DNS:" + host for host in sites),
                    "-out", "fullchain.pem", "-keyout", "privkey.pem"], cwd=temp, check=True)
    for filename in ("privkey.pem", "fullchain.pem"):
        dest = path.parent / filename
        mode = (0o640 if group else 0o600) if filename == "privkey.pem" else 0o644
        exclusive(dest, (Path(temp) / filename).read_bytes(), mode, group)
        created.append(dest)


def wizard(path):
    path = path.absolute()
    if path.exists() or path.is_symlink() or path.suffix != ".nut":
        raise ValueError("Expected an unused .nut path")
    visibility = choose("Who can reach the service?", ["local", "vpn", "public"], "local")
    bind = "127.0.0.1" if visibility == "local" else "0.0.0.0"
    prefix = None
    if visibility == "vpn":
        prefix = str(ask("Allowed IPv4 network", "10.8.0.0/24", ipaddress.IPv4Network))
    listener = ask("HTTPS port", "8443" if visibility == "local" else "443", port)
    sites = {}
    while True:
        name = ask("Site hostname", "localhost" if visibility == "local" and not sites else "", hostname)
        if name in sites:
            print("That hostname already has a mapping.")
            continue
        backend = ask("Local HTTP port", str(8081 + len(sites)), port)
        if backend == listener:
            print("The listener and backend need different ports.")
            continue
        profile = choose("Application profile", ["default", "web", "realtime", "api", "uploads"], "default")
        sites[name] = (backend, profile)
        if choose("Add another site?", ["yes", "no"], "no") == "no":
            break
    choices = {"local": ["test", "files"], "vpn": ["files", "cloudflare", "rfc2136"],
               "public": ["auto", "files", "cloudflare", "rfc2136"]}[visibility]
    strategy = choose("Certificate source", choices, choices[0])
    lines = ["return function(server) {", f'    server.https({listener}, {{ bind = "{bind}" }})']
    if strategy not in ("files", "test"):
        if listener == 80 or strategy == "auto" and any(v[0] == 80 for v in sites.values()):
            raise ValueError("Reserve port 80 for HTTP validation")
        contact = ask("ACME contact email", validate=email)
        print("Enabling the service will request certificates and accept the CA subscriber agreement.")
        if strategy == "auto":
            lines.append(f'    server.acme("{contact}")')
        else:
            for host in sites:
                lines.append(f'    server.acme("{host}", {{ email = "{contact}", dns = "{strategy}" }})')
    for host, (backend, profile) in sites.items():
        opts = []
        if prefix:
            opts.append(f'allow = ["{prefix}"]')
        if profile != "default":
            opts.append(f'profile = "{profile}"')
        suffix = ", { " + ", ".join(opts) + " }" if opts else ""
        lines.append(f'    server.proxy("{host}", "http://localhost:{backend}"{suffix})')
    content = "\n".join(lines + ["}", ""])
    print(content)
    if choose("Save this configuration?", ["yes", "no"], "yes") != "yes":
        print("Cancelled. No files created.")
        return
    path.parent.mkdir(mode=0o755, parents=True, exist_ok=True)
    created = []
    try:
        with tempfile.TemporaryDirectory(dir=path.parent) as temp:
            candidate = Path(temp) / "server.nut"
            candidate.write_text(content)
            subprocess.run([CLI, "config", "--dump", "--config", candidate], check=True,
                           stdout=subprocess.DEVNULL)
            if strategy == "test":
                test_certificate(path, temp, sites, created)
            exclusive(path, content.encode())
    except Exception:
        for item in created:
            item.unlink()
        raise
    print("Created", path)
    if strategy == "test":
        print("Local test certificate expires in seven days. Use curl --cacert", path.parent / "fullchain.pem")
    elif strategy == "files":
        print("Supply fullchain.pem and privkey.pem alongside the script, readable by squeeze.")
    elif strategy != "auto":
        print(f"Install python3-certbot-dns-{strategy} and configure /etc/squeeze/dns-{strategy}.ini.")
    print("Next, run sudo squeeze enable" if path == CONFIG else f"Next, run squeeze start --config {path}")


def live():
    if SNAPSHOT.parent.exists() and not os.access(SNAPSHOT.parent, os.X_OK):
        raise ValueError("Use sudo to inspect the running service.")
    if not SNAPSHOT.exists():
        raise ValueError("No active service snapshot. Use squeeze sites --pending to inspect the script.")
    state = json.loads(SNAPSHOT.read_bytes())
    pid = subprocess.check_output([CTL, "show", "--property=MainPID", "--value", UNIT], text=True).strip()
    if not pid or pid == "0" or pid != str(state["pid"]):
        raise ValueError("Service has no current snapshot")
    return state["config"]


def normalized(plan):
    plan["sites"].sort(key=lambda site: site["host"])
    return json.dumps(plan, sort_keys=True, indent=2).splitlines()


def show(args):
    if args.command == "sites" and (args.pending or args.config or not SNAPSHOT.parent.exists()):
        pending = json.loads(subprocess.check_output([CLI, "config", "--dump", "--config", args.config or CONFIG]))
        if not args.config and not args.pending:
            print("Service inactive. Showing pending sites.", file=sys.stderr)
        plan = pending
    else:
        plan = live()
    if args.command == "sites":
        for site in plan["sites"]:
            origin = site["origin"]
            print(site["host"], "->", ", ".join(origin) if isinstance(origin, list) else origin)
    elif args.live:
        print(json.dumps(plan, indent=2))
    else:
        pending = json.loads(subprocess.check_output([CLI, "config", "--dump", "--config", args.config or CONFIG]))
        diff = difflib.unified_diff(normalized(plan), normalized(pending), "active", "pending", lineterm="")
        print("\n".join(diff) or "No pending configuration changes.")


def manage(command):
    if os.geteuid() != 0:
        raise ValueError(f"Run sudo squeeze {command} to manage the system service.")
    if command == "disable":
        subprocess.run([CTL, "disable", "--now", TIMER, UNIT], check=True)
        return
    if not CONFIG.is_file():
        raise ValueError("Missing /etc/squeeze/server.nut. Run sudo squeeze init.")
    plan = json.loads(subprocess.check_output([*SERVICE_USER, "config", "--dump"]))
    if plan["acme"]:
        subprocess.run([CTL, "start", "squeeze-acme-prepare.service"], check=True)
    subprocess.run([*SERVICE_USER, "check"], check=True)
    if command == "enable":
        if subprocess.run([CTL, "is-active", "--quiet", UNIT]).returncode == 0:
            subprocess.run([CTL, "reload", UNIT], check=True)
        else:
            subprocess.run([CTL, "start", UNIT], check=True)
        subprocess.run([CTL, "enable", UNIT], check=True)
    else:
        subprocess.run([CTL, command, UNIT], check=True)
    if plan["acme"]:
        subprocess.run([CTL, "enable", "--now", TIMER], check=True)
    elif subprocess.run([CTL, "is-enabled", "--quiet", TIMER]).returncode == 0:
        subprocess.run([CTL, "disable", "--now", TIMER], check=True)


def main():
    parser = argparse.ArgumentParser(prog="squeeze")
    commands = parser.add_subparsers(dest="command", required=True)
    deploy = commands.add_parser("deploy")
    deploy.add_argument("--domain", required=True)
    deploy.add_argument("--email")
    deploy.add_argument("--agree-tos", action="store_true")
    deploy.add_argument("--dry-run", action="store_true")
    init = commands.add_parser("init")
    mode = init.add_mutually_exclusive_group()
    mode.add_argument("--interactive", action="store_true")
    mode.add_argument("--non-interactive", action="store_true")
    init.add_argument("--config", type=Path, default=CONFIG)
    sites = commands.add_parser("sites")
    sites.add_argument("--pending", action="store_true")
    sites.add_argument("--config", type=Path)
    config = commands.add_parser("config")
    view = config.add_mutually_exclusive_group(required=True)
    view.add_argument("--diff", action="store_true")
    view.add_argument("--live", action="store_true")
    config.add_argument("--config", type=Path)
    logs = commands.add_parser("logs")
    logs.add_argument("-f", "--follow", action="store_true")
    logs.add_argument("-n", "--lines", type=int, default=50)
    for command in ("enable", "disable", "restart", "reload"):
        commands.add_parser(command)
    args = parser.parse_args()
    if args.command == "deploy":
        import runpy
        runpy.run_path(str(ROOT / "deploy.py"))["deploy"](args, sys.modules[__name__])
    elif args.command == "init":
        if args.interactive or (sys.stdin.isatty() and not args.non_interactive):
            wizard(args.config)
        else:
            args.config.parent.mkdir(mode=0o755, parents=True, exist_ok=True)
            if args.config.suffix != ".nut":
                raise ValueError("Expected a .nut path")
            exclusive(args.config, (ROOT.parent / "examples/service/server.nut").read_bytes())
            print(f"Created {args.config}. Edit the example and supply TLS credentials before starting.")
    elif args.command in ("config", "sites"):
        if getattr(args, "live", False) and args.config:
            parser.error("--live reads the running system service")
        show(args)
    elif args.command == "logs":
        if args.lines < 0:
            parser.error("expected a nonnegative line count")
        subprocess.run(["/usr/bin/journalctl", "--no-pager", "-u", UNIT, "-n", str(args.lines),
                        *(["-f"] if args.follow else [])], check=True)
    else:
        manage(args.command)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, EOFError, subprocess.CalledProcessError) as exc:
        sys.exit(f"Squeeze: {exc}")
    except KeyboardInterrupt:
        sys.exit(130)
