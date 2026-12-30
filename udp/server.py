import os, select, socket, struct
socks = []
for port in (53, 5353):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.bind(("fly-global-services", port)); socks.append(s)
while True:
    for s in select.select(socks, [], [])[0]:
        d, a = s.recvfrom(4096)
        try:
            i = 12; labels = []
            while d[i]:
                labels.append(d[i+1:i+1+d[i]]); i += 1 + d[i]
            question = d[12:i+5]; size = int(labels[0]); dns = labels[1] == b"dns"
            if dns:   # a real TXT answer of about `size` bytes
                left = max(20, size - 12 - len(question) - 12); data = b""
                while left > 1:
                    n = min(255, left - 1); data += bytes([n]) + os.urandom(n); left -= n + 1
                out = d[:2] + struct.pack("!HHHHH", 0x8400, 1, 1, 0, 0) + question + struct.pack("!HHHIH", 0xC00C, 16, 1, 0, len(data)) + data
            else:     # the same number of bytes that is not DNS
                out = d[:2] + os.urandom(size - 2)
            s.sendto(out, a)
        except Exception:
            pass
