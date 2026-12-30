#!/bin/bash
# Temporary: two containers of this image, one as the Iran server and one as the deployed app.
set -uo pipefail
FAILS=0
ok()  { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; FAILS=$((FAILS+1)); }
W=$(mktemp -d)
git clone -q --depth 1 --branch v2.2.1 https://github.com/CIAUB/C-Tunnel "$W/src"
mkdir "$W/src/cmd/mklink" && cp ci-ct/mklink.go "$W/src/cmd/mklink/main.go"
(cd "$W/src" && CGO_ENABLED=0 go build -o "$W/mklink" ./cmd/mklink) || { bad "helper build"; exit 1; }
docker network create --subnet 172.30.0.0/24 ct >/dev/null
IRAN=172.30.0.10 APP=172.30.0.11
iran() {
    docker rm -f iran >/dev/null 2>&1
    docker run -d --name iran --network ct --ip $IRAN -e BACKPACK_WEBUI=false bp >/dev/null
    sleep 8; docker cp "$W/mklink" iran:/usr/local/bin/mklink
}
app() {
    docker rm -f app >/dev/null 2>&1
    docker run -d --name app --network ct --ip $APP "$@" bp >/dev/null
    sleep 12
    docker exec -d app sh -c 'mkdir -p /tmp/w && head -c 3000000 /dev/urandom >/tmp/w/blob && exec python3 -m http.server 18081 --bind 127.0.0.1 -d /tmp/w'
    sleep 3
}
for m in tcp tcpmux ws wsmux wss wssmux udp atlas helios; do
    echo "== $m"
    iran
    link=$(docker exec iran mklink $m $IRAN $APP 2>"$W/mk.err" | tail -1)
    case "$link" in ctunnel://*) ;; *) bad "$m: no link: $(tail -3 "$W/mk.err")"; continue ;; esac
    app -e CTUNNEL_LINK="$link"
    want=$(docker exec app sha256sum /tmp/w/blob | cut -d' ' -f1)
    got=$(curl -s -m 30 --noproxy '*' http://$IRAN:18080/blob | sha256sum | cut -d' ' -f1)
    if [ "$want" = "$got" ]; then ok "$m: 3 MB through the tunnel"; else
        bad "$m: traffic"; docker logs app 2>&1 | grep -iE 'ctunnel|error' | tail -15; docker logs iran 2>&1 | grep -iE 'ctunnel|error' | tail -8; fi
    docker logs app 2>&1 | grep -q 'ctunnel://' && bad "$m: a link is in the log"
done

echo "== recovery"
docker exec app sh -c 'kill -9 $(supervisorctl pid "$(supervisorctl status | grep -o "^ctunnel-engine@[^ ]*")")'; sleep 10
[ "$(curl -s -m 20 --noproxy '*' http://$IRAN:18080/blob | wc -c)" = 3000000 ] && ok "engine restarted by itself" || bad "engine restart"
docker restart app >/dev/null; sleep 12
docker exec -d app python3 -m http.server 18081 --bind 127.0.0.1 -d /tmp/w; sleep 3
[ "$(curl -s -m 20 --noproxy '*' http://$IRAN:18080/blob | wc -c)" = 3000000 ] && ok "works after a container restart" || { bad "container restart"; docker logs app 2>&1 | tail -20; }
docker exec app supervisorctl status

echo "== connection test"
iran
docker exec -d iran sh -c "ctunnel conntest-server $IRAN >/tmp/ct.log 2>&1"; sleep 6
t=$(docker exec iran cat /tmp/ct.log | grep -o "ctunnel-test://[^']*" | head -1)
if [ -n "$t" ]; then
    app -e CTUNNEL_TEST_LINK="$t"
    for i in $(seq 56); do
        st=$(docker exec app supervisorctl status ctunnel-test)
        case "$st" in *EXITED*) break ;; esac
        sleep 10
    done
    echo "state after $((i*10))s: $st"
    out=$(docker logs app 2>&1 | grep -F '[ctunnel-test]' | sed 's/\x1b\[[0-9;?]*[A-Za-z]//g')
    echo "$out" | tail -45
    echo "-- iran side"; docker exec iran tail -c 1500 /tmp/ct.log
    grep -qiE 'recommend|best' <<<"$out" && ok "connection test finished" || bad "connection test"
else bad "no test link: $(docker exec iran tail -5 /tmp/ct.log)"; fi

echo "== refused methods and no link"
iran
link=$(docker exec -e DIRECT=1 iran mklink gre $IRAN $APP 2>"$W/mk.err" | tail -1)
case "$link" in
    ctunnel://*) app -e CTUNNEL_LINK="$link"
        docker logs app 2>&1 | grep -F '[ctunnel]' | tail -5
        st=$(docker exec app supervisorctl status); grep -q '^ctunnel-engine' <<<"$st" && bad "a kernel method was started" || ok "kernel method refused" ;;
    *) bad "no gre link: $(tail -3 "$W/mk.err")" ;;
esac
app
docker logs app 2>&1 | grep -q 'CTUNNEL_LINK is not set' && ok "off without CTUNNEL_LINK" || bad "off state"
st=$(docker exec app supervisorctl status); grep -q '^backpack-monitor .*RUNNING' <<<"$st" && ok "BackPack programs still run" || bad "backpack"
echo "== result: $FAILS failures"
exit $((FAILS > 0))
