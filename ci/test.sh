#!/bin/bash
# Temporary: tests the DNS tunnels in a local container, then on a throwaway Fly app.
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

echo "== 2. throwaway Fly app"
export FLY_APP_NAME=$APP SLIPGATE_DOMAIN=example.com
SLIPGATE_PASSWORD=$(openssl rand -hex 12); echo "::add-mask::$SLIPGATE_PASSWORD"; export SLIPGATE_PASSWORD
if bash deploy/fly-deploy.sh >"$W/deploy.log" 2>&1; then ok "deploy"; else bad "deploy"; tail -30 "$W/deploy.log"; echo "== result: $FAILS failures"; exit 1; fi
sleep 45
ip=$(flyctl ips list -a "$APP" --json | jq -r '.[] | with_entries(.key |= ascii_downcase) | select(.type=="v4") | .address' | head -1)
rsh() { flyctl ssh console -a "$APP" -C "$1" 2>/dev/null | tr -d '\r'; }
rsh masterdns-info | sed -n '/^[A-Z#]/p' >"$W/c.toml"
KEY=$(grep '^ENCRYPTION_KEY = ' "$W/c.toml" | cut -d'"' -f2); [ -n "$KEY" ] && echo "::add-mask::$KEY"
PUB=$(rsh "cat /data/server.pub" | grep -oE '^[0-9a-f]{64}' | head -1)
flyctl logs -a "$APP" --no-tail 2>/dev/null | grep -E 'firewall|ERROR|a process' | head -8
tunnels "$ip" "$W/c.toml" "$PUB" "$SLIPGATE_PASSWORD" Fly
stop_clients
[ "$(flyctl machines list -a "$APP" --json | jq length)" = 1 ] && ok "one machine" || bad "machine count"
probe() {  # <label>: state of the app, then both tunnels
    echo "== $1"
    flyctl machines list -a "$APP" --json | jq -c '.[] | {state, events: [.events[]? | .type + ":" + .status][0:6]}'
    rsh "ps -eo pid,etimes,pcpu,pmem,comm" | grep -E 'PID|masterdns|dnstt|slipgate|slipstream|vaydns|caddy'
    tunnels "$ip" "$W/c.toml" "$PUB" "$SLIPGATE_PASSWORD" "$1"
    stop_clients
    flyctl logs -a "$APP" --no-tail 2>/dev/null | grep -E 'ERROR|a process|Out of memory|OOM|reboot|WARN' | sed -E 's/[0-9a-f]{32}/<key>/g' | tail -8
}
probe "again-5min-after-first-deploy"
bash deploy/fly-deploy.sh >"$W/deploy2.log" 2>&1 && ok "plain redeploy" || bad "plain redeploy"
sleep 60
probe "after-plain-redeploy"
MASTERDNS_CONFIG='LOG_LEVEL = "DEBUG"' bash deploy/fly-deploy.sh >"$W/deploy3.log" 2>&1 && ok "redeploy with DEBUG" || bad "redeploy with DEBUG"
sleep 60
probe "after-DEBUG-redeploy"
MASTERDNS_CONFIG=none bash deploy/fly-deploy.sh >"$W/deploy4.log" 2>&1 && ok "redeploy back to default" || bad "redeploy default"
sleep 60
probe "after-back-to-default"
echo "== result: $FAILS failures"
exit $((FAILS > 0))
