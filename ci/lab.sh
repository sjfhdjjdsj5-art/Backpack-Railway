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


ip=$(flyctl ips list -a "$APP" --json | jq -r '.[] | with_entries(.key |= ascii_downcase) | select(.type=="v4") | .address' | head -1)
rsh() { flyctl ssh console -a "$APP" -C "$1" 2>/dev/null | tr -d '\r'; }
rsh masterdns-info | sed -n '/^[A-Z#]/p' >"$W/c.toml"
sed -i -E "s/^MAX_DOWNLOAD_MTU *=.*/MAX_DOWNLOAD_MTU = 220/; s/^MIN_DOWNLOAD_MTU *=.*/MIN_DOWNLOAD_MTU = 100/" "$W/c.toml"
grep -q "^MAX_DOWNLOAD_MTU" "$W/c.toml" || printf "MIN_DOWNLOAD_MTU = 100\nMAX_DOWNLOAD_MTU = 220\n" >>"$W/c.toml"
grep MTU "$W/c.toml" | grep DOWNLOAD
KEY=$(grep '^ENCRYPTION_KEY = ' "$W/c.toml" | cut -d'"' -f2); echo "::add-mask::$KEY"
pub=$(rsh "cat /data/server.pub" | grep -oE '^[0-9a-f]{64}' | head -1)
echo "client network: $(curl -s -m 10 https://ipinfo.io/org)"
for n in 1 2 3 4 5 6; do tunnels "$ip" "$W/c.toml" "$pub" "$SLIPGATE_PASSWORD" "$VANTAGE #$n"; stop_clients; done
echo "== result: $VANTAGE $FAILS failures"
