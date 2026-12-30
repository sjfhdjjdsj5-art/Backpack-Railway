#!/bin/bash
# The tunnels' processes are not root. They must not reach the services of this machine, nor the
# private networks around it (on Fly.io: the other apps of your organization). DNS (port 53) stays.
set -euo pipefail
load() {  # <ip|ip6> <private ranges> <verdict for tcp> [rule for the tunnel SSH server]
    nft -f - <<NFT
table $1 tunnels
delete table $1 tunnels
table $1 tunnels {
    chain output {
        type filter hook output priority 0; policy accept;
        meta skuid != 0 $1 daddr { $2 } udp dport != 53 drop
        meta skuid != 0 $1 daddr { $2 } tcp dport != 53 tcp flags & (fin | syn | rst | ack) == syn drop
        oifname != "lo" accept
        meta l4proto != tcp accept
        tcp flags & (fin | syn | rst | ack) != syn accept
        ${4:-}
        meta skuid != 0 $3
    }
}
NFT
}
v4="10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 100.64.0.0/10, 169.254.0.0/16"
v6="fc00::/7, fe80::/10"
ssh_rule="ip daddr 127.0.0.2 tcp dport 22 accept"
# "reject" answers at once; "drop" is there for a kernel without the reject module.
load ip "$v4" "reject with tcp reset" "$ssh_rule" || load ip "$v4" drop "$ssh_rule" \
    || { echo "[tunnels] ERROR: the IPv4 firewall could not be set up" >&2; exit 1; }
load ip6 "$v6" "reject with tcp reset" || load ip6 "$v6" drop \
    || { echo "[tunnels] ERROR: the IPv6 firewall could not be set up" >&2; exit 1; }
echo "[tunnels] firewall ready: tunnel users cannot reach this machine or private networks."
