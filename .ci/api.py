import json, sys, time, urllib.request, urllib.parse, urllib.error
O = urllib.request.build_opener(urllib.request.ProxyHandler({}))
class Panel:
    def __init__(s, base, user, password):
        s.base = base
        form = urllib.parse.urlencode({"username": user, "password": password}).encode()
        s.token = json.load(O.open(urllib.request.Request(base + "/api/admin/token", data=form), timeout=30))["access_token"]
    def call(s, method, path, body=None, quiet=True):
        req = urllib.request.Request(s.base + path, method=method, data=None if body is None else json.dumps(body).encode(),
            headers={"Authorization": "Bearer " + s.token, "Content-Type": "application/json"})
        try:
            with O.open(req, timeout=40) as r: st, raw = r.status, r.read()
        except urllib.error.HTTPError as e: st, raw = e.code, e.read()
        try: data = json.loads(raw)
        except Exception: data = raw[:300]
        if st >= 300 or not quiet: print(method, path, "->", st, str(data)[:300])
        return st, data
def login_code(base, user, password):
    form = urllib.parse.urlencode({"username": user, "password": password}).encode()
    try:
        with O.open(urllib.request.Request(base + "/api/admin/token", data=form), timeout=30) as r: return r.status
    except urllib.error.HTTPError as e: return e.code
