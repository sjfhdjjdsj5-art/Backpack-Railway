# A Rebecca node and nothing else: no panel and no tunnel. The Rebecca panel on another server
# connects to port 62050 (on Railway through a TCP Proxy).
FROM alpine:3.24

# Pinned versions; their checksums are in rebecca.sha256.
ARG REBECCA_NODE_VERSION=v1.8.0
ARG REBECCA_XRAY_VERSION=v26.5.9

# python3 runs the start script; tini passes the stop signal on and reaps processes.
RUN apk add --no-cache ca-certificates python3 tini tzdata

COPY rebecca.sha256 /tmp/rebecca/rebecca.sha256
RUN set -eux; \
    apk add --no-cache --virtual .fetch curl unzip; \
    case "$(uname -m)" in \
      x86_64|amd64)  ARCH=amd64; XRAY_ASSET=Xray-linux-64.zip ;; \
      aarch64|arm64) ARCH=arm64; XRAY_ASSET=Xray-linux-arm64-v8a.zip ;; \
      *) echo "unsupported architecture: $(uname -m)"; exit 1 ;; \
    esac; \
    NODE_ASSET="rebecca-node-${REBECCA_NODE_VERSION}-linux-${ARCH}"; \
    cd /tmp/rebecca; \
    curl -fsSL -o "$NODE_ASSET" "https://github.com/rebeccapanel/rebecca-node/releases/download/${REBECCA_NODE_VERSION}/${NODE_ASSET}"; \
    curl -fsSL -o "$XRAY_ASSET" "https://github.com/XTLS/Xray-core/releases/download/${REBECCA_XRAY_VERSION}/${XRAY_ASSET}"; \
    for asset in "$NODE_ASSET" "$XRAY_ASSET"; do \
      line=$(grep -E "[[:space:]]${asset}\$" rebecca.sha256) || { echo "rebecca.sha256 has no checksum for ${asset}"; exit 1; }; \
      echo "$line" | sha256sum -c -; \
    done; \
    mkdir -p /opt/rebecca/node /opt/rebecca/xray /var/lib/rebecca-node; \
    install -m 0755 "$NODE_ASSET" /opt/rebecca/node/rebecca-node; \
    echo "${REBECCA_NODE_VERSION#v}" > /opt/rebecca/node/VERSION; \
    unzip -q "$XRAY_ASSET" xray geoip.dat geosite.dat -d /opt/rebecca/xray; \
    chmod 0755 /opt/rebecca/xray/xray; \
    cd /; rm -rf /tmp/rebecca; \
    apk del .fetch; \
    # Fail the build, not the deploy, if something here cannot run on this image
    /opt/rebecca/xray/xray version; \
    python3 -c 'import re, ssl'

COPY rebecca-node.py /usr/local/bin/rebecca-node.py
RUN chmod 0755 /usr/local/bin/rebecca-node.py

# The panel connects here. The inbounds' ports come from the panel.
EXPOSE 62050

ENTRYPOINT ["/sbin/tini", "--"]
CMD ["/usr/local/bin/rebecca-node.py"]
