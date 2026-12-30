#!/usr/bin/env bash
# Deploys to Fly.io: app, volume, secrets, dedicated IPv4, one machine. Safe to run again.
#   FLY_APP_NAME (required)   FLY_REGION (fra)   FLY_ORG (personal)
#   SLIPGATE_DOMAIN           your domain (the first time; the app keeps it)
#   SLIPGATE_USER, SLIPGATE_PASSWORD, SLIPGATE_DISABLE, SLIPGATE_NAIVE_DOMAIN,
#   MASTERDNS, MASTERDNS_DOMAIN, MASTERDNS_ENCRYPTION, MASTERDNS_CONFIG   optional, kept by the app
set -euo pipefail
die() { echo "ERROR: $*" >&2; exit 1; }
cd "$(dirname "$0")/.."
FLY=$(command -v flyctl || command -v fly) || die "flyctl is not installed"
APP=${FLY_APP_NAME:-}
[[ $APP =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || die "FLY_APP_NAME: lowercase letters, digits and dashes."
REGION=${FLY_REGION:-fra}
"$FLY" status --app "$APP" >/dev/null 2>&1 || "$FLY" apps create "$APP" --org "${FLY_ORG:-personal}"
have=$("$FLY" secrets list --app "$APP" 2>/dev/null || true)
if [ -z "${SLIPGATE_DOMAIN:-}" ] && ! grep -qw SLIPGATE_DOMAIN <<<"$have"; then
    die "SLIPGATE_DOMAIN is not set. Give your domain (example.com only works for a test)."
fi
grep -qw dns_data <<<"$("$FLY" volumes list --app "$APP" 2>/dev/null || true)" \
    || "$FLY" volumes create dns_data --region "$REGION" --size 1 --yes --app "$APP"
secrets=()
for n in SLIPGATE_DOMAIN SLIPGATE_USER SLIPGATE_PASSWORD SLIPGATE_DISABLE SLIPGATE_NAIVE_DOMAIN \
         MASTERDNS MASTERDNS_DOMAIN MASTERDNS_ENCRYPTION MASTERDNS_CONFIG SLIPGATE_DNS_MTU MASTERDNS_DOWNLOAD_MTU; do
    [ -z "${!n:-}" ] || secrets+=("$n=${!n}")
done
[ ${#secrets[@]} -eq 0 ] || "$FLY" secrets set --stage --app "$APP" "${secrets[@]}" >/dev/null
ips=$("$FLY" ips list --app "$APP" --json)
grep -q '"v4"' <<<"$ips" || "$FLY" ips allocate-v4 --app "$APP" --yes \
    || die "no dedicated IPv4 (billed monthly, UDP needs it). Fly's free plan has none: change the plan, then run this again."
"$FLY" deploy --app "$APP" --remote-only --ha=false --primary-region "$REGION"
echo
echo "Done. DNS records and client settings are in the logs:  fly logs -a $APP"
"$FLY" ips list --app "$APP"
