#!/usr/bin/env python3
"""Runs the Rebecca panel inside this container (XRAY_PANEL=rebecca).

    rebecca-run.py setup   once, before supervisord starts: folders, database, admin account
    rebecca-run.py panel   the panel                      (supervisord program "rebecca")
    rebecca-run.py node    the node, which runs Xray      (supervisord program "rebecca-node")
    rebecca-run.py cli ... rebecca-cli on this container's database, e.g.  cli admin list

Rebecca's panel does not run Xray itself: a rebecca-node does. Both run here, the node
listening on 127.0.0.1 only; "node" registers it with the panel at the first start.

Variables (both optional):
    REBECCA_ADMIN_USERNAME  admin name (default: admin)
    REBECCA_ADMIN_PASSWORD  admin password, 8-72 characters. It creates the admin, and changing
                            the value later resets that admin's password. While it stays the
                            same, a password changed in the dashboard is left alone. Not set:
                            one is generated at the first start and printed once in the log.

Everything Rebecca keeps is under /var/lib/rebecca, a link to /etc/x-ui/rebecca: the one
volume serves both panels, and switching between them keeps the data of each.
"""
import hashlib
import json
import os
import re
import secrets
import sqlite3
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

DATA = "/var/lib/rebecca"
NODE_DATA = "/var/lib/rebecca-node"
DB = DATA + "/db.sqlite3"
PANEL_PORT = 2053
PANEL_URL = "http://127.0.0.1:%d" % PANEL_PORT
PANEL_DIR = "/opt/rebecca/panel"
SERVER = PANEL_DIR + "/rebecca-server"
CLI = PANEL_DIR + "/rebecca-cli"
NODE_BIN = "/opt/rebecca/agent/rebecca-node"
NODE_VERSION_FILE = "/opt/rebecca/agent/VERSION"
XRAY_DIR = "/opt/rebecca/xray"
# Remembers which admin the variables were last applied to (as a salted hash).
MARKER = DATA + "/.admin-variables.json"
# Name prefix of the short-lived admin used to register the node.
TEMP_PREFIX = "bprw-setup-"
# No 0/O and no 1/l/I, so a password read from the log is not mistyped.
ALPHABET = "abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789"

# Requests to the panel on 127.0.0.1 must never go through an HTTP proxy.
HTTP = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def say(msg):
    print("[rebecca] " + msg, flush=True)


def panel_env():
    """Environment of the panel and of rebecca-cli: both must open the same database."""
    env = {k: v for k, v in os.environ.items() if not k.startswith("UVICORN_")}
    for name in ("REBECCA_ADMIN_USERNAME", "REBECCA_ADMIN_PASSWORD", "REBECCA_ENV_FILE",
                 "DATABASE_URL"):
        env.pop(name, None)
    env.update(
        REBECCA_DATA_DIR=DATA,
        # _txlock=immediate: without it, requests that write at the same moment fail with
        # "database is locked" (HTTP 502) instead of waiting for their turn.
        SQLALCHEMY_DATABASE_URL="sqlite:///%s?_txlock=immediate" % DB,
        UVICORN_HOST="0.0.0.0",
        UVICORN_PORT=str(PANEL_PORT),
    )
    return env


def cli(*args, stdin=None, extra_env=None, check=True):
    env = panel_env()
    env.update(extra_env or {})
    done = subprocess.run([CLI, *args], env=env, input=stdin, capture_output=True,
                          text=True, timeout=180, cwd=PANEL_DIR)
    if check and done.returncode != 0:
        detail = (done.stderr or done.stdout).strip()[-500:]
        raise RuntimeError("rebecca-cli %s failed: %s" % (" ".join(args[:2]), detail))
    return done


def all_admins():
    """Every admin that is not deleted."""
    return json.loads(cli("admin", "list", "--json").stdout or "null") or []


def make_folders():
    # DATA and NODE_DATA are links into the volume, so create what they point to.
    for path in (DATA, NODE_DATA):
        target = os.path.realpath(path)
        os.makedirs(target, mode=0o700, exist_ok=True)
        os.chmod(target, 0o700)


def write_private(path, text):
    tmp = path + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(text)
    os.replace(tmp, path)


# --- admin account ------------------------------------------------------------------------

def wanted_username():
    value = os.environ.get("REBECCA_ADMIN_USERNAME", "").strip()
    if value and not re.fullmatch(r"[A-Za-z][A-Za-z0-9_.-]{2,31}", value):
        say("REBECCA_ADMIN_USERNAME ignored: use 3-32 characters from A-Z a-z 0-9 _ . - "
            "starting with a letter")
        return None
    if value.lower().startswith(TEMP_PREFIX):
        say("REBECCA_ADMIN_USERNAME ignored: names starting with %s are reserved" % TEMP_PREFIX)
        return None
    return value or None


def wanted_password():
    value = os.environ.get("REBECCA_ADMIN_PASSWORD", "").strip()
    if not value:
        return None
    if not 8 <= len(value.encode()) <= 72 or re.search(r"[\x00-\x1f\x7f]", value):
        say("REBECCA_ADMIN_PASSWORD ignored: use 8-72 characters, no control characters")
        return None
    return value


def digest(username, password, salt):
    secret = ("%s\0%s" % (username.lower(), password)).encode()
    return hashlib.pbkdf2_hmac("sha256", secret, bytes.fromhex(salt), 200000).hex()


def read_marker():
    try:
        with open(MARKER) as f:
            data = json.load(f)
        return data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return {}


def write_marker(username, password):
    data = {"username": username}
    if password is not None:
        data["salt"] = secrets.token_hex(16)
        data["digest"] = digest(username, password, data["salt"])
    write_private(MARKER, json.dumps(data))


def already_applied(marker, username, password):
    try:
        return marker["digest"] == digest(username, password, marker["salt"])
    except (KeyError, TypeError, ValueError):
        return False


def create_admin(username, password):
    # The password travels through the environment, never on the command line.
    cli("admin", "create", username, "--role", "full_access",
        extra_env={"REBECCA_ADMIN_PASSWORD": password})


def setup_admin():
    marker = read_marker()
    asked_name = wanted_username()
    password = wanted_password()
    name = asked_name or marker.get("username") or "admin"
    admins = [a for a in all_admins() if not a["username"].startswith(TEMP_PREFIX)]
    # rebecca-cli does not refuse a second admin with the same name, so look first.
    existing = next((a["username"] for a in admins if a["username"].lower() == name.lower()), None)

    if not admins:
        generated = password is None
        if generated:
            password = "".join(secrets.choice(ALPHABET) for _ in range(16))
        create_admin(name, password)
        write_marker(name, None if generated else password)
        if generated:
            say("=============================================================")
            say(" USERNAME: %s" % name)
            say(" PASSWORD: %s" % password)
            say(" Shown only this once. Change it in the dashboard, or set")
            say(" REBECCA_ADMIN_PASSWORD to replace it.")
            say("=============================================================")
        else:
            say("admin '%s' created with the password in REBECCA_ADMIN_PASSWORD" % name)
    elif password is None:
        if asked_name and not existing:
            say("there is no admin '%s'; set REBECCA_ADMIN_PASSWORD too to create it" % name)
        else:
            say("admin accounts: %s" % ", ".join(a["username"] for a in admins))
    elif already_applied(marker, name, password):
        say("admin variables unchanged since they were last applied")
    elif existing:
        cli("admin", "set-password", existing, stdin=password + "\n")
        write_marker(existing, password)
        say("password of admin '%s' set from REBECCA_ADMIN_PASSWORD" % existing)
    else:
        create_admin(name, password)
        write_marker(name, password)
        say("admin '%s' created with the password in REBECCA_ADMIN_PASSWORD" % name)


def setup():
    make_folders()
    say("preparing the database ...")
    cli("migrate", "up")
    setup_admin()
    say("dashboard: https://<your domain>/dashboard/  (the domain must point to port %d)"
        % PANEL_PORT)


# --- the node -----------------------------------------------------------------------------

def local_node():
    """(port, api_port, certificate, key) of the node on this machine, or None."""
    if not os.path.exists(DB):
        return None
    con = sqlite3.connect("file:%s?mode=rw" % DB, uri=True, timeout=30)
    try:
        return con.execute(
            "SELECT port, api_port, certificate, certificate_key FROM nodes "
            "WHERE address IN ('127.0.0.1', 'localhost') "
            "AND LOWER(COALESCE(status, '')) <> 'deleted' ORDER BY id LIMIT 1").fetchone()
    finally:
        con.close()


def panel_is_up():
    try:
        with HTTP.open(PANEL_URL + "/__rebecca_go/healthz", timeout=5) as reply:
            return reply.status == 200
    except (OSError, urllib.error.URLError):
        return False


def post(path, body, headers):
    request = urllib.request.Request(PANEL_URL + path, data=body, headers=headers, method="POST")
    try:
        with HTTP.open(request, timeout=60) as reply:
            return json.load(reply)
    except urllib.error.HTTPError as err:
        detail = err.read(300).decode(errors="replace")
        raise RuntimeError("POST %s answered %s: %s" % (path, err.code, detail)) from None


def register_local_node():
    """Adds the node through the panel's API, signed in as an admin that exists only for this.

    The owner's password is not used: it may have been changed in the dashboard."""
    for admin in all_admins():
        if admin["username"].startswith(TEMP_PREFIX):   # left over from an interrupted start
            cli("admin", "delete", admin["username"], "--yes", check=False)
    name = TEMP_PREFIX + secrets.token_hex(4)
    password = secrets.token_urlsafe(24)
    create_admin(name, password)
    try:
        form = urllib.parse.urlencode({"username": name, "password": password}).encode()
        token = post("/api/admin/token", form,
                     {"Content-Type": "application/x-www-form-urlencoded"})["access_token"]
        node = {"name": "local", "address": "127.0.0.1", "port": 62050, "api_port": 62051,
                "usage_coefficient": 1}
        headers = {"Authorization": "Bearer " + token, "Content-Type": "application/json"}
        try:
            post("/api/node", json.dumps(node).encode(), headers)
        except RuntimeError:
            # The name may still be taken, for instance by a node that was removed.
            node["name"] = "local-" + secrets.token_hex(3)
            post("/api/node", json.dumps(node).encode(), headers)
        say("local node '%s' added to the panel" % node["name"])
    finally:
        cli("admin", "delete", name, "--yes", check=False)


def run_node():
    make_folders()
    deadline = time.monotonic() + 180
    registered = False   # never add a second node from the same run
    while True:
        try:
            # A node the panel already knows starts at once, even while the panel is down.
            node = local_node()
            if node:
                break
            if not registered and panel_is_up():
                register_local_node()
                registered = True
                continue
        except Exception as err:
            say("could not set up the local node yet: %s" % err)
            time.sleep(30)
        if time.monotonic() > deadline:
            sys.exit("[rebecca] the local node is not ready; trying again")
        time.sleep(2)

    port, api_port, certificate, key = node
    if not certificate or not key:
        time.sleep(30)
        sys.exit("[rebecca] the local node has no certificate; remove it in the dashboard "
                 "and restart this service")
    cert_file = NODE_DATA + "/ssl_cert.pem"
    write_private(cert_file, certificate)
    write_private(NODE_DATA + "/ssl_key.pem", key)

    with open(NODE_VERSION_FILE) as f:
        version = f.read().strip()
    # A clean environment on purpose: a stray SSL_CERT_FILE or XRAY_* variable would change
    # which certificates and files the node and Xray use.
    env = {name: os.environ[name] for name in ("PATH", "HOME", "TZ") if name in os.environ}
    env.update(
        REBECCA_DATA_DIR=NODE_DATA,
        SERVICE_HOST="127.0.0.1",
        SERVICE_PORT=str(port),
        XRAY_API_HOST="127.0.0.1",
        XRAY_API_PORT=str(api_port),
        SSL_CLIENT_CERT_FILE=cert_file,
        XRAY_EXECUTABLE_PATH=XRAY_DIR + "/xray",
        XRAY_ASSETS_PATH=XRAY_DIR,
        NODE_VERSION=version,
    )
    sys.stdout.flush()
    os.execve(NODE_BIN, [NODE_BIN], env)


def run_panel():
    os.chdir(PANEL_DIR)   # the panel finds its templates in the working directory
    os.execve(SERVER, [SERVER], panel_env())


def run_cli(args):
    env = panel_env()
    os.chdir(PANEL_DIR)
    os.execve(CLI, [CLI, *args], env)


if __name__ == "__main__":
    if sys.argv[1:2] == ["cli"]:
        run_cli(sys.argv[2:])
    actions = {"setup": setup, "panel": run_panel, "node": run_node}
    if len(sys.argv) != 2 or sys.argv[1] not in actions:
        sys.exit("usage: rebecca-run.py setup|panel|node|cli ...")
    try:
        actions[sys.argv[1]]()
    except Exception as err:   # one readable line in the log instead of a traceback
        sys.exit("[rebecca] %s failed: %s" % (sys.argv[1], err))
