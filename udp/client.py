import socket, struct, sys, time, select
ip = sys.argv[1]; N = 200
def measure(run, req, resp, gap):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.connect((ip, 53)); got = set()
    def drain(wait):
        while select.select([s], [], [], wait)[0]:
            d = s.recv(4096)
            if d[:1] == b"R": got.add(struct.unpack("!H", d[3:5])[0])
    for i in range(N):
        s.send(struct.pack("!cHHH", b"R", run, i, resp) + bytes(req - 7)); drain(gap)
    drain(3); up = -1
    for _ in range(8):
        s.send(struct.pack("!cHHH", b"S", run, 0, 0))
        if select.select([s], [], [], 1)[0]:
            d = s.recv(4096)
            if d[:1] == b"S": up = struct.unpack("!H", d[3:5])[0]; break
    print(f"RESULT request={req:4} reply={resp:4} rate={int(1/gap):4}/s  arrived_at_fly={up:3}/{N}  replies_back={len(got):3}/{N}", flush=True)
run = int(time.time()) % 50000
for gap in (0.05, 0.005):
    for req, resp in [(100,100),(100,500),(100,800),(100,1000),(100,1232),(100,1300),(100,1400),(250,100),(500,100),(1000,100),(1300,100)]:
        run += 1; measure(run, req, resp, gap)
