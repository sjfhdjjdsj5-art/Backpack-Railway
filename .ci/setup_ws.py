import json, sys, time
from api import Panel
base, user, password, iran, dest = sys.argv[1:6]
p = Panel(base, user, password)
for _ in range(60):
    st, d = p.call("GET", "/api/nodes")
    nodes = d if isinstance(d, list) else d.get("nodes", d)
    if nodes and nodes[0]["status"] == "connected": break
    time.sleep(1)
print("nodes:", [(n["name"], n["address"], n["status"], n.get("xray_version")) for n in nodes])
st, c = p.call("GET", "/api/core/config")
# test only: let the test destination (a private address) through
c["routing"]["rules"] = [r for r in c["routing"]["rules"] if "geoip:private" not in r.get("ip", [])]
for o in c["outbounds"]:
    if o.get("protocol") == "freedom":
        o["settings"] = {"finalRules": [{"action": "allow", "network": "tcp", "ip": [dest + "/32"], "port": "18080"}]}
print("core config:", p.call("PUT", "/api/core/config", c)[0])
inbound = {"tag": "VLESS-TCP-2002", "listen": "0.0.0.0", "port": 2002, "protocol": "vless",
           "settings": {"clients": [], "decryption": "none"}, "streamSettings": {"network": "ws", "security": "none", "wsSettings": {"path": "/ws"}},
           "sniffing": {"enabled": True, "destOverride": ["http", "tls"]}}
print("inbound:", p.call("POST", "/api/inbounds", inbound)[0])
st, h = p.call("PUT", "/api/hosts", {"VLESS-TCP-2002": [{"remark": "direct", "address": iran, "port": 2002, "security": "inbound_default"}]})
print("host:", st)
hid = h["VLESS-TCP-2002"][0]["id"]
st, me = p.call("GET", "/api/admin")
st, svc = p.call("POST", "/api/v2/services", {"name": "main", "hosts": [{"host_id": hid}], "admin_ids": [me.get("id", 1)]})
print("service:", st, svc.get("id") if isinstance(svc, dict) else svc)
st, u = p.call("POST", "/api/v2/users", {"username": "tester", "service_id": svc["id"], "status": "active", "data_limit": 0})
print("user:", st, u.get("status"), u.get("links"))
json.dump(u, open("user.json", "w"))
