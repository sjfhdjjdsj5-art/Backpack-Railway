"""Runs inside the new image: feeds REBECCA_NODE_BUNDLE variants to rebecca-node.py's parser."""
import importlib.util, os, ssl, subprocess, sys, tempfile
spec = importlib.util.spec_from_file_location("rn", "/usr/local/bin/rebecca-node.py")
rn = importlib.util.module_from_spec(spec); spec.loader.exec_module(rn)
bundle = open("/t/bundle.pem").read()
d = tempfile.mkdtemp(); rn.CERT = d + "/ssl_cert.pem"; rn.KEY = d + "/ssl_key.pem"
cert, key = rn.split_bundle(bundle)
assert cert + key == bundle, "normalised output differs from the panel's bundle"
a = bundle.index("-----BEGIN", 10)
c, k = bundle[:a], bundle[a:]
other_cert = open("/t/other_cert.pem").read(); other_key = open("/t/other_key.pem").read()
good = {
 "as copied": bundle, "no final newline": bundle.rstrip("\n"), "CRLF": bundle.replace("\n", "\r\n"),
 "literal \\n": bundle.replace("\n", "\\n"), "literal \\r\\n": bundle.replace("\n", "\\r\\n"),
 "one line, spaces": bundle.replace("\n", " "), "one line, no breaks": bundle.replace("\n", ""),
 "key first": k + c, "quotes around": '"' + bundle + '"', "indented": "\n".join("    " + l for l in bundle.split("\n")),
 "blank lines": bundle.replace("\n", "\n\n"), "other valid pair (EC key)": other_cert + other_key,
}
bad = {
 "only certificate": c, "only key": k, "certificate + someone else's key": c + other_key,
 "cut off in the middle": bundle[:len(bundle) // 2 + 200], "garbage": "hello", "damaged key": c + k.replace(k.split("\n")[3], k.split("\n")[3][::-1]),
 "encrypted key": c + "-----BEGIN ENCRYPTED PRIVATE KEY-----\nAAAA\n-----END ENCRYPTED PRIVATE KEY-----\n",
}
failed = 0
for name, text in good.items():
    try:
        rn.save_bundle(text)
        same = open(rn.CERT).read() + open(rn.KEY).read()
        ok = (same == bundle) if "other valid" not in name else True
        mode = oct(os.stat(rn.KEY).st_mode & 0o777)
        print("PASS " if ok and mode == "0o600" else "FAIL ", "accepted:", name, mode); failed += not ok
    except Exception as e:
        print("FAIL  rejected:", name, e); failed += 1
rn.save_bundle(bundle)
for name, text in bad.items():
    try:
        rn.save_bundle(text); print("FAIL  accepted:", name); failed += 1
    except ValueError as e:
        kept = open(rn.CERT).read() + open(rn.KEY).read() == bundle
        leaked = any(l and l in str(e) for l in k.split("\n")[1:-2])
        print("PASS " if kept and not leaked else "FAIL ", "rejected:", name, "|", str(e)[:150]); failed += (not kept) or leaked
    except Exception as e:
        print("FAIL  other error:", name, type(e).__name__, e); failed += 1
print("left over files:", sorted(os.listdir(d)))
print("ALL PASSED" if not failed else "%d FAILED" % failed)
