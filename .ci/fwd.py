"""Stands in for Railway's TCP Proxy: raw TCP, another name and port."""
import socket, threading
def pipe(a, b):
    try:
        while True:
            d = a.recv(65536)
            if not d: break
            b.sendall(d)
    except OSError:
        pass
    for s in (a, b):
        try: s.shutdown(socket.SHUT_RDWR)
        except OSError: pass
srv = socket.create_server(("0.0.0.0", 11105))
while True:
    c, _ = srv.accept()
    try:
        u = socket.create_connection(("ci-node", 62050), timeout=5); u.settimeout(None)
    except OSError:
        c.close(); continue
    for a, b in ((c, u), (u, c)):
        threading.Thread(target=pipe, args=(a, b), daemon=True).start()
