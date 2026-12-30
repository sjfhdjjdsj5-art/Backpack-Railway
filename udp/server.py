import socket, struct
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("fly-global-services", 53))
seen = {}
while True:
    d, a = s.recvfrom(4096)
    kind, run, seq, size = struct.unpack("!cHHH", d[:7])
    if kind == b"S":   # how many requests of this run arrived
        s.sendto(struct.pack("!cHH", b"S", run, len(seen.get(run, ()))), a)
    else:
        seen.setdefault(run, set()).add(seq)
        s.sendto(d[:7] + bytes(max(0, size - 7)), a)
