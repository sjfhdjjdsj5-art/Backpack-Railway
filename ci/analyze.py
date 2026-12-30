import re, sys, collections
def load(path, want_dst53):
    out = []
    for l in open(path, errors="replace"):
        m = re.match(r"(\d+\.\d+) .*?IP (\S+)\.(\d+) > (\S+)\.(\d+): (\d+)\S* (.*)\((\d+)\)\s*$", l)
        if m: t, s, sp, d, dp, i, rest, n = m.groups(); out.append((float(t), int(sp), int(dp), i, int(n), rest))
    return [p for p in out if (p[2] == 53) == want_dst53]
srv_r, srv_q = load(sys.argv[1], False), load(sys.argv[1], True)
cli_r = load(sys.argv[2], False)
have = collections.Counter((p[3], p[4]) for p in cli_r)
qname = {}
for p in srv_q:
    m = re.search(r"(TXT|NULL|CNAME|MX|AAAA|A)\? (\S+)", p[5])
    if m: qname[p[3]] = (m[1], "t." if ".t.example" in m[2] else "m." if ".m.example" in m[2] else "other", len(m[2]))
rows = []
for p in srv_r:
    k = (p[3], p[4]); ok = have[k] > 0
    if ok: have[k] -= 1
    rows.append((p, ok))
def table(title, key):
    d = collections.defaultdict(lambda: [0, 0])
    for p, ok in rows:
        d[key(p)][0] += 1; d[key(p)][1] += not ok
    print(title, " ".join(f"{k}:{v[1]}/{v[0]}" for k, v in sorted(d.items(), key=lambda x: str(x[0]))[:40]))
print(f"replies sent={len(rows)} lost={sum(not ok for _, ok in rows)}")
table("lost by reply size:", lambda p: f"{p[4]//200*200:4}")
table("lost by tunnel/type:", lambda p: str(qname.get(p[3], ("?", "?"))[:2]))
if rows:
    t0 = rows[0][0][0]
    table("lost by 10s:", lambda p: f"{int((p[0]-t0)//10):02}")
flows = collections.defaultdict(lambda: [0, 0])
for p, ok in rows: flows[p[2]][0] += 1; flows[p[2]][1] += not ok
kinds = collections.Counter("none" if v[1] == 0 else "all" if v[1] == v[0] else "some" for v in flows.values())
print("client source ports by loss:", dict(kinds))
ql = collections.Counter()
for p, ok in rows:
    if p[3] in qname: ql[(qname[p[3]][2] // 50 * 50, ok)] += 1
print("by query name length (ok, lost):", {k: (ql[(k, True)], ql[(k, False)]) for k in sorted({a for a, _ in ql})})
