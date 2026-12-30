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


export FLY_APP_NAME=$APP SLIPGATE_DOMAIN=example.com SLIPGATE_PASSWORD=$(openssl rand -hex 12); echo "::add-mask::$SLIPGATE_PASSWORD"
bash deploy/fly-deploy.sh >"$W/deploy.log" 2>&1 || { bad deploy; tail -30 "$W/deploy.log"; exit 1; }
sleep 45
ip=$(flyctl ips list -a "$APP" --json | jq -r '.[] | with_entries(.key |= ascii_downcase) | select(.type=="v4") | .address' | head -1)
rsh() { flyctl ssh console -a "$APP" -C "$1" 2>/dev/null | tr -d '\r'; }
rsh "sh -c 'apt-get update -qq && apt-get install -y -qq tcpdump >/dev/null && echo tcpdump-ready'"
sudo apt-get install -y -qq tcpdump >/dev/null 2>&1; which tcpdump
rsh masterdns-info | sed -n '/^[A-Z#]/p' >"$W/c.toml"
KEY=$(grep '^ENCRYPTION_KEY = ' "$W/c.toml" | cut -d'"' -f2); echo "::add-mask::$KEY"
pub=$(rsh "cat /data/server.pub" | grep -oE '^[0-9a-f]{64}' | head -1)
count() { sudo tcpdump -n -r "$W/r.pcap" "$1" 2>/dev/null | wc -l; }
for n in 1 2 3 4 5 6; do
    flyctl ssh console -a "$APP" -C "timeout 200 tcpdump -n -U -i any -w /tmp/c.pcap udp" >/dev/null 2>&1 &
    cap=$!
    sudo timeout 200 tcpdump -n -U -i any -w "$W/r.pcap" "udp and host $ip" >/dev/null 2>&1 &
    sleep 6
    tunnels "$ip" "$W/c.toml" "$pub" "$SLIPGATE_PASSWORD" "Fly #$n"; stop_clients
    sleep 3; sudo pkill -INT -f "$W/r.pcap"; rsh "pkill -INT tcpdump"; wait $cap 2>/dev/null; sleep 2
    echo "TRIAL $n client: sent=$(count "dst host $ip and dst port 53") got_back=$(count "src host $ip and src port 53")"
    rsh "sh -c 'i=\$(tcpdump -n -r /tmp/c.pcap \"inbound and dst port 53 and not host 127.0.0.1\" 2>/dev/null | wc -l); o=\$(tcpdump -n -r /tmp/c.pcap \"outbound and src port 53 and not host 127.0.0.1\" 2>/dev/null | wc -l); echo \"TRIAL '$n' server: received=\$i sent=\$o\"; echo TRIAL '$n' loopback:; tcpdump -n -r /tmp/c.pcap host 127.0.0.1 2>/dev/null | awk \"{split(\\\$0,a,\\\" \\\"); print}\" | grep -oE \"127\\.0\\.0\\.1\\.(53[0-9]{2}) > |> 127\\.0\\.0\\.1\\.(53[0-9]{2}):\" | sort | uniq -c'"
    flyctl logs -a "$APP" --no-tail 2>/dev/null | grep -iE 'dnsrouter|router|timeout|drop|ERROR' | tail -5
done
echo "== result: $FAILS failures"
