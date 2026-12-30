#!/bin/sh
# The MasterDnsVPN client file (it contains the key).
cat /data/masterdns/client_config.toml 2>/dev/null || echo "MasterDnsVPN is off or has not started."
