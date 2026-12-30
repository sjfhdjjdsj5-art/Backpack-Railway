# DNS tunnels for Fly.io: SlipGate (AGPL-3.0, https://github.com/anonvector/slipgate) and
# MasterDnsVPN (MIT, https://github.com/masterking32/MasterDnsVPN), behind SlipGate's DNS router.
FROM golang:1.25-alpine AS masterdns
ARG MASTERDNS_VERSION=v2026.11.18.210322-7198b45
ARG MASTERDNS_COMMIT=7198b45b86c7def2e226e41bcca3eca8ca2ea502
RUN set -eux; \
    apk add --no-cache git; \
    git clone --depth 1 --branch "$MASTERDNS_VERSION" https://github.com/masterking32/MasterDnsVPN /src; \
    cd /src; \
    [ "$(git rev-parse HEAD)" = "$MASTERDNS_COMMIT" ]; \
    CGO_ENABLED=0 go build -trimpath -ldflags "-s -w" -o /masterdnsvpn-server ./cmd/server

FROM debian:bookworm-slim
ARG SLIPGATE_VERSION=v1.6.8

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl openssl openssh-server libssl3 nftables \
    && useradd -r -M -U -s /usr/sbin/nologin sgrun \
    && mkdir -p /data \
    && if [ "$(dpkg --print-architecture)" = amd64 ]; then \
       B="https://github.com/anonvector/slipgate/releases/download/${SLIPGATE_VERSION}" \
    && cd /usr/local/bin \
    && for f in slipgate dnstt-server vaydns-server slipstream-server caddy-naive; do \
           curl -fsSL -o "$f" "$B/$f-linux-amd64" || exit 1; \
       done \
    && printf '%s  %s\n' \
           fa92109a566b62d31e1af17984281abc6b30e16af42d06fef472e9badf936fc5 slipgate \
           c5e627b03e1e79329450833adcd52cf907d8102fd9d2498a2ffbdee1d69ff02f dnstt-server \
           9a6efbd0764ea1f9da199b1b16eb6f536c2a53700d4d5255bd8ea20203737b7e vaydns-server \
           d0254a986e7841cc1555fec459db6df562dd24c1186af6656c20a4a90d9e11ef slipstream-server \
           88099ffd284666727b1d3e8224320e9190e1171932f9c3a5e871dc2f67380fef caddy-naive \
           | sha256sum -c - \
    && chmod 0755 slipgate dnstt-server vaydns-server slipstream-server caddy-naive; \
    fi \
    # Only what runs is kept: no download tool, package lists, manuals or translations
    && apt-get purge -y --auto-remove curl \
    && rm -rf /var/lib/apt/lists/* /var/cache/apt/* /var/log/apt /etc/ssh/ssh_host_* \
              /usr/share/doc/* /usr/share/man/* /usr/share/info/* /usr/share/locale/*

COPY --from=masterdns /masterdnsvpn-server /usr/local/bin/masterdnsvpn-server
COPY --from=masterdns /src/server_config.toml.simple /usr/local/share/dns-tunnels/masterdns-server.toml
COPY --from=masterdns /src/client_config.toml.simple /usr/local/share/dns-tunnels/masterdns-client.toml
COPY --chmod=0755 app/firewall.sh /usr/local/share/dns-tunnels/firewall.sh
COPY masterdns/masterdns.sh /usr/local/share/dns-tunnels/masterdns.sh
COPY --chmod=0755 app/entrypoint.sh /entrypoint.sh
COPY --chmod=0755 slipgate/links.sh /usr/local/bin/slipgate-links
COPY --chmod=0755 masterdns/info.sh /usr/local/bin/masterdns-info
ENV SLIPGATE=true
CMD ["/entrypoint.sh"]
