#!/bin/bash
# Smoke test of a built Backpack-Railway image in both panel modes.
#   usage: smoke.sh IMAGE
#   SKIP_E2E=1  skip the step that sends real traffic through Xray to the internet
#   OLD_IMG=... image of the main branch: check that its 3x-ui data survives the upgrade
set -u
IMG=$1
HERE=$(cd "$(dirname "$0")" && pwd)
VOL=smoke-vol-$$
FRESH=smoke-fresh-$$
UPG=smoke-upgrade-$$
PW="Smoke-$(head -c 9 /dev/urandom | od -An -tx1 | tr -d ' \n')"
BPATH=smokepath123456
FAILED=0

pass() { echo "PASS  $*"; }
fail() { echo "FAIL  $*"; FAILED=1; }
info() { echo "INFO  $*"; }
expect() { # description, wanted, got
    if [ "$2" = "$3" ]; then pass "$1 ($3)"; else fail "$1: wanted '$2', got '$3'"; fi
}
cleanup() {
    docker rm -f smoke-s smoke-r smoke-f smoke-u >/dev/null 2>&1
    docker volume rm "$VOL" "$FRESH" "$UPG" >/dev/null 2>&1
}
trap cleanup EXIT
cleanup

start() { # name volume extra docker args...
    local name=$1 vol=$2; shift 2
    docker run -d --name "$name" -v "$vol:/etc/x-ui" \
        -e PANEL_PATH="$BPATH" -e PANEL_PASSWORD="$PW" "$@" "$IMG" >/dev/null
}
code() { # container url
    docker exec "$1" curl -s -o /dev/null -m 10 -w '%{http_code}' "$2" 2>/dev/null
}
wait_code() { # container url wanted seconds
    local i
    for i in $(seq 1 "$4"); do
        [ "$(code "$1" "$2")" = "$3" ] && return 0
        sleep 1
    done
    return 1
}
state() { # container program
    docker exec "$1" supervisorctl status "$2" 2>/dev/null | awk '{print $2}'
}
wait_state() { # container program: up to 15s to leave STARTING
    local i
    for i in $(seq 1 15); do
        [ "$(state "$1" "$2")" != STARTING ] && break
        sleep 1
    done
    state "$1" "$2"
}
no_crash() { # container
    local bad
    bad=$(logs "$1" | grep -E "exited: (rebecca|rebecca-node|x-ui|backpack-webui|backpack-monitor) |gave up: " )
    [ -z "$bad" ] && pass "no program has exited or given up" || fail "program exits in the log: $bad"
}
logs() { docker logs "$1" 2>&1; }

echo "=== image facts ==="
docker run --rm --entrypoint /bin/sh "$IMG" -c '
    grep -E "^(NAME|VERSION_ID)=" /etc/os-release
    for c in ss unzip install python3 sha256sum; do printf "%s: " "$c"; command -v "$c" || echo missing; done
    python3 --version
    /opt/rebecca/xray/xray version | head -1
    timeout 5 /usr/local/bin/backpack --version </dev/null 2>/dev/null | head -2
    ls -l /var/lib/rebecca /var/lib/rebecca-node
    du -sh /opt/rebecca'
docker image inspect "$IMG" --format 'image size: {{.Size}} bytes'

echo "=== invalid XRAY_PANEL ==="
out=$(docker run --rm -e XRAY_PANEL=marzban "$IMG" 2>&1); rc=$?
expect "invalid value stops the container" 1 "$rc"
echo "$out" | grep -q "ERROR: XRAY_PANEL is 'marzban'" && pass "error message" || fail "error message missing"

check_sanaei() { # container
    wait_code "$1" http://127.0.0.1:2053/ 200 90 && pass "3x-ui answers on 2053" || fail "3x-ui does not answer on 2053"
    sleep 8
    expect "program x-ui" RUNNING "$(state "$1" x-ui)"
    expect "program backpack-webui" RUNNING "$(state "$1" backpack-webui)"
    expect "program backpack-monitor" RUNNING "$(state "$1" backpack-monitor)"
    docker exec "$1" supervisorctl status | grep -q rebecca && fail "rebecca present in sanaei mode" || pass "no rebecca program"
    expect "BackPack panel hides the root" 404 "$(code "$1" http://127.0.0.1:7777/)"
    case "$(code "$1" "http://127.0.0.1:7777/$BPATH/")" in
        200|301|302|303) pass "BackPack panel on its secret path" ;;
        *) fail "BackPack panel secret path: $(code "$1" "http://127.0.0.1:7777/$BPATH/")" ;;
    esac
    docker exec "$1" sh -c 'cat /proc/[0-9]*/cmdline 2>/dev/null | tr "\0" " " | grep -qE "xray-linux"' \
        && pass "3x-ui runs its Xray" || fail "no 3x-ui Xray process"
    no_crash "$1"
}

echo "=== sanaei (default), new volume ==="
start smoke-s "$VOL"
check_sanaei smoke-s
logs smoke-s | grep -q "Panel: sanaei" && pass "log names the panel" || fail "log line missing"
logs smoke-s | grep -q "no volume is mounted" && fail "false volume warning" || pass "no volume warning with a volume"
docker stats --no-stream --format 'INFO  memory sanaei: {{.MemUsage}}' smoke-s
docker stop -t 20 smoke-s >/dev/null && docker rm smoke-s >/dev/null
xui_before=$(docker run --rm -v "$VOL:/v" --entrypoint /bin/sh "$IMG" -c 'sha256sum /v/x-ui.db | cut -d" " -f1')

check_rebecca() { # container
    wait_code "$1" http://127.0.0.1:2053/__rebecca_go/healthz 200 120 && pass "Rebecca panel healthy" || fail "Rebecca panel not healthy"
    expect "dashboard page" 200 "$(code "$1" http://127.0.0.1:2053/dashboard/)"
    expect "program rebecca" RUNNING "$(wait_state "$1" rebecca)"
    docker exec "$1" supervisorctl status | grep -qE '^x-ui' && fail "x-ui present in rebecca mode" || pass "no x-ui program"
    expect "BackPack panel hides the root" 404 "$(code "$1" http://127.0.0.1:7777/)"
    expect "program backpack-monitor" RUNNING "$(state "$1" backpack-monitor)"
}

echo "=== rebecca, same volume ==="
start smoke-r "$VOL" -e XRAY_PANEL=rebecca -e REBECCA_ADMIN_USERNAME=smokeadmin -e REBECCA_ADMIN_PASSWORD="$PW"
check_rebecca smoke-r
docker exec -i -e PW="$PW" -e SKIP_E2E="${SKIP_E2E:-}" smoke-r python3 - setup < "$HERE/inside.py" || FAILED=1
expect "program rebecca-node" RUNNING "$(wait_state smoke-r rebecca-node)"
no_crash smoke-r
docker stats --no-stream --format 'INFO  memory rebecca: {{.MemUsage}}' smoke-r

echo "=== rebecca, restart ==="
docker restart -t 20 smoke-r >/dev/null
check_rebecca smoke-r
docker exec -i -e PW="$PW" -e SKIP_E2E="${SKIP_E2E:-}" smoke-r python3 - verify < "$HERE/inside.py" || FAILED=1
logs smoke-r | grep -q "admin variables unchanged" && pass "admin left alone on restart" || fail "admin re-applied on restart"
no_crash smoke-r
echo "--- log of the rebecca container (no secrets of any real server in it) ---"
logs smoke-r | sed "s/$PW/<password>/g" | grep -v 'GET /' | tail -n 80
echo "--- end of log ---"
docker stop -t 20 smoke-r >/dev/null; docker rm smoke-r >/dev/null
xui_after=$(docker run --rm -v "$VOL:/v" --entrypoint /bin/sh "$IMG" -c 'sha256sum /v/x-ui.db | cut -d" " -f1')
expect "rebecca mode leaves x-ui.db untouched" "$xui_before" "$xui_after"

echo "=== back to sanaei ==="
start smoke-s "$VOL" -e XRAY_PANEL=3x-ui
check_sanaei smoke-s
docker rm -f smoke-s >/dev/null

echo "=== back to rebecca ==="
start smoke-r "$VOL" -e XRAY_PANEL=REBECCA
check_rebecca smoke-r
docker exec -i -e PW="$PW" -e SKIP_E2E="${SKIP_E2E:-}" smoke-r python3 - verify < "$HERE/inside.py" || FAILED=1
docker rm -f smoke-r >/dev/null

echo "=== rebecca, new volume, no password variable ==="
start smoke-f "$FRESH" -e XRAY_PANEL=rebecca
check_rebecca smoke-f
generated=$(logs smoke-f | sed -n 's/^\[rebecca\]  PASSWORD: //p')
[ "${#generated}" = 16 ] && pass "a password was generated and printed" || fail "no generated password in the log"
docker exec -i -e PW="$generated" -e SKIP_E2E=1 -e ADMIN=admin smoke-f python3 - login < "$HERE/inside.py" || FAILED=1
no_crash smoke-f

if [ -n "${OLD_IMG:-}" ]; then
    echo "=== upgrade: 3x-ui data made by the image of the main branch ==="
    NEW=$IMG; IMG=$OLD_IMG
    start smoke-u "$UPG"
    IMG=$NEW
    wait_code smoke-u http://127.0.0.1:2053/ 200 90 && pass "old image answers" || fail "old image does not answer"
    docker exec smoke-u sh -c 'cd /app && ./x-ui setting -username upgradeuser -password upgrade-pass-123' >/dev/null
    docker stop -t 20 smoke-u >/dev/null; docker rm smoke-u >/dev/null
    start smoke-u "$UPG"
    check_sanaei smoke-u
    kept=$(docker exec smoke-u python3 -c 'import sqlite3; print(sqlite3.connect("/etc/x-ui/x-ui.db").execute("select username from users").fetchone()[0])')
    expect "3x-ui admin kept across the upgrade" upgradeuser "$kept"
    docker rm -f smoke-u >/dev/null
fi

echo
[ "$FAILED" = 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"
exit "$FAILED"
