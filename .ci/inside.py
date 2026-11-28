"""Runs inside the container (python3 - <action>): checks Rebecca through its own API."""
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

BASE = "http://127.0.0.1:2053"
HTTP = urllib.request.build_opener(urllib.request.ProxyHandler({}))
ADMIN = os.environ.get("ADMIN", "smokeadmin")
failed = False


def check(ok, text):
    global failed
    print(("PASS  " if ok else "FAIL  ") + text, flush=True)
    failed = failed or not ok
    return ok


def stop():
    sys.exit(1)


def token():
    form = urllib.parse.urlencode({"username": ADMIN, "password": os.environ["PW"]}).encode()
    with HTTP.open(urllib.request.Request(BASE + "/api/admin/token", data=form), timeout=60) as r:
        return json.load(r)["access_token"]


try:
    TOKEN = token()
    check(True, "admin '%s' can sign in" % ADMIN)
except Exception as err:
    check(False, "admin sign-in: %s" % err)
    stop()


def call(method, path, body=None):
    req = urllib.request.Request(
        BASE + path, method=method, data=None if body is None else json.dumps(body).encode(),
        headers={"Authorization": "Bearer " + TOKEN, "Content-Type": "application/json"})
    try:
        with HTTP.open(req, timeout=60) as r:
            status, raw = r.status, r.read()
    except urllib.error.HTTPError as err:
        status, raw = err.code, err.read()
    try:
        data = json.loads(raw)
    except ValueError:
        data = raw[:300]
    if status >= 300:
        print("      %s %s -> %s %s" % (method, path, status, str(data)[:300]))
    return status, data


def nodes():
    _, data = call("GET", "/api/nodes")
    return data if isinstance(data, list) else data.get("nodes", [])


def wait_connected():
    started = time.monotonic()
    found = []
    while time.monotonic() - started < 200:
        found = nodes()
        if found and found[0]["status"] == "connected":
            break
        time.sleep(2)
    summary = [(n["name"], n["status"], n.get("xray_version"), n.get("message")) for n in found]
    check(len(found) == 1, "exactly one node")
    return check(bool(found) and found[0]["status"] == "connected",
                 "node connected after %ds: %s" % (time.monotonic() - started, summary))


def listening(port):
    want = "%04X" % port
    for name in ("/proc/net/tcp", "/proc/net/tcp6"):
        if not os.path.exists(name):   # no IPv6 in this container
            continue
        with open(name) as f:
            for line in f.readlines()[1:]:
                parts = line.split()
                if parts[1].endswith(":" + want) and parts[3] == "0A":
                    return True
    return False


def wait_listening(port):
    for _ in range(90):
        if listening(port):
            return True
        time.sleep(1)
    return False


def traffic(link):
    """A second Xray as the user's client: SOCKS -> VLESS inbound -> internet."""
    uuid = urllib.parse.urlsplit(link).username
    config = {
        "log": {"loglevel": "warning"},
        "inbounds": [{"listen": "127.0.0.1", "port": 10808, "protocol": "socks",
                      "settings": {"udp": False}}],
        "outbounds": [{"protocol": "vless", "settings": {"vnext": [
            {"address": "127.0.0.1", "port": 2002,
             "users": [{"id": uuid, "encryption": "none"}]}]},
            "streamSettings": {"network": "tcp", "security": "none"}}],
    }
    with open("/tmp/client.json", "w") as f:
        json.dump(config, f)
    client = subprocess.Popen(["/opt/rebecca/xray/xray", "run", "-c", "/tmp/client.json"],
                              stdout=subprocess.DEVNULL, stderr=subprocess.STDOUT)
    try:
        wait_listening(10808)
        got = ""
        for _ in range(6):
            got = subprocess.run(
                ["curl", "-s", "-o", "/dev/null", "-m", "30", "-w", "%{http_code} %{size_download}",
                 "--socks5-hostname", "127.0.0.1:10808",
                 "https://raw.githubusercontent.com/XTLS/Xray-core/main/README.md"],
                capture_output=True, text=True).stdout
            if got.startswith("200"):
                break
            time.sleep(5)
        check(got.startswith("200"), "traffic through the Rebecca inbound: %s" % got)
    finally:
        client.terminate()
        client.wait()


action = sys.argv[1]
if action == "login":
    wait_connected()
elif action == "setup":
    if not wait_connected():
        stop()
    inbound = {"tag": "VLESS-TCP-2002", "listen": "127.0.0.1", "port": 2002, "protocol": "vless",
               "settings": {"clients": [], "decryption": "none"},
               "streamSettings": {"network": "tcp", "security": "none"},
               "sniffing": {"enabled": True, "destOverride": ["http", "tls"]}}
    check(call("POST", "/api/inbounds", inbound)[0] < 300, "inbound created")
    status, hosts = call("PUT", "/api/hosts", {"VLESS-TCP-2002": [
        {"remark": "via-iran", "address": "203.0.113.10", "port": 443,
         "security": "inbound_default"}]})
    if not check(status < 300, "host saved"):
        stop()
    _, me = call("GET", "/api/admin")
    status, service = call("POST", "/api/v2/services", {
        "name": "main", "hosts": [{"host_id": hosts["VLESS-TCP-2002"][0]["id"]}],
        "admin_ids": [me.get("id", 1)]})
    if not check(status < 300, "service created"):
        stop()
    status, user = call("POST", "/api/v2/users", {
        "username": "tester", "service_id": service["id"], "status": "active", "data_limit": 0})
    if not check(status < 300, "user created"):
        stop()
    link = next((x for x in user.get("links", []) if x.startswith("vless://")), "")
    check("@203.0.113.10:443" in link, "user link points at the host address and port")
    check(wait_listening(2002), "Xray listens on 127.0.0.1:2002")
    if link:
        with open("/etc/x-ui/rebecca/smoke-link", "w") as f:
            f.write(link)
        if not os.environ.get("SKIP_E2E"):
            time.sleep(10)
            traffic(link)
elif action == "verify":
    began = time.monotonic()
    check(wait_listening(2002), "Xray listens on 127.0.0.1:2002 again (%ds after the panel "
          "was healthy)" % (time.monotonic() - began))
    wait_connected()
    status, user = call("GET", "/api/user/tester")
    check(status < 300, "user still there")
    if status < 300:
        print("INFO  used traffic of the test user: %s bytes" % user.get("used_traffic"))
    if not os.environ.get("SKIP_E2E"):
        with open("/etc/x-ui/rebecca/smoke-link") as f:
            traffic(f.read())

sys.exit(1 if failed else 0)
