#!/bin/bash
# End-to-end test of a Backpack-Railway image: 3x-ui mode, then Rebecca node mode with a real
# Rebecca panel and a real BackPack tunnel in a second container (the "Iran" side).
#   usage: run.sh NEW_IMAGE IRAN_PANEL_IMAGE
#   OLD_IMG=...  image of the main branch: also check that its 3x-ui data survives the upgrade
set -u
IMG=$1
PANEL_IMG=$2
HERE=$(cd "$(dirname "$0")" && pwd)
W=$(mktemp -d)
NET=bprw-ci
VOL=ci-node-vol
UPG=ci-upgrade-vol
FAILED=0
cd "$W" || exit 1
export PYTHONPATH="$HERE" PYTHONDONTWRITEBYTECODE=1

pass() { echo "PASS  $*"; }
fail() { echo "FAIL  $*"; FAILED=1; }
check() { local what=$1; shift; if "$@"; then pass "$what"; else fail "$what"; fi; }
expect() { if [ "$2" = "$3" ]; then pass "$1 ($3)"; else fail "$1: wanted '$2', got '$3'"; fi; }
cleanup() {
    docker rm -f ci-iran ci-node ci-client ci-x >/dev/null 2>&1
    docker volume rm "$VOL" ci-iran-vol ci-empty-vol "$UPG" >/dev/null 2>&1
    docker network rm "$NET" >/dev/null 2>&1
    [ -n "${HTTP_PID:-}" ] && kill "$HTTP_PID" 2>/dev/null
}
trap 'cleanup; rm -rf "$W"' EXIT
cleanup

logs() { docker logs "$1" 2>&1; }
ip_of() { docker inspect -f "{{(index .NetworkSettings.Networks \"$NET\").IPAddress}}" "$1"; }
code() { docker exec "$1" curl -s -o /dev/null -m 10 -w '%{http_code}' "$2" 2>/dev/null; }
state() { docker exec "$1" supervisorctl status "$2" 2>/dev/null | awk '{print $2}'; }
wait_log() { # container pattern seconds
    local i; for i in $(seq 1 "$3"); do logs "$1" | grep -qE -- "$2" && return 0; sleep 1; done; return 1
}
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
wait_listen() { # container port seconds
    local i; for i in $(seq 1 "$3"); do listening "$1" | grep -qE " $2\$" && return 0; sleep 1; done; return 1
}
not_listening() { # container port
    local out; out=$(listening "$1") && ! grep -qE " $2\$" <<<"$out"
}
has_proc() { # container pattern
    docker exec "$1" sh -c "for p in /proc/[0-9]*; do tr '\\0' ' ' < \$p/cmdline 2>/dev/null; echo; done" | grep -v 'sh -c' | grep -qE -- "$2"
}

docker network create "$NET" >/dev/null || exit 1
GW=$(docker network inspect -f '{{(index .IPAM.Config 0).Gateway}}' "$NET")
python3 -c 'import secrets; print("IPW=Iran-"+secrets.token_hex(8)); print("BPW=Bp-"+secrets.token_hex(8)); print("BPATH=ir"+secrets.token_hex(7)); print("TOKEN="+secrets.token_hex(16))' > env.sh
. ./env.sh
KPATH=khpath1234567

echo "=== image facts ==="
docker run --rm --entrypoint /bin/sh "$IMG" -c '
    grep -E "^(NAME|VERSION_ID)=" /etc/os-release
    python3 --version; /opt/rebecca/xray/xray version | head -1
    ls -l /var/lib/rebecca-node; du -sh /opt/rebecca; ls /opt/rebecca'
docker image inspect "$IMG" --format 'image size: {{.Size}} bytes'
check "no Rebecca panel in the image" docker run --rm --entrypoint /bin/sh "$IMG" -c '! test -e /opt/rebecca/panel && ! test -e /usr/local/bin/rebecca-run.py'

echo "=== invalid XRAY_PANEL ==="
out=$(docker run --rm -e XRAY_PANEL=marzban "$IMG" 2>&1); rc=$?
expect "invalid value stops the container" 1 "$rc"
check "error message" grep -q "ERROR: XRAY_PANEL is 'marzban'" <<<"$out"

start() { # name volume extra docker args...
    local name=$1 vol=$2; shift 2
    docker run -d --name "$name" --network "$NET" -v "$vol:/etc/x-ui" \
        -e PANEL_PATH="$KPATH" -e PANEL_PASSWORD="$BPW" "$@" "$IMG" >/dev/null
}
check_common() { # container
    expect "program backpack-webui" RUNNING "$(state "$1" backpack-webui)"
    expect "program backpack-monitor" RUNNING "$(state "$1" backpack-monitor)"
    expect "BackPack panel hides the root" 404 "$(code "$1" http://127.0.0.1:7777/)"
}
check_sanaei() { # container
    local i; for i in $(seq 1 90); do [ "$(code "$1" http://127.0.0.1:2053/)" = 200 ] && break; sleep 1; done
    expect "3x-ui answers on 2053" 200 "$(code "$1" http://127.0.0.1:2053/)"
    sleep 8
    expect "program x-ui" RUNNING "$(state "$1" x-ui)"
    check_common "$1"
    check "no rebecca program" sh -c "! docker exec $1 supervisorctl status | grep -q rebecca"
    check "3x-ui runs its Xray" has_proc "$1" xray-linux
}

echo "=== sanaei (default), new volume ==="
start ci-node "$VOL"
check_sanaei ci-node
docker stats --no-stream --format 'INFO  memory sanaei: {{.MemUsage}}' ci-node
docker stop -t 20 ci-node >/dev/null && docker rm ci-node >/dev/null
xui_before=$(docker run --rm -v "$VOL:/v" --entrypoint /bin/sh "$IMG" -c 'sha256sum /v/x-ui.db | cut -d" " -f1')

echo "=== Iran side: Rebecca panel + BackPack server tunnel ==="
docker run -d --name ci-iran --network "$NET" -v ci-iran-vol:/etc/x-ui -e XRAY_PANEL=rebecca \
    -e REBECCA_ADMIN_USERNAME=e2eadmin -e REBECCA_ADMIN_PASSWORD="$IPW" \
    -e PANEL_PATH="$BPATH" -e PANEL_PASSWORD="$BPW" "$PANEL_IMG" >/dev/null
IRAN=$(ip_of ci-iran); echo "IRAN=$IRAN" >> env.sh
for i in $(seq 1 120); do
    [ "$(code ci-iran http://127.0.0.1:2053/__rebecca_go/healthz)" = 200 ] && break; sleep 1
done
check "Iran: panel, tunnel and 'Add node'" python3 "$HERE/iran_setup.py" "$HERE"
[ -s link.txt ] && [ -s bundle.pem ] || { echo "cannot continue without the link and the certificate"; logs ci-iran | tail -n 50; exit 1; }

node_run() { # volume extra docker args...
    local vol=$1; shift
    docker rm -f ci-node >/dev/null 2>&1
    start ci-node "$vol" -e TUNNEL_LINK="$(cat link.txt)" "$@"
}

echo "=== node mode, same volume as 3x-ui, no certificate yet ==="
node_run "$VOL" -e XRAY_PANEL=rebecca
check "log says why the node does not start" wait_log ci-node 'NOT STARTED: REBECCA_NODE_BUNDLE is not set' 30
sleep 5
check_common ci-node
check "no x-ui program" sh -c "! docker exec ci-node supervisorctl status | grep -qE '^x-ui'"
check "nothing listens on 62050" not_listening ci-node 62050
check "it tries again after a minute" sh -c "sleep 65; [ \$(docker logs ci-node 2>&1 | grep -c 'NOT STARTED') -ge 2 ]"

echo "=== node mode with the certificate from the panel ==="
node_run "$VOL" -e XRAY_PANEL=rebecca -e REBECCA_NODE_BUNDLE="$(cat bundle.pem)"
check "install bundle taken from the variable" wait_log ci-node 'install bundle taken from REBECCA_NODE_BUNDLE' 30
check "node listens" wait_listen ci-node 62050 30
check "panel connects through the tunnel" python3 "$HERE/nodectl.py" wait connected 150
reach() { python3 -c 'import socket,sys; socket.create_connection((sys.argv[1], int(sys.argv[2])), 5).close()' "$@" 2>/dev/null; }
check "users' port is reachable on the Iran side" reach "$IRAN" 443
check "node port bound to 127.0.0.1 is not reachable from outside the Iran server" sh -c "! python3 -c 'import socket; socket.create_connection((\"$IRAN\", 62060), 5)' 2>/dev/null"
check_common ci-node
expect "program rebecca-node" RUNNING "$(state ci-node rebecca-node)"

echo "=== inbound, host, service, user; traffic ==="
mkdir www && head -c 20971520 /dev/urandom > www/blob.bin
(cd www && exec python3 -m http.server 18080 --bind "$GW" > ../http.log 2>&1) & HTTP_PID=$!
sleep 1
python3 "$HERE/setup.py" "http://$IRAN:2053" e2eadmin "$IPW" "$IRAN" "$GW" 2>&1 | sed -E 's#(vless://)[^@]+#\1<uuid>#g'
python3 - <<'EOF'
import json, urllib.parse
env = dict(l.strip().split("=", 1) for l in open("env.sh"))
uuid = urllib.parse.urlsplit(json.load(open("user.json"))["links"][0]).username
json.dump({"log": {"loglevel": "warning"},
  "inbounds": [{"listen": "0.0.0.0", "port": 10808, "protocol": "socks", "settings": {"udp": False}}],
  "outbounds": [{"protocol": "vless", "settings": {"vnext": [{"address": env["IRAN"], "port": 443, "users": [{"id": uuid, "encryption": "none"}]}]},
                 "streamSettings": {"network": "tcp", "security": "none"}}]}, open("client.json", "w"))
EOF
chmod 644 client.json
check "Xray on the node listens on 127.0.0.1:2002" wait_listen ci-node 2002 90
want=$(sha256sum www/blob.bin | cut -d' ' -f1)
traffic() { # 3 downloads: client -> Iran:443 -> tunnel -> node's Xray -> test web server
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

ports=$(listening ci-node)
expect "node port address" "127.0.0.1 62050" "$(grep ' 62050$' <<<"$ports")"
expect "Xray API port address" "127.0.0.1 62051" "$(grep ' 62051$' <<<"$ports")"
docker stats --no-stream --format 'INFO  memory node: {{.MemUsage}}' ci-node
expect "certificate and key are owner-only" "600 600" \
    "$(docker exec ci-node sh -c 'stat -c %a /etc/x-ui/rebecca-node/ssl_cert.pem /etc/x-ui/rebecca-node/ssl_key.pem' | tr '\n' ' ' | sed 's/ $//')"
check "no certificate or key in the container log" sh -c "! docker logs ci-node 2>&1 | grep -qE 'PRIVATE KEY-----|BEGIN CERTIFICATE'"
check "no program exited or gave up" sh -c "! docker logs ci-node 2>&1 | grep -E 'exited: (rebecca-node|backpack-webui|backpack-monitor) |gave up: '"

echo "=== restart ==="
docker restart -t 20 ci-node >/dev/null
check "Xray is back after a restart" wait_listen ci-node 2002 90
check "traffic after a restart" traffic
check "panel reaches the node after a restart" python3 "$HERE/nodectl.py" reconnect
# Wait until the panel has read this traffic: rebecca-node does not save what is still unread
# when it is stopped.
check "panel counts the traffic made after the restart (120 MiB)" python3 "$HERE/nodectl.py" usage $((MiB60 * 2))

echo "=== new container, no variable, panel stopped ==="
docker exec ci-iran supervisorctl stop rebecca >/dev/null
node_run "$VOL" -e XRAY_PANEL=rebecca-node
check "saved certificate used" wait_log ci-node 'using the bundle saved in the volume' 30
check "Xray starts from the node's own copy of the config" wait_listen ci-node 2002 60
check "traffic while the panel is down" traffic
docker exec ci-iran supervisorctl start rebecca >/dev/null
for i in $(seq 1 90); do [ "$(code ci-iran http://127.0.0.1:2053/__rebecca_go/healthz)" = 200 ] && break; sleep 1; done
sleep 15
check "panel reconnects when it is back" python3 "$HERE/nodectl.py" wait connected 150
check "usage includes the traffic made while it was down (180 MiB)" python3 "$HERE/nodectl.py" usage $((MiB60 * 3))

echo "=== certificate that is valid but not the panel's ==="
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout other_key.pem -out other_cert.pem -days 1 -subj /CN=other >/dev/null 2>&1
node_run "$VOL" -e XRAY_PANEL=rebecca -e REBECCA_NODE_BUNDLE="$(cat other_cert.pem other_key.pem)"
check "node listens" wait_listen ci-node 62050 30
sleep 10
check "the panel refuses it" sh -c "! python3 '$HERE/nodectl.py' reconnect"

echo "=== unusable variable ==="
node_run "$VOL" -e XRAY_PANEL=rebecca -e REBECCA_NODE_BUNDLE='-----BEGIN CERTIFICATE----- oops'
check "clear message, no fallback to the saved files" wait_log ci-node 'NOT STARTED: REBECCA_NODE_BUNDLE cannot be used' 30
sleep 5
check "nothing listens on 62050" not_listening ci-node 62050
check_common ci-node

echo "=== the right certificate again, on one line ==="
node_run "$VOL" -e XRAY_PANEL=REBECCA -e REBECCA_NODE_BUNDLE="$(tr '\n' ' ' < bundle.pem)"
check "node listens" wait_listen ci-node 62050 30
sleep 10
check "panel connects again" python3 "$HERE/nodectl.py" reconnect
check "traffic again" traffic

echo "=== PROXY protocol on the tunnel that carries the node port ==="
python3 "$HERE/nodectl.py" pp on; sleep 15
check "with PROXY protocol the panel cannot reach the node" sh -c "! python3 '$HERE/nodectl.py' reconnect"
python3 "$HERE/nodectl.py" pp off; sleep 15
check "without it the panel connects again" python3 "$HERE/nodectl.py" reconnect
check "traffic without it" traffic

echo "--- log of the node container ---"
logs ci-node | sed "s/$BPW/<password>/g; s/$TOKEN/<token>/g" | grep -v 'GET /' | tail -n 40
echo "--- end of log ---"
docker rm -f ci-node >/dev/null

echo "=== install bundle formats ==="
chmod 644 bundle.pem other_cert.pem other_key.pem
mkdir t && cp "$HERE/certfmt.py" bundle.pem other_cert.pem other_key.pem t/ && chmod -R a+rX t
check "install bundle formats" docker run --rm -v "$W/t:/t:ro" --entrypoint python3 "$IMG" -I /t/certfmt.py

echo "=== back to sanaei on the same volume ==="
xui_after=$(docker run --rm -v "$VOL:/v" --entrypoint /bin/sh "$IMG" -c 'sha256sum /v/x-ui.db | cut -d" " -f1')
expect "node mode leaves x-ui.db untouched" "$xui_before" "$xui_after"
start ci-node "$VOL" -e XRAY_PANEL=3x-ui
check_sanaei ci-node
docker rm -f ci-node >/dev/null

if [ -n "${OLD_IMG:-}" ]; then
    echo "=== upgrade: 3x-ui data made by the image of the main branch ==="
    NEW=$IMG; IMG=$OLD_IMG
    start ci-x "$UPG"
    IMG=$NEW
    for i in $(seq 1 90); do [ "$(code ci-x http://127.0.0.1:2053/)" = 200 ] && break; sleep 1; done
    expect "old image answers" 200 "$(code ci-x http://127.0.0.1:2053/)"
    docker exec ci-x sh -c 'cd /app && ./x-ui setting -username upgradeuser -password upgrade-pass-123' >/dev/null
    docker stop -t 20 ci-x >/dev/null; docker rm ci-x >/dev/null
    start ci-x "$UPG"
    check_sanaei ci-x
    expect "3x-ui admin kept across the upgrade" upgradeuser \
        "$(docker exec ci-x python3 -c 'import sqlite3; print(sqlite3.connect("/etc/x-ui/x-ui.db").execute("select username from users").fetchone()[0])')"
fi

echo
[ "$FAILED" = 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"
exit "$FAILED"
