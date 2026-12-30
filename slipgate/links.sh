#!/bin/sh
# All slipnet:// links (they contain the password).
cat /data/links.txt 2>/dev/null || echo "No links yet: see the logs."
