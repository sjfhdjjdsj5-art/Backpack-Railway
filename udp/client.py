import os, select, socket, struct, sys, time
ip = sys.argv[1]; N = 200
def measure(port, kind, size):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.connect((ip, port)); got = set()
    def drain(w):
        while select.select([s], [], [], w)[0]:
            try: got.add(s.recv(4096)[:2])
            except OSError: break
    for i in range(N):
        name = b"".join(bytes([len(l)]) + l for l in (str(size).encode(), kind.encode(), os.urandom(20).hex().encode(), b"m", b"example", b"com")) + b"\0"
        s.send(struct.pack("!HHHHHH", i, 0x0100, 1, 0, 0, 0) + name + struct.pack("!HH", 16, 1)); drain(0.02)
    drain(3)
    return len(got)
for rnd in (1, 2, 3, 4):
    for port in (53, 5353):
        for kind in ("dns", "raw"):
            r = " ".join(f"{size}b:{measure(port, kind, size):3}" for size in (200, 500, 800, 1200))
            print(f"RESULT round={rnd} port={port:4} {kind}  replies of {N}: {r}", flush=True)
