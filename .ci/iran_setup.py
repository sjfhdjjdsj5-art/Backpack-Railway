"""Iran side of the node test: Rebecca panel (its own local node removed) + BackPack server tunnel,
then "Add node" the way the panel's UI does it. Writes link.txt, bundle.pem and node.json."""
import http.cookiejar
import json
import subprocess
import sys
import time
import urllib.parse
import urllib.request

sys.path.insert(0, sys.argv[1])   # folder with api.py
from api import Panel

env = dict(line.strip().split("=", 1) for line in open("env.sh"))
IRAN = env["IRAN"]
panel = Panel("http://%s:2053" % IRAN, "e2eadmin", env["IPW"])


def nodes():
    _, data = panel.call("GET", "/api/nodes")
    return data if isinstance(data, list) else data.get("nodes", [])


def sh(*cmd):
    return subprocess.run(["docker", "exec", "ci-iran", *cmd], capture_output=True, text=True).stdout


# --- 1. the panel image brings its own local node; the Iran panel here must only use the remote one
for _ in range(120):
    found = nodes()
    if found:
        break
    time.sleep(1)
for node in nodes():
    print("removing the local node of the panel image:", node["name"],
          panel.call("DELETE", "/api/node/%s" % node["id"])[0])
time.sleep(3)
sh("supervisorctl", "stop", "rebecca-node")
sh("sh", "-c", "pkill -f /opt/rebecca/xray/xray; true")
time.sleep(2)
left = sh("sh", "-c", "for p in /proc/[0-9]*; do tr '\\0' ' ' < $p/cmdline 2>/dev/null; echo; done | grep -E 'rebecca-node|xray run|xray/xray' | grep -v grep; true")
print("local node/xray processes left on iran:", repr(left.strip()))

# --- 2. BackPack server tunnel, through its web panel
web = urllib.request.build_opener(urllib.request.ProxyHandler({}),
                                  urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
base = "http://%s:7777/%s" % (IRAN, env["BPATH"])
web.open(base + "/login", data=urllib.parse.urlencode({"password": env["BPW"]}).encode(), timeout=30).read()
form = {"role": "server", "transport": "tcp", "name": "node-e2e", "tunnelPort": "3002",
        "token": env["TOKEN"], "ports": "443=127.0.0.1:2002,127.0.0.1:62060=127.0.0.1:62050", "preset": ""}
req = urllib.request.Request(base + "/api/tunnel/create", data=json.dumps(form).encode(),
                             headers={"Content-Type": "application/json"})
try:
    print("tunnel create:", web.open(req, timeout=60).read().decode())
except urllib.error.HTTPError as err:
    print("tunnel create failed:", err.code, err.read().decode())
    sys.exit(1)
info = json.load(web.open(base + "/api/tunnel/link?name=node-e2e&host=" + IRAN, timeout=30))
open("link.txt", "w").write(info["link"])
print("link kind:", info.get("for"), info.get("kind"), "length", len(info["link"]))

# --- 3. what the panel's "Add node" dialog does
status, cert = panel.call("POST", "/api/node/certificate/new", {})
print("certificate:", status, sorted(cert))
open("bundle.pem", "w").write("%s\n%s\n" % (cert["certificate"].rstrip("\n"), cert["certificate_key"].rstrip("\n")))
status, node = panel.call("POST", "/api/node", {
    "name": "kharej", "address": "127.0.0.1", "port": 62060, "api_port": 62051,
    "usage_coefficient": 1, "certificate_token": cert["certificate_token"]})
print("add node:", status, node.get("id"), node.get("status"), node.get("xray_config_mode"))
json.dump({"id": node.get("id")}, open("node.json", "w"))
