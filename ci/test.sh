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

echo "== 1. local container"
docker build -q -t dnst . >/dev/null || { bad "image build"; exit 1; }
start() { docker rm -f dtest >/dev/null 2>&1; docker run -d --name dtest --cap-add NET_ADMIN -v ddata:/data -e SLIPGATE_DOMAIN=example.com -e SLIPGATE_LISTEN=0.0.0.0:53 "$@" dnst >/dev/null || { bad "docker run"; exit 1; }; sleep 45; }
start
ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' dtest)
docker logs dtest 2>&1 | grep -E 'firewall|ERROR|MasterDnsVPN client|DNS record|a process' | sed -E 's/key [0-9a-f]{32}/key <key>/'
[ "$(docker inspect -f '{{.State.Running}}' dtest)" = true ] && ok "container runs" || { bad "container stopped"; docker logs dtest 2>&1 | grep -v slipnet | tail -30; exit 1; }
docker exec dtest masterdns-info >"$W/c.toml"
PUB=$(docker exec dtest cat /data/server.pub | tr -d '[:space:]'); PASS=$(docker exec dtest cat /data/password)
tunnels "$ip" "$W/c.toml" "$PUB" "$PASS" local
echo "private-network secret" > "$W/secret"; (cd "$W" && python3 -m http.server 8099 --bind 0.0.0.0 >/dev/null 2>&1 &); sleep 2
GW=$(docker network inspect bridge -f '{{(index .IPAM.Config 0).Gateway}}')
docker exec dtest bash -c "exec 3<>/dev/tcp/$GW/8099" 2>/dev/null && ok "control: root reaches the private address" || bad "control"
for p in socks5h://127.0.0.1:18000 "socks5h://user1:$PASS@127.0.0.1:7000"; do
    body=$(curl -s -m 20 --noproxy '' --proxy "$p" "http://$GW:8099/secret")
    [ "$body" != "private-network secret" ] && ok "private address blocked via ${p##*@}" || bad "private address reachable via ${p##*@}"
    # a name that resolves to a private address gets past MasterDnsVPN's own check: the firewall must stop it
    body=$(curl -s -m 20 --noproxy '' --proxy "$p" "http://$GW.nip.io:8099/secret")
    [ "$body" != "private-network secret" ] && ok "private name blocked via ${p##*@}" || bad "private name reachable via ${p##*@}"
done
stop_clients
before=$(docker exec dtest cat /data/masterdns/encrypt_key.txt)
start
[ "$(docker exec dtest cat /data/masterdns/encrypt_key.txt)" = "$before" ] && [ "$(docker exec dtest cat /data/password)" = "$PASS" ] && ok "key and password kept" || bad "keys changed"
start -e MASTERDNS=no
[ "$(docker inspect -f '{{.State.Running}}' dtest)" = true ] && ! docker top dtest | grep -q masterdnsvpn && ok "MASTERDNS=no leaves it off" || bad "MASTERDNS=no"
start -e 'MASTERDNS_CONFIG=LOG_LEVEL = "DEBUG"
MAX_PACKETS_PER_BATCH = 7
SOCKS5_PASS = "a&b|c"'
c=$(docker exec dtest cat /data/masterdns/server_config.toml)
grep -qx 'LOG_LEVEL = "DEBUG"' <<<"$c" && grep -qx 'MAX_PACKETS_PER_BATCH = 7' <<<"$c" && grep -qxF 'SOCKS5_PASS = "a&b|c"' <<<"$c" && ok "MASTERDNS_CONFIG applied" || bad "MASTERDNS_CONFIG"
[ "$(docker inspect -f '{{.State.Running}}' dtest)" = true ] && ok "runs with custom settings" || bad "stopped with custom settings"
docker logs dtest 2>&1 | grep -q 'a&b|c' && bad "value in log" || ok "values not logged"
docker exec dtest masterdns-info >"$W/c.toml"
tunnels "$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' dtest)" "$W/c.toml" "$PUB" "$PASS" custom-config
stop_clients
# a whole config file, with Windows line ends, comments with ";" and the values the project manages
full=$(sed -e 's/^LOG_LEVEL = .*/LOG_LEVEL = "DEBUG"/' -e 's/^MAX_PACKETS_PER_BATCH = .*/MAX_PACKETS_PER_BATCH = 7/' \
    -e 's/^DOMAIN = .*/DOMAIN = ["wrong.test"]/' -e 's/^UDP_PORT = .*/UDP_PORT = 53/' -e 's/^DATA_ENCRYPTION_METHOD = .*/DATA_ENCRYPTION_METHOD = 5/' "$W/md/server_config.toml.simple"
    echo '# a; comment'; echo 'NO_SUCH_KEY = 1')
start -e "MASTERDNS_CONFIG=$(sed 's/$/\r/' <<<"$full")"
c=$(docker exec dtest cat /data/masterdns/server_config.toml)
[ "$(docker inspect -f '{{.State.Running}}' dtest)" = true ] && ok "runs with a whole config file" || { bad "whole file: stopped"; docker logs dtest 2>&1 | tail -15; }
grep -qx 'LOG_LEVEL = "DEBUG"' <<<"$c" && grep -qx 'MAX_PACKETS_PER_BATCH = 7' <<<"$c" && ok "user values used" || bad "user values"
grep -qx 'UDP_PORT = 5320' <<<"$c" && grep -qx 'DOMAIN = \["m.example.com"\]' <<<"$c" && grep -qx 'DATA_ENCRYPTION_METHOD = 2' <<<"$c" && ok "project values kept" || bad "project values"
logs=$(docker logs dtest 2>&1); grep -q 'no setting named NO_SUCH_KEY' <<<"$logs" && ok "unknown name warned" || bad "no warning"
docker exec dtest masterdns-info >"$W/c.toml"
tunnels "$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' dtest)" "$W/c.toml" "$PUB" "$PASS" whole-file
stop_clients
start -e MASTERDNS_CONFIG=garbage
[ "$(docker inspect -f '{{.State.Running}}' dtest)" = false ] && ok "garbage refused" || bad "garbage accepted"
docker rm -f dtest >/dev/null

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
echo "== 3. redeploy with MASTERDNS_CONFIG"
MASTERDNS_CONFIG='LOG_LEVEL = "DEBUG"' bash deploy/fly-deploy.sh >"$W/deploy2.log" 2>&1 && ok "redeploy" || { bad "redeploy"; tail -20 "$W/deploy2.log"; }
sleep 60
[ "$(rsh "cat /data/masterdns/server_config.toml" | grep -cx 'LOG_LEVEL = "DEBUG"')" = 1 ] && ok "Fly: MASTERDNS_CONFIG applied" || bad "Fly: MASTERDNS_CONFIG"
[ "$(rsh "cat /data/server.pub" | grep -oE '^[0-9a-f]{64}' | head -1)" = "$PUB" ] && ok "Fly: keys kept" || bad "Fly: keys changed"
tunnels "$ip" "$W/c.toml" "$PUB" "$SLIPGATE_PASSWORD" Fly-after-redeploy
stop_clients
echo "== result: $FAILS failures"
exit $((FAILS > 0))
