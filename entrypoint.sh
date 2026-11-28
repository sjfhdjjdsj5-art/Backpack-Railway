#!/bin/bash

echo "Starting Initialization for Backpack-Railway..."

# Which panel runs next to BackPack: XRAY_PANEL=sanaei (the default, 3x-ui) or rebecca.
# A value that is neither stops the container, so a typing mistake never starts the other panel.
case "$(printf '%s' "${XRAY_PANEL:-}" | tr -d "[:space:]\"'" | tr '[:upper:]' '[:lower:]')" in
    ''|sanaei|3x-ui|3xui|x-ui|xui) XRAY_PANEL=sanaei ;;
    rebecca)                       XRAY_PANEL=rebecca ;;
    *)  echo "ERROR: XRAY_PANEL is '$XRAY_PANEL'. Set it to sanaei (the default) or rebecca."
        exit 1 ;;
esac
export XRAY_PANEL
echo "Panel: $XRAY_PANEL (variable XRAY_PANEL)"

mkdir -p /etc/x-ui /etc/backpack /etc/supervisor/panel.d
# Both panels keep their data here; without a volume it is gone at the next deploy.
if ! grep -qs ' /etc/x-ui ' /proc/mounts; then
    echo "WARNING: no volume is mounted at /etc/x-ui - panel users and settings are LOST at the next deploy."
fi

# supervisord runs the programs of exactly one panel.
rm -f /etc/supervisor/panel.d/*.conf
cp "/usr/local/share/backpack-railway/panel-$XRAY_PANEL.conf" /etc/supervisor/panel.d/

if [ "$XRAY_PANEL" = rebecca ]; then
    # Database and admin account. If this fails, the tunnel and the BackPack panel still start.
    /usr/local/bin/rebecca-run.py setup \
        || echo "ERROR: Rebecca could not be prepared (see above). The panel may not accept a login."
elif [ ! -f "/etc/x-ui/x-ui.db" ]; then
    echo "Creating new database with admin/admin on port 2053..."
    cd /app && ./x-ui setting -username admin -password admin -port 2053
else
    echo "Updating existing database to ensure port is 2053..."
    cd /app && ./x-ui setting -port 2053
fi

# BackPack web panel: write its settings (path, password, port) from the PANEL_* variables.
/usr/local/bin/panel-config.sh

# The tunnel itself is built by the tunnel-setup program (apply-link.sh) once
# supervisord is up, because it needs supervisord to run the tunnel process.
if [ -n "$TUNNEL_LINK" ]; then
    echo "TUNNEL_LINK is set - the tunnel will be built from it."
else
    echo "TUNNEL_LINK is not set - no tunnel will be created."
fi
if [ -n "$TEST_LINK" ]; then
    echo "TEST_LINK is set - a connection test will run from it."
fi

echo "Services are ready to listen on their native ports."
exec /usr/bin/supervisord -c /etc/supervisor/conf.d/supervisord.conf
