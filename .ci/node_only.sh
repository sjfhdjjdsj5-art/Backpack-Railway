#!/bin/bash
# End-to-end test of the node-only image: a real Rebecca panel in a second container, and a plain
# TCP forwarder standing in for Railway's TCP Proxy.
#   usage: node_only.sh NODE_IMAGE PANEL_IMAGE
set -u
IMG=$1
PANEL_IMG=$2
HERE=$(cd "$(dirname "$0")" && pwd)
W=$(mktemp -d)
NET=bprw-ci
VOL=ci-node-vol
FAILED=0
cd "$W" || exit 1
export PYTHONPATH="$HERE" PYTHONDONTWRITEBYTECODE=1

pass() { echo "PASS  $*"; }
fail() { echo "FAIL  $*"; FAILED=1; }
check() { local what=$1; shift; if "$@"; then pass "$what"; else fail "$what"; fi; }
expect() { if [ "$2" = "$3" ]; then pass "$1 ($3)"; else fail "$1: wanted '$2', got '$3'"; fi; }
cleanup() {
    docker rm -f ci-iran ci-node ci-client ci-proxy ci-x >/dev/null 2>&1
    docker volume rm "$VOL" ci-iran-vol >/dev/null 2>&1
    docker network rm "$NET" >/dev/null 2>&1
    [ -n "${HTTP_PID:-}" ] && kill "$HTTP_PID" 2>/dev/null
}
trap 'cleanup; rm -rf "$W"' EXIT
cleanup
logs() { docker logs "$1" 2>&1; }
ip_of() { docker inspect -f "{{(index .NetworkSettings.Networks \"$NET\").IPAddress}}" "$1"; }
wait_log() { local i; for i in $(seq 1 "$3"); do logs "$1" | grep -qE -- "$2" && return 0; sleep 1; done; return 1; }
no_log() { ! logs "$1" | grep -qE -- "$2"; }
listening() { # container: "address port" of every listening TCP socket
    docker exec "$1" python3 -I -c '
import socket
for f in ("/proc/net/tcp", "/proc/net/tcp6"):
    try: rows = open(f).read().split("\n")[1:]
    except FileNotFoundError: continue
    for row in rows:
        p = row.split()
        if p and p[3] == "0A":
            a, port = p[1].split(":")
            ip = socket.inet_ntoa(bytes.fromhex(a)[::-1]) if len(a) == 8 else ("::" if set(a) == {"0"} else a)
            print(ip, int(port, 16))'
}
wait_listen() { local i; for i in $(seq 1 "$3"); do listening "$1" 2>/dev/null | grep -qE " $2\$" && return 0; sleep 1; done; return 1; }
not_listening() { local out; out=$(listening "$1") && ! grep -qE " $2\$" <<<"$out"; }
public_on() { listening "$1" | grep -qE "^(::|0\.0\.0\.0) $2\$"; }

docker network create "$NET" >/dev/null || exit 1
GW=$(docker network inspect -f '{{(index .IPAM.Config 0).Gateway}}' "$NET")
python3 -c 'import secrets; print("IPW=Iran-"+secrets.token_hex(8)); print("BPW=Bp-"+secrets.token_hex(8)); print("BPATH=ir"+secrets.token_hex(7))' > env.sh
. ./env.sh

echo "=== image facts ==="
docker run --rm --entrypoint /bin/sh "$IMG" -c 'grep -E "^(NAME|VERSION_ID)=" /etc/os-release; python3 --version; /opt/rebecca/xray/xray version | head -1; du -sh /opt/rebecca'
docker image inspect "$IMG" --format 'INFO  image size: {{.Size}} bytes'
docker image inspect "$PANEL_IMG" --format 'INFO  (old combined image size: {{.Size}} bytes)'
check "only the node: no panel, tunnel or supervisor" docker run --rm --entrypoint /bin/sh "$IMG" -c '! test -e /app && ! command -v backpack && ! command -v supervisord && ! test -e /opt/rebecca/panel'
check "build tools removed" docker run --rm --entrypoint /bin/sh "$IMG" -c '! command -v curl'

echo "=== no variable ==="
docker run -d --name ci-x "$IMG" >/dev/null
check "clear message" wait_log ci-x 'NOT STARTED: REBECCA_NODE_BUNDLE is not set' 20
check "says there is no volume" wait_log ci-x 'no volume at /var/lib/rebecca-node' 1
expect "nothing listens" "" "$(listening ci-x)"
expect "then it exits with an error (the platform restarts it)" 1 "$(timeout 90 docker wait ci-x)"
docker rm -f ci-x >/dev/null

echo "=== panel ==="
docker run -d --name ci-iran --network "$NET" -v ci-iran-vol:/etc/x-ui -e XRAY_PANEL=rebecca \
    -e REBECCA_ADMIN_USERNAME=e2eadmin -e REBECCA_ADMIN_PASSWORD="$IPW" \
    -e PANEL_PATH="$BPATH" -e PANEL_PASSWORD="$BPW" "$PANEL_IMG" >/dev/null
echo "IRAN=$(ip_of ci-iran)" >> env.sh
. ./env.sh
python3 "$HERE/direct_setup.py" "$HERE" || exit 1
[ -s bundle.pem ] || exit 1
cp "$HERE/fwd.py" "$HERE/probe.py" "$HERE/certfmt.py" .
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout other_key.pem -out other_cert.pem -days 1 -subj /CN=Gozargah >/dev/null 2>&1
chmod a+rx . ; chmod a+r ./*.py ./*.pem

echo "=== bundle formats ==="
docker run --rm -v "$W:/t:ro" --entrypoint python3 "$IMG" -I /t/certfmt.py > certfmt.log 2>&1
grep -vE '^PASS' certfmt.log; echo "      $(grep -c '^PASS' certfmt.log) variants behaved"
check "bundle formats" grep -q '^ALL PASSED' certfmt.log

docker run -d --name ci-proxy --network "$NET" --network-alias nodeproxy.test -v "$W:/w:ro" --entrypoint python3 "$IMG" -I /w/fwd.py >/dev/null
probe() { docker run --rm --network "$NET" -v "$W:/w:ro" -w /w --entrypoint python3 "$IMG" -I /w/probe.py "$@"; }
node() { docker rm -f ci-node >/dev/null 2>&1; docker run -d --name ci-node --network "$NET" --network-alias node.test "$@" "$IMG" >/dev/null; }
RAIL=(-e RAILWAY_TCP_APPLICATION_PORT=62050 -e RAILWAY_TCP_PROXY_DOMAIN=nodeproxy.test -e RAILWAY_TCP_PROXY_PORT=11105)
B=(-e "REBECCA_NODE_BUNDLE=$(cat bundle.pem)")
V=(-v "$VOL:/var/lib/rebecca-node")

echo "=== node without a volume ==="
node "${B[@]}" "${RAIL[@]}"
check "bundle taken from the variable" wait_log ci-node 'install bundle taken from REBECCA_NODE_BUNDLE' 30
check "log gives the address for the panel" wait_log ci-node 'give this node the address nodeproxy\.test and the control port 11105\.' 5
check "port 62050 opens" wait_listen ci-node 62050 30
check "port 62050 is public" public_on ci-node 62050
check "panel connects through the proxy" python3 "$HERE/nodectl.py" wait connected 180
check "node accepts the seeded usage numbering" no_log ci-node 'failed to load usage spool'
check "Xray API opens" wait_listen ci-node 62051 90
expect "Xray API stays local" "127.0.0.1 62051" "$(listening ci-node | grep ' 62051$' | sort -u)"
expect "client with the node's key" accepted "$(probe bundle.pem bundle.pem)"
r=$(probe); echo "      no certificate -> $r"; check "client without a certificate is refused" grep -q '^rejected' <<<"$r"
r=$(probe other_cert.pem other_key.pem); echo "      other certificate -> $r"; check "client with another certificate is refused" grep -q '^rejected' <<<"$r"
expect "first process" tini "$(docker exec ci-node cat /proc/1/comm)"
expect "certificate and key are owner-only" "600 600" "$(docker exec ci-node stat -c %a /var/lib/rebecca-node/ssl_cert.pem /var/lib/rebecca-node/ssl_key.pem | tr '\n' ' ' | sed 's/ $//')"

echo "=== inbound (WebSocket on 0.0.0.0), user, traffic ==="
mkdir www && head -c 20971520 /dev/urandom > www/blob.bin
(cd www && exec python3 -m http.server 18080 --bind "$GW" > ../http.log 2>&1) & HTTP_PID=$!
sleep 1
python3 "$HERE/setup_ws.py" "http://$IRAN:2053" e2eadmin "$IPW" node.test "$GW" 2>&1 | sed -E 's#(vless://)[^@]+#\1<uuid>#g'
python3 - <<'PY'
import json, urllib.parse
uuid = urllib.parse.urlsplit(json.load(open("user.json"))["links"][0]).username
json.dump({"log": {"loglevel": "warning"},
  "inbounds": [{"listen": "0.0.0.0", "port": 10808, "protocol": "socks", "settings": {"udp": False}}],
  "outbounds": [{"protocol": "vless", "settings": {"vnext": [{"address": "node.test", "port": 2002, "users": [{"id": uuid, "encryption": "none"}]}]},
                 "streamSettings": {"network": "ws", "security": "none", "wsSettings": {"path": "/ws"}}}]}, open("client.json", "w"))
PY
chmod 644 client.json
check "Xray on the node opens the inbound" wait_listen ci-node 2002 90
check "the inbound is public" public_on ci-node 2002
want=$(sha256sum www/blob.bin | cut -d' ' -f1)
traffic() { # 3 downloads: client -> node.test:2002 (WebSocket) -> node's Xray -> test web server
    docker rm -f ci-client >/dev/null 2>&1
    docker run -d --name ci-client --network "$NET" -v "$W/client.json:/tmp/client.json:ro" \
        --entrypoint /opt/rebecca/xray/xray "$IMG" run -c /tmp/client.json >/dev/null
    local c i good=0; c=$(ip_of ci-client); sleep 3
    for i in 1 2 3; do
        rm -f got.bin
        curl --noproxy '' -s -m 60 --socks5-hostname "$c:10808" -o got.bin "http://$GW:18080/blob.bin"
        [ -f got.bin ] && [ "$(sha256sum got.bin | cut -d' ' -f1)" = "$want" ] && good=$((good + 1))
    done
    rm -f got.bin; docker rm -f ci-client >/dev/null 2>&1
    echo "      $good of 3 downloads of 20 MiB intact"
    [ "$good" = 3 ]
}
MiB60=62914560
check "traffic through the node" traffic
check "requests came from the node's address" grep -q "^$(ip_of ci-node) " http.log
check "panel counts the traffic (60 MiB)" python3 "$HERE/nodectl.py" usage $MiB60
docker stats --no-stream --format 'INFO  memory node: {{.MemUsage}}' ci-node
check "no private key in the log" no_log ci-node 'PRIVATE KEY-----|BEGIN CERTIFICATE'
echo "--- log of the node container ---"; logs ci-node | tail -n 25; echo "--- end of log ---"

echo "=== redeploy without a volume ==="
node "${B[@]}" "${RAIL[@]}"
check "the panel brings Xray back on its own" wait_listen ci-node 2002 300
check "traffic after the redeploy" traffic
check "panel counts it (120 MiB)" python3 "$HERE/nodectl.py" usage $((MiB60 * 2))

echo "=== with a volume ==="
node "${V[@]}" "${B[@]}" "${RAIL[@]}"
check "inbound is back" wait_listen ci-node 2002 300
check "no volume note is gone" no_log ci-node 'no volume at'
check "traffic" traffic
check "panel counts it (180 MiB)" python3 "$HERE/nodectl.py" usage $((MiB60 * 3))
docker exec ci-iran supervisorctl stop rebecca >/dev/null
node "${V[@]}"
check "saved bundle used" wait_log ci-node 'using the saved bundle' 30
check "instructions without Railway variables" wait_log ci-node 'Make port 62050 reachable' 5
check "Xray starts while the panel is down" wait_listen ci-node 2002 60
check "traffic while the panel is down" traffic
docker exec ci-iran supervisorctl start rebecca >/dev/null
for i in $(seq 1 90); do docker exec ci-iran curl -fs -o /dev/null -m 5 http://127.0.0.1:2053/__rebecca_go/healthz && break; sleep 1; done
sleep 15
check "panel reconnects when it is back" python3 "$HERE/nodectl.py" wait connected 180
check "usage includes the traffic made while it was down (240 MiB)" python3 "$HERE/nodectl.py" usage $((MiB60 * 4))

echo "=== stop and crash ==="
t0=$(date +%s); docker stop -t 30 ci-node >/dev/null; t1=$(date +%s)
echo "INFO  stop took $((t1 - t0)) s, exit code $(docker inspect -f '{{.State.ExitCode}}' ci-node)"
check "stops without waiting for the kill" test $((t1 - t0)) -lt 15
docker start ci-node >/dev/null; wait_listen ci-node 2002 60
docker exec ci-node sh -c 'kill -9 $(pidof rebecca-node)'; sleep 5
expect "the container ends when the node dies" exited "$(docker inspect -f '{{.State.Status}}' ci-node)"
docker rm -f ci-node >/dev/null
docker run -d --name ci-node --restart on-failure --network "$NET" --network-alias node.test "${V[@]}" "$IMG" >/dev/null
wait_listen ci-node 2002 60
docker exec ci-node sh -c 'kill -9 $(pidof rebecca-node)'; sleep 3
check "and comes back with a restart policy" wait_listen ci-node 2002 60
check "traffic again" traffic
check "panel counts it after the restarts (300 MiB)" python3 "$HERE/nodectl.py" usage $((MiB60 * 5))
check "saved usage file still readable" no_log ci-node 'failed to load usage spool'

echo "=== certificate that is valid but not the panel's ==="
node -e "REBECCA_NODE_BUNDLE=$(cat other_cert.pem other_key.pem)"
check "node listens" wait_listen ci-node 62050 30
sleep 10
check "the panel refuses it" sh -c "! python3 '$HERE/nodectl.py' reconnect"

echo "=== unusable variable ==="
node -e 'REBECCA_NODE_BUNDLE=-----BEGIN CERTIFICATE----- oops'
check "clear message" wait_log ci-node 'NOT STARTED: REBECCA_NODE_BUNDLE cannot be used' 30
sleep 3
check "nothing listens on 62050" not_listening ci-node 62050

echo "=== the right bundle on one line, wrong proxy port ==="
node -e "REBECCA_NODE_BUNDLE=$(tr '\n' ' ' < bundle.pem)" -e RAILWAY_TCP_APPLICATION_PORT=2053
check "wrong proxy port is reported" wait_log ci-node 'TCP Proxy points at port 2053, not 62050' 30
check "node listens" wait_listen ci-node 62050 30
sleep 5
check "panel connects again" python3 "$HERE/nodectl.py" reconnect
check "traffic" traffic
check "panel counts it on a node without saved data (360 MiB)" python3 "$HERE/nodectl.py" usage $((MiB60 * 6))

[ $FAILED = 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"
exit $FAILED
