#!/bin/bash
# Test only: SlipGate + MasterDnsVPN inside the project's image, locally and on a throwaway Fly app.
set -uo pipefail
FAILS=0
ok()  { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; FAILS=$((FAILS+1)); }
W=$(mktemp -d)
git clone -q --depth 1 --branch v2026.11.18.210322-7198b45 https://github.com/masterking32/MasterDnsVPN "$W/md"
(cd "$W/md" && go build -o "$W/mdclient" ./cmd/client) || { bad "client build"; exit 1; }
GOBIN=$W go install www.bamsoftware.com/git/dnstt.git/dnstt-client@latest || bad "dnstt-client build"
F=https://raw.githubusercontent.com/kianmhz/GooseRelayVPN/v1.7.1/apps_script/Code.gs
curl -fsS "$F" -o "$W/direct"
fetch() { curl -sf -m 90 --proxy "$1" "$F" -o "$W/got" && cmp -s "$W/direct" "$W/got"; }
tunnels() {  # <server ip> <dnstt public key> <password> <where>
    local ip=$1 where=$4
    echo "$ip" > "$W/client_resolvers.txt"; rm -f "$W/md.log"
    (cd "$W" && ./mdclient -config client.toml >md.log 2>&1 &)
    for i in $(seq 20); do fetch socks5h://127.0.0.1:18000 && break; sleep 4; done
    fetch socks5h://127.0.0.1:18000 && ok "$where: MasterDnsVPN carries traffic" || { bad "$where: MasterDnsVPN"; tail -20 "$W/md.log" | sed -E 's/[0-9a-f]{32}/<key>/g'; }
    echo "$2" > "$W/pub"
    "$W/dnstt-client" -udp "$ip:53" -pubkey-file "$W/pub" t.example.com 127.0.0.1:7000 >"$W/dnstt.log" 2>&1 &
    sleep 3
    fetch "socks5h://user1:$3@127.0.0.1:7000" && ok "$where: dnstt (SlipGate) carries traffic" || { bad "$where: dnstt"; tail -10 "$W/dnstt.log"; }
    pkill -f mdclient; pkill -f dnstt-client; sleep 2
}
PASS=$(openssl rand -hex 12); echo "::add-mask::$PASS"

echo "== 1. local container"
docker build -q -t bp . >/dev/null || { docker build --progress=plain -t bp . 2>&1 | tail -60; exit 1; }
docker run -d --name sg --privileged -e SLIPGATE_DOMAIN=example.com -e SLIPGATE_PASSWORD="$PASS" \
    -e SLIPGATE_LISTEN=0.0.0.0:53 -e PANEL_PASSWORD=test-password-123 \
    -e MASTERDNS_CONFIG=$'# mine\nLOG_LEVEL = "DEBUG"\nUDP_PORT = 1' bp >/dev/null
sleep 45
logs=$(docker logs sg 2>&1)
grep -E '\[slipgate\]|ERROR|a process' <<<"$logs" | grep -v 'slipnet://' | sed -E 's/[0-9a-f]{32}/<key>/g' | head -40
ip=$(docker inspect -f '{{.NetworkSettings.IPAddress}}' sg)
[ -n "$ip" ] || ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' sg)
docker exec sg masterdns-info > "$W/client.toml"
KEY=$(grep '^ENCRYPTION_KEY = ' "$W/client.toml" | cut -d'"' -f2); [ -n "$KEY" ] && echo "::add-mask::$KEY"
[ "$(docker exec sg slipgate-links | grep -c slipnet://)" -ge 10 ] && ok "slipnet links" || bad "slipnet links"
docker exec sg grep -q '^LOG_LEVEL = "DEBUG"' /etc/x-ui/slipgate/masterdns/server_config.toml && ok "MASTERDNS_CONFIG applied" || bad "MASTERDNS_CONFIG"
PUB=$(docker exec sg cat /etc/x-ui/slipgate/server.pub | tr -d '[:space:]')
tunnels "$ip" "$PUB" "$PASS" local
gw=$(docker network inspect bridge -f '{{(index .IPAM.Config 0).Gateway}}')
python3 -m http.server 8999 >/dev/null 2>&1 & srv=$!; sleep 1
docker exec sg curl -sf -m 8 "http://$gw:8999/" >/dev/null && ok "root still reaches private addresses" || bad "root blocked"
docker exec sg setpriv --reuid=65534 --regid=65534 --clear-groups curl -sf -m 8 "http://$gw:8999/" >/dev/null && bad "non-root reached a private address" || ok "private address blocked for non-root"
docker exec sg setpriv --reuid=65534 --regid=65534 --clear-groups curl -s -m 8 http://127.0.0.1:2053/ >/dev/null && bad "non-root reached the panel" || ok "panel blocked for non-root"
kill $srv
docker restart sg >/dev/null; sleep 40
[ "$(docker exec sg masterdns-info | grep '^ENCRYPTION_KEY = ' | cut -d'"' -f2)" = "$KEY" ] && ok "key survives restart" || bad "key changed"
docker rm -f sg >/dev/null
docker run -d --name sg --privileged -e SLIPGATE_DOMAIN=example.com -e MASTERDNS=no -e SLIPGATE_LISTEN=0.0.0.0:53 bp >/dev/null
sleep 30
n=$(docker exec sg sh -c 'pgrep -f "masterdnsvpn-server -config" | wc -l'); r=$(docker exec sg sh -c 'pgrep -f "slipgate dnsrouter" | wc -l')
[ "$n" = 0 ] && [ "$r" -ge 1 ] && ok "MASTERDNS=no" || bad "MASTERDNS=no ($n $r)"
docker rm -f sg >/dev/null

echo "== 2. throwaway Fly app"
export FLY_APP_NAME=$APP SLIPGATE_DOMAIN=example.com SLIPGATE=yes SLIPGATE_PASSWORD="$PASS" PANEL_PASSWORD="p-$(openssl rand -hex 8)"
if bash deploy/fly-deploy.sh >"$W/deploy.log" 2>&1; then ok "deploy"; else bad "deploy"; tail -30 "$W/deploy.log"; echo "== result: $FAILS failures"; exit 1; fi
sleep 60
ip=$(flyctl ips list -a "$APP" --json | jq -r '.[] | with_entries(.key |= ascii_downcase) | select(.type=="v4") | .address' | head -1)
rsh() { flyctl ssh console -a "$APP" -C "$1" 2>/dev/null | tr -d '\r'; }
rsh masterdns-info | sed -n '/^[A-Z#]/p' >"$W/client.toml"
KEY=$(grep '^ENCRYPTION_KEY = ' "$W/client.toml" | cut -d'"' -f2); [ -n "$KEY" ] && echo "::add-mask::$KEY"
PUB=$(rsh "cat /etc/x-ui/slipgate/server.pub" | grep -oE '^[0-9a-f]{64}' | head -1)
flyctl logs -a "$APP" --no-tail 2>/dev/null | grep -E 'firewall|ERROR|a process|Out of memory' | head -8
tunnels "$ip" "$PUB" "$PASS" Fly
echo "== result: $FAILS failures"
exit $((FAILS > 0))
