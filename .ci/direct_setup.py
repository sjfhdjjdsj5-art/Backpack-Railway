"""Panel side of the direct test: remove the panel image's own node, add a remote one reached by name."""
import subprocess, sys, time
sys.path.insert(0, sys.argv[1])
from api import Panel
env = dict(line.strip().split("=", 1) for line in open("env.sh"))
for _ in range(120):
    try:
        panel = Panel("http://%s:2053" % env["IRAN"], "e2eadmin", env["IPW"]); break
    except Exception:
        time.sleep(1)
def nodes():
    data = panel.call("GET", "/api/nodes")[1]
    return data if isinstance(data, list) else data.get("nodes", [])
for _ in range(120):
    if nodes(): break
    time.sleep(1)
for n in nodes():
    panel.call("DELETE", "/api/node/%s" % n["id"])
time.sleep(3)
subprocess.run(["docker", "exec", "ci-iran", "sh", "-c", "supervisorctl stop rebecca-node; pkill -f /opt/rebecca/xray/xray; true"], capture_output=True)
status, cert = panel.call("POST", "/api/node/certificate/new", {})
open("bundle.pem", "w").write("%s\n%s\n" % (cert["certificate"].rstrip("\n"), cert["certificate_key"].rstrip("\n")))
status, node = panel.call("POST", "/api/node", {"name": "kharej", "address": "nodeproxy.test", "port": 11105,
    "api_port": 62051, "usage_coefficient": 1, "certificate_token": cert["certificate_token"]})
print("add node:", status, node.get("status"))
