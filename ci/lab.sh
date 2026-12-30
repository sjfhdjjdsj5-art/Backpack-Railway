#!/bin/bash
# Temporary: repeats the tunnels many times in a container with Fly-like latency.
set -uo pipefail
FAILS=0
ok()  { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; FAILS=$((FAILS+1)); }
TOP=$PWD W=$(mktemp -d)
git clone -q --depth 1 --branch v2026.11.18.210322-7198b45 https://github.com/masterking32/MasterDnsVPN "$W/md"
(cd "$W/md" && go build -o "$W/mdclient" ./cmd/client) || { bad "client build"; exit 1; }
GOBIN=$W go install www.bamsoftware.com/git/dnstt.git/dnstt-client@latest || bad "dnstt-client build"
F=https://raw.githubusercontent.com/kianmhz/GooseRelayVPN/v1.7.1/apps_script/Code.gs
curl -fsS "$F" -o "$W/direct"

# fetch <proxy url> : a file through a SOCKS proxy must match the direct download
fetch() { curl -sf -m 90 --proxy "$1" "$F" -o "$W/got" && cmp -s "$W/direct" "$W/got"; }

tunnels() {  # <server ip> <client toml> <dnstt public key> <password> <where>
    local ip=$1 where=$5
    cp "$2" "$W/client.toml"; echo "$ip" > "$W/client_resolvers.txt"; rm -f "$W/md.log"
    (cd "$W" && ./mdclient -config client.toml >md.log 2>&1 &)
    for i in $(seq 30); do fetch socks5h://127.0.0.1:18000 && break; sleep 4; done
    fetch socks5h://127.0.0.1:18000 && ok "$where: MasterDnsVPN carries traffic" || { bad "$where: MasterDnsVPN"; tail -25 "$W/md.log" | sed -E 's/[0-9a-f]{32}/<key>/g'; }
    echo "$3" > "$W/pub"
    "$W/dnstt-client" -udp "$ip:53" -pubkey-file "$W/pub" t.example.com 127.0.0.1:7000 >"$W/dnstt.log" 2>&1 &
    sleep 3
    fetch "socks5h://user1:$4@127.0.0.1:7000" && ok "$where: dnstt (SlipGate) carries traffic" || { bad "$where: dnstt"; tail -10 "$W/dnstt.log"; }
}
stop_clients() { pkill -f mdclient; pkill -f dnstt-client; sleep 2; }


docker build -q -t dnst . >/dev/null || { bad build; exit 1; }
run_case() {  # <label> <netem delay or none> <max udp payload or none>
    docker rm -f dtest >/dev/null 2>&1; docker volume rm -f ddata >/dev/null
    docker run -d --name dtest --cap-add NET_ADMIN -e SLIPGATE_DOMAIN=example.com -e SLIPGATE_LISTEN=0.0.0.0:53 \
        -e SLIPGATE_PASSWORD=testpass123456 -v ddata:/data dnst >/dev/null || { bad "docker run"; exit 1; }
    sleep 45
    pid=$(docker inspect -f '{{.State.Pid}}' dtest); ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' dtest)
    [ "$2" = none ] || sudo nsenter -t "$pid" -n tc qdisc add dev eth0 root netem delay "$2" limit 10000
    if [ "$3" != none ]; then
        sudo nsenter -t "$pid" -n nft add table ip lab
        sudo nsenter -t "$pid" -n nft add chain ip lab out '{ type filter hook output priority 10; }'
        sudo nsenter -t "$pid" -n nft add rule ip lab out oifname eth0 udp length \> $(($3 + 8)) counter drop
    fi
    docker exec dtest masterdns-info | sed -n '/^[A-Z#]/p' >"$W/c.toml"
    pub=$(docker exec dtest cat /data/server.pub | grep -oE '^[0-9a-f]{64}' | head -1)
    for n in 1 2 3 4; do tunnels "$ip" "$W/c.toml" "$pub" testpass123456 "$1 #$n"; stop_clients; done
    [ "$3" = none ] || sudo nsenter -t "$pid" -n nft list table ip lab | grep counter
}
run_case "no-delay" none none
run_case "delay100" 100ms none
run_case "delay100+fly-size-limit" 100ms 1372
echo "== result: $FAILS failures"
