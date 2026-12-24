#!/usr/bin/env bash
# Publish admin bootstrap info after install. Secrets stay in .env.production
# and install/common/secrets/rsa.pem.
#
#   install/postinstall.sh [--fresh] [--show-creds] [--security]

set -euo pipefail

INSTALL_DIR="${INSTALL_DIR:-/opt/heff-shop}"
COMMON_DIR="${INSTALL_DIR}/install/common"
ENV_FILE="${COMMON_DIR}/.env.production"
RSA_KEY="${COMMON_DIR}/secrets/rsa.pem"
MARKER="${COMMON_DIR}/.postinstall-published"

FRESH=0
SHOW_CREDS=0
SECURITY=0
for arg in "$@"; do
  case "$arg" in
    --fresh) FRESH=1 ;;
    --show-creds) SHOW_CREDS=1 ;;
    --security) SECURITY=1 ;;
    --help | -h)
      echo "Usage: postinstall.sh [--fresh] [--show-creds] [--security]"
      exit 0
      ;;
  esac
done

env_get() {
  grep -E "^${1}=" "$ENV_FILE" 2>/dev/null | head -1 | cut -d= -f2- || true
}

ADMIN_EMAIL=""
STOREFRONT_PORT=3000
API_PORT=8000
DASHBOARD_PORT=9000
HEALTH_PORT=9080
PUBLIC_STOREFRONT_URL=""
PUBLIC_API_URL=""
PUBLIC_DASHBOARD_URL=""
SALEOR_GRAPHQL_URL=""
STRIPE_APP_URL=""
STRIPE_PORT=6020
DUMP_DIR="/var/backups/heffshop"
BACKUP_ENV="${COMMON_DIR}/backups.env"
if [[ -f "$ENV_FILE" ]]; then
  ADMIN_EMAIL="$(env_get ADMIN_EMAIL)"
  STOREFRONT_PORT="$(env_get STOREFRONT_PORT)"
  API_PORT="$(env_get API_PORT)"
  DASHBOARD_PORT="$(env_get DASHBOARD_PORT)"
  HEALTH_PORT="$(env_get HEALTH_PORT)"
  PUBLIC_STOREFRONT_URL="$(env_get PUBLIC_STOREFRONT_URL)"
  PUBLIC_API_URL="$(env_get PUBLIC_API_URL)"
  PUBLIC_DASHBOARD_URL="$(env_get PUBLIC_DASHBOARD_URL)"
  SALEOR_GRAPHQL_URL="$(env_get SALEOR_GRAPHQL_URL)"
  STRIPE_APP_URL="$(env_get STRIPE_APP_URL)"
  STRIPE_PORT="$(env_get STRIPE_PORT)"
  DUMP_DIR="$(env_get DUMP_DIR)"
fi
if [[ -f "$BACKUP_ENV" ]]; then
  dump_from_backup="$(grep -E '^DUMP_DIR=' "$BACKUP_ENV" 2>/dev/null | head -1 | cut -d= -f2- || true)"
  [[ -n "$dump_from_backup" ]] && DUMP_DIR="$dump_from_backup"
fi

print_admin_banner() {
  echo "Postinstall — heff-shop"
  echo "  Dashboard superuser: ${ADMIN_EMAIL:-see .env.production}"
  echo "  Password is in ${ENV_FILE} (value not printed)."
  echo "  Storefront: ${PUBLIC_STOREFRONT_URL:-http://127.0.0.1:${STOREFRONT_PORT}}"
  echo "  Storefront GraphQL: ${SALEOR_GRAPHQL_URL:-see SALEOR_GRAPHQL_URL}"
  echo "  API (LAN):  ${PUBLIC_API_URL:-http://127.0.0.1:${API_PORT}/}"
  echo "  Dashboard (LAN): ${PUBLIC_DASHBOARD_URL:-http://127.0.0.1:${DASHBOARD_PORT}/}"
  echo "  Health: http://127.0.0.1:${HEALTH_PORT:-9080}/healthz"
  echo "  Dumps: ${DUMP_DIR:-/var/backups/heffshop} (timer heffshop-dump.timer)"
  echo "  Update later: heffshop --update"
  echo "  Stripe app: ${STRIPE_APP_URL:-https://stripe.heff.industries} (port ${STRIPE_PORT:-6020})"
  echo "  DynamoDB: unpublished on the Compose network (volume heffshop-dynamodb)"
  echo "  Caddy / Cloudflare / Homarr / Kuma / Prometheus stay off this LXC."
  echo "  Hookup notes: docs/deployment.md"
}

print_secret_locations() {
  echo
  echo "--- secret locations (values not printed) ---"
  echo "  Env: ${ENV_FILE}"
  echo "  RSA: ${RSA_KEY}"
  echo "  Stripe env: ${COMMON_DIR}/stripe.env"
  echo "--- end ---"
}

print_security_report() {
  echo "Postinstall — security / hookup report (advisory)"
  echo "  Postgres and DynamoDB are unpublished. Coolify staging must not use this database or DynamoDB volume."
  echo "  Public: storefront, GraphQL, and Stripe app host, through the existing Cloudflare tunnel and Caddy host."
  echo "  Stripe reaches DynamoDB at http://dynamodb:8000. Keep install/common/stripe.env chmod 600."
  echo "  GraphQL exposure is SALEOR_GRAPHQL_URL. Change it and run heffshop --rebuild-storefront."
  echo "  Dashboard and API routes other than GraphQL/media stay on the LAN."
  echo "  Prometheus scrapes LAN :9100 (host), :8889 (Saleor), :9187 (database)."
  echo "  Uptime Kuma: HTTP checks on storefront, API /health/, dashboard. No push heartbeat."
  echo "  Dump destination: ${DUMP_DIR:-/var/backups/heffshop} (change DUMP_DIR when storage is named)."
  echo "  Also keep Proxmox CT backups (vzdump) for this LXC."
}

if [[ "$SECURITY" -eq 1 ]]; then
  print_security_report
  if [[ "$FRESH" -eq 0 && "$SHOW_CREDS" -eq 0 ]]; then
    exit 0
  fi
  echo
fi

print_admin_banner

if [[ "$SHOW_CREDS" -eq 1 || "$FRESH" -eq 1 && ! -f "$MARKER" ]]; then
  print_secret_locations
  mkdir -p "$COMMON_DIR"
  date -Iseconds >"$MARKER"
  chmod 600 "$MARKER" 2>/dev/null || true
elif [[ -f "$MARKER" && "$FRESH" -eq 0 ]]; then
  echo "  (Reminder already shown. Re-show: heffshop --postinstall --show-creds)"
fi
