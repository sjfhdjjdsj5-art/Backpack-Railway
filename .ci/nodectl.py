"""Talks to the Iran panel of the test.  nodectl.py wait|reconnect|usage|pp ..."""
import http.cookiejar
import json
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

from api import Panel

env = dict(line.strip().split("=", 1) for line in open("env.sh"))
panel = Panel("http://%s:2053" % env["IRAN"], "e2eadmin", env["IPW"])


def node():
    _, data = panel.call("GET", "/api/nodes")
    found = data if isinstance(data, list) else data.get("nodes", [])
    assert len(found) == 1, "expected one node, got %d" % len(found)
    return found[0]


def show(n):
    print("      node: status=%s message=%r xray=%s" % (n["status"], str(n.get("message"))[:200], n.get("xray_version")))


what = sys.argv[1]
if what == "wait":          # wait STATUS SECONDS
    started = time.monotonic()
    while True:
        n = node()
        if n["status"] == sys.argv[2] or time.monotonic() - started > int(sys.argv[3]):
            break
        time.sleep(2)
    show(n)
    sys.exit(0 if n["status"] == sys.argv[2] else 1)
if what == "reconnect":     # reconnect: exit 0 if the panel reaches the node now
    status, _ = panel.call("POST", "/api/node/%s/reconnect" % node()["id"])
    time.sleep(3)
    n = node()
    show(n)
    sys.exit(0 if status < 300 and n["status"] == "connected" else 1)
if what == "usage":         # usage MIN_BYTES: the user's traffic as the panel counts it
    wanted = int(sys.argv[2])
    started = time.monotonic()
    while True:
        _, user = panel.call("GET", "/api/user/tester")
        used = user.get("used_traffic", 0)
        if used >= wanted or time.monotonic() - started > 150:
            break
        time.sleep(5)
    print("      used_traffic=%d wanted>=%d (+2%% at most)" % (used, wanted))
    sys.exit(0 if wanted <= used <= wanted * 1.02 else 1)
if what == "pp":            # pp on|off: PROXY protocol of the Iran tunnel
    web = urllib.request.build_opener(urllib.request.ProxyHandler({}),
                                      urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
    base = "http://%s:7777/%s" % (env["IRAN"], env["BPATH"])
    web.open(base + "/login", data=urllib.parse.urlencode({"password": env["BPW"]}).encode(), timeout=30).read()
    req = urllib.request.Request(base + "/api/tunnel/edit",
                                 data=json.dumps({"name": "node-e2e", "proxyProtocol": sys.argv[2] == "on"}).encode(),
                                 headers={"Content-Type": "application/json"})
    print("      edit:", web.open(req, timeout=60).read().decode().strip()[:120])
    sys.exit(0)
sys.exit("unknown action " + what)
