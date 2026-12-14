"""Install verified project data. Only managed workers execute the registration."""
import fcntl
import grp
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile

APPS = Path("/srv/squeeze")


def read_file(name, limit):
    # Open each component relative to its verified parent, never following links.
    parts = name.split("/")
    if len(name) > 512 or any(not re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9_.-]*", p)
                              or p.endswith(".") for p in parts):
        raise ValueError("Invalid project path")
    parent = os.open(".", os.O_RDONLY | os.O_DIRECTORY)
    try:
        for part in parts[:-1]:
            directory = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
            os.close(parent)
            parent = directory
        fd = os.open(parts[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
        with os.fdopen(fd, "rb") as stream:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_size > limit:
                raise ValueError("Expected a regular file within the release size limit")
            data = stream.read(limit + 1)
            if len(data) > limit:
                raise ValueError("Release is too large")
            return data
    finally:
        os.close(parent)


def read_release():
    try:
        manifest = read_file("site.squeeze", 4096)
    except FileNotFoundError:
        raise ValueError("Run squeeze build in your project first.") from None
    pin = json.loads(manifest)
    if not isinstance(pin, dict) or pin.get("version") not in (1, 2):
        raise ValueError("Invalid site.squeeze")
    deps = pin.get("dependencies", {})
    if (not isinstance(deps, dict) or len(deps) > 32 or "site.nut" in deps or
            "site.squeeze" in deps or pin["version"] != (2 if deps else 1)):
        raise ValueError("Invalid dependency list")
    project = json.loads(read_file("squeeze.json", 65536))
    names = project.get("dependencies") if isinstance(project, dict) else None
    if (not isinstance(names, list) or not all(isinstance(name, str) for name in names)
            or sorted(deps) != sorted(names)):
        raise ValueError("Dependencies changed. Run squeeze build again.")
    files = {"site.squeeze": manifest}
    remaining = 32 * 1024 * 1024
    for name, digest in {"site.nut": pin.get("sha256"), **deps}.items():
        data = read_file(name, remaining)
        if hashlib.sha256(data).hexdigest() != digest:
            raise ValueError(f"{name} changed. Review it and run squeeze build again.")
        remaining -= len(data)
        files[name] = data
    return files


def script(previous, domain, manifest, contact):
    marker = f"// squeeze deploy {domain}"
    line = f'    server.application("{domain}", "{manifest}") {marker}'
    if not previous:
        if domain == "localhost":
            setup = 'server.https(8443, { bind = "127.0.0.1" })'
        elif contact:
            setup = f'server.acme("{contact}")'
        else:
            raise ValueError("Supply --email ADDRESS --agree-tos for automatic public HTTPS.")
        return "return function(server) {\n    " + setup + "\n" + line + "\n}\n"
    if not re.fullmatch(r"\s*return\s+function\s*\(\s*server\s*\)\s*\{.*\}\s*", previous, re.S):
        raise ValueError("Custom server.nut detected. Register this application manually.")
    lines = previous.splitlines(keepends=True)
    managed = [i for i, old in enumerate(lines) if old.rstrip().endswith(marker)]
    if len(managed) == 1:
        lines[managed[0]] = line + "\n"
        return "".join(lines)
    if managed:
        raise ValueError("Duplicate managed site")
    return previous.rstrip()[:-1].rstrip() + "\n" + line + "\n}\n"


def directory(path):
    path.mkdir(mode=0o755, exist_ok=True)
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid or info.st_mode & 0o022:
        raise ValueError(f"Expected an administrator-owned directory at {path}")


def verify_change(old, new, domain, manifest):
    matches = [s for s in new["sites"] if s["host"] == domain]
    if len(matches) != 1 or matches[0]["kind"] != "application" or matches[0]["origin"] != str(manifest):
        raise ValueError("Proposed configuration does not register this release")
    if domain == "localhost":
        if new["bind"] != "127.0.0.1":
            raise ValueError("Local deployment requires a loopback listener")
    elif domain not in new["acme"] or new["port"] != 443 or new["redirect"] != 80:
        raise ValueError("Public deployment requires an automatic HTTPS listener on ports 80 and 443.")
    if old:
        def others(plan):
            result = dict(plan)
            result["sites"] = [s for s in plan["sites"] if s["host"] != domain]
            for key in ("certificates", "acme"):
                result[key] = {k: v for k, v in plan[key].items() if k != domain}
            return result
        if others(old) != others(new):
            raise ValueError("Deployment would also modify other sites or listeners")


def deploy(args, admin):
    try:
        domain = admin.hostname(args.domain)
        contact = admin.email(args.email) if args.email else None
    except ValueError:
        raise ValueError("Expected a valid hostname and contact email.") from None
    local = domain == "localhost"
    if not local and ("." not in domain or domain.rsplit(".", 1)[1].isdigit()):
        raise ValueError("Use localhost or a fully qualified domain name")
    files = read_release()
    print(f"Verified {len(files)} files for {domain}", flush=True)
    if args.dry_run:
        print("No changes made. The service will run site.squeeze as a supervised application.")
        return
    if os.geteuid() != 0:
        raise ValueError("Use sudo squeeze deploy to install a verified release.")
    if not local and sys.stdin.isatty():
        if not contact and not admin.CONFIG.exists():
            contact = admin.ask("ACME contact email", validate=admin.email)
        if not args.agree_tos:
            args.agree_tos = admin.choose("Publish this site and accept the CA subscriber agreement?",
                                          ["yes", "no"], "no") == "yes"
    if not local and not args.agree_tos:
        raise ValueError("Public deployment requests a certificate. Pass --agree-tos to accept the CA subscriber agreement.")
    config = admin.CONFIG
    directory(config.parent)
    with (config.parent / ".deploy.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if config.is_symlink():
            raise ValueError("Cannot replace a symlinked server.nut")
        previous = config.read_text() if config.exists() else ""
        if config.exists() and not previous.strip():
            raise ValueError("Empty server.nut. Review it before deploying.")
        def resolve(path):
            return json.loads(subprocess.check_output([*admin.SERVICE_USER, "config", "--dump",
                                                       "--config", path]))
        old = resolve(config) if previous else None
        active = subprocess.run([admin.CTL, "is-active", "--quiet", admin.UNIT]).returncode == 0
        if active and old != admin.live():
            raise ValueError("Pending configuration changes. Reload or restore server.nut first.")
        if old and any(site["host"] == domain for site in old["sites"]):
            if not any(line.rstrip().endswith("// squeeze deploy " + domain) for line in previous.splitlines()):
                raise ValueError("This hostname is already configured. Existing sites are never replaced.")
        directory(APPS)
        base = APPS / domain
        directory(base)
        release = Path(tempfile.mkdtemp(dir=base, prefix="release-"))
        group = grp.getgrnam("squeeze").gr_gid
        created = []
        switched = False
        try:
            for name, data in files.items():
                path = release / name
                path.parent.mkdir(parents=True, exist_ok=True)
                admin.exclusive(path, data, 0o640, group)
            os.chown(release, 0, group)
            release.chmod(0o750)
            manifest = release / "site.squeeze"
            content = script(previous, domain, manifest, contact)
            with tempfile.TemporaryDirectory(dir=config.parent) as temp:
                backup = Path(temp) / "original.nut"
                if previous:
                    os.link(config, backup)
                candidate = config.parent / (Path(temp).name + ".nut")
                admin.exclusive(candidate, content.encode(), 0o640, group)
                try:
                    verify_change(old, resolve(candidate), domain, manifest)
                    if local and not previous:
                        admin.test_certificate(config, temp, [domain], created)
                    if (config.read_text() if config.exists() else "") != previous:
                        raise ValueError("Configuration changed during deployment")
                    candidate.replace(config)
                    switched = True
                    try:
                        admin.manage("reload" if active else "enable")
                    except BaseException:
                        if previous:
                            backup.replace(config)
                        else:
                            config.unlink()
                        switched = False
                        if active:
                            subprocess.run([admin.CTL, "reload", admin.UNIT], check=True)
                        else:
                            subprocess.run([admin.CTL, "stop", admin.UNIT], check=True)
                        print("Deployment failed. Previous configuration restored. Check sudo squeeze logs -n 30.",
                              file=sys.stderr)
                        raise
                finally:
                    candidate.unlink(missing_ok=True)
        except BaseException:
            if not switched:
                shutil.rmtree(release)
                for path in created:
                    path.unlink(missing_ok=True)
            raise
    print("Deployed", release)
    print("https://" + domain + (":" + str(old["port"] if old else 8443) if local else "") + "/")
    if local:
        print("Use curl --cacert /etc/squeeze/fullchain.pem to verify the local test certificate.")
