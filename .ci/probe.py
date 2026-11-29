"""probe.py [cert key]: does the node answer an HTTP/2 client through the proxy?"""
import socket, ssl, sys
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE
ctx.set_alpn_protocols(["h2"])
if len(sys.argv) > 1:
    ctx.load_cert_chain(sys.argv[1], sys.argv[2])
try:
    with socket.create_connection(("nodeproxy.test", 11105), timeout=10) as raw, ctx.wrap_socket(raw) as s:
        s.sendall(b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n" + b"\x00\x00\x00\x04\x00\x00\x00\x00\x00")
        got = b""
        while len(got) < 9:
            d = s.recv(64)
            if not d: break
            got += d
        print("accepted" if len(got) >= 9 else "rejected: closed")
except (ssl.SSLError, OSError) as e:
    print("rejected:", str(e)[:90])
