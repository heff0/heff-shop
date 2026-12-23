#!/usr/bin/env bash
# Shared defaults for install targets (sourced, not executed).

REPO="${REPO:-https://github.com/heff0/heff-shop.git}"
BRANCH="${BRANCH:-main}"
# Canonical install tree — do not put secrets under /root/.
INSTALL_DIR="${INSTALL_DIR:-/opt/heff-shop}"
# Host operator + systemd user (docker group).
SERVICE_USER="${SERVICE_USER:-heffshop}"
SERVICE_UID="${SERVICE_UID:-10001}"
HTTP_BIND="${HTTP_BIND:-0.0.0.0}"
STOREFRONT_PORT="${STOREFRONT_PORT:-3000}"
API_PORT="${API_PORT:-8000}"
DASHBOARD_PORT="${DASHBOARD_PORT:-9000}"
DEFAULT_CHANNEL_SLUG="${DEFAULT_CHANNEL_SLUG:-default-channel}"
DEFAULT_FROM_EMAIL="${DEFAULT_FROM_EMAIL:-noreply@example.com}"
# Public storefront hostname is unknown — leave blank to default to http://<ct-ip>:3000
# until JJ names STOREFRONT_PUBLIC_DOMAIN / PUBLIC_STOREFRONT_URL.
PUBLIC_STOREFRONT_URL="${PUBLIC_STOREFRONT_URL:-}"
STOREFRONT_PUBLIC_DOMAIN="${STOREFRONT_PUBLIC_DOMAIN:-}"
# Dashboard and non-GraphQL API stay on the LAN. LAN hostnames are unknown — default to CT IP.
PUBLIC_API_URL="${PUBLIC_API_URL:-}"
PUBLIC_DASHBOARD_URL="${PUBLIC_DASHBOARD_URL:-}"
LAN_API_HOST="${LAN_API_HOST:-}"
LAN_DASHBOARD_HOST="${LAN_DASHBOARD_HOST:-}"
LAN_STOREFRONT_HOST="${LAN_STOREFRONT_HOST:-}"
# Single setting that controls which GraphQL URL the storefront bakes in.
# Default intended value is the public GraphQL URL through existing Caddy + Cloudflare:
#   SALEOR_GRAPHQL_URL=https://GRAPHQL_PUBLIC_HOST/graphql/
# Switch later with this same variable:
#   LAN-only:  http://LAN_API_HOST:8000/graphql/
#   other host: https://OTHER_HOST/graphql/
# Until GRAPHQL_PUBLIC_HOST is named, install falls back to the LAN GraphQL URL so
# the storefront image can build.
SALEOR_GRAPHQL_URL="${SALEOR_GRAPHQL_URL:-}"
GRAPHQL_PUBLIC_HOST="${GRAPHQL_PUBLIC_HOST:-}"
EMAIL_URL="${EMAIL_URL:-}"
POPULATE_DB="${POPULATE_DB:-no}"
# Line-by-line migrate/build logs. Community-scripts Default Install sets VERBOSE=no.
VERBOSE="${VERBOSE:-no}"
# Caddy, Cloudflare Tunnel, Prometheus, Uptime Kuma, Homarr, and Coolify stay off this LXC.
HEALTH_BIND="${HEALTH_BIND:-${HTTP_BIND:-0.0.0.0}}"
HEALTH_PORT="${HEALTH_PORT:-9080}"
METRICS_BIND="${METRICS_BIND:-${HTTP_BIND:-0.0.0.0}}"
NODE_EXPORTER_PORT="${NODE_EXPORTER_PORT:-9100}"
POSTGRES_EXPORTER_PORT="${POSTGRES_EXPORTER_PORT:-9187}"
SALEOR_METRICS_PORT="${SALEOR_METRICS_PORT:-8889}"
# Dump destination is unknown — default stays on this CT until JJ names storage.
DUMP_DIR="${DUMP_DIR:-/var/backups/heffshop}"
DUMP_KEEP_DAYS="${DUMP_KEEP_DAYS:-14}"
DUMP_ONCALENDAR="${DUMP_ONCALENDAR:-*-*-* 03:15:00}"
# Production storefront media host. Image optimizer stays off local IPs.
MEDIA_IMAGE_HOST="${MEDIA_IMAGE_HOST:-shop.heff.industries}"
# Later installs: default-deny IPv4/IPv6, LAN allowlist only. MCP :6010 stays unpublished.
FIREWALL_ENABLE="${FIREWALL_ENABLE:-yes}"
FIREWALL_LAN_CIDRS="${FIREWALL_LAN_CIDRS:-192.168.0.0/24,10.30.0.0/24}"
FIREWALL_LAN_CIDRS_V6="${FIREWALL_LAN_CIDRS_V6:-fe80::/10}"
FIREWALL_EXTRA_TCP_PORTS="${FIREWALL_EXTRA_TCP_PORTS:-}"
PLAYGROUND_ENABLED="${PLAYGROUND_ENABLED:-False}"
HTTP_IP_FILTER_ENABLED="${HTTP_IP_FILTER_ENABLED:-True}"
OTEL_TRACES_EXPORTER="${OTEL_TRACES_EXPORTER:-otlp}"
OTEL_METRICS_EXPORTER="${OTEL_METRICS_EXPORTER:-otlp}"
OTEL_EXPORTER_OTLP_ENDPOINT="${OTEL_EXPORTER_OTLP_ENDPOINT:-http://otel-collector:4317}"

REPO_RAW="${REPO_RAW:-https://raw.githubusercontent.com/heff0/heff-shop/${BRANCH}}"
COMMON_DIR="${COMMON_DIR:-${INSTALL_DIR}/install/common}"
COMMON_RAW="${COMMON_RAW:-${REPO_RAW}/install/common}"
PLATFORM_DIR="${PLATFORM_DIR:-${INSTALL_DIR}/saleor-platform}"
STOREFRONT_DIR="${STOREFRONT_DIR:-${INSTALL_DIR}/saleor-storefront}"
SECRETS_DIR="${SECRETS_DIR:-${COMMON_DIR}/secrets}"

random_alnum() {
  openssl rand -base64 24 | tr -dc 'a-zA-Z0-9' | head -c "${1:-16}"
}

source_common_libs() {
  local from_raw=${1:-no}
  if [[ "$from_raw" == "yes" || ! -f "${COMMON_DIR}/lib/defaults.sh" ]]; then
    # shellcheck disable=SC1090
    source <(curl -fsSL "${COMMON_RAW}/lib/defaults.sh")
    # shellcheck disable=SC1090
    source <(curl -fsSL "${COMMON_RAW}/lib/envfile.sh")
    # shellcheck disable=SC1090
    source <(curl -fsSL "${COMMON_RAW}/lib/guided-config.sh")
    # shellcheck disable=SC1090
    source <(curl -fsSL "${COMMON_RAW}/lib/deploy.sh")
  else
    # shellcheck disable=SC1091
    source "${COMMON_DIR}/lib/defaults.sh"
    # shellcheck disable=SC1091
    source "${COMMON_DIR}/lib/envfile.sh"
    # shellcheck disable=SC1091
    source "${COMMON_DIR}/lib/guided-config.sh"
    # shellcheck disable=SC1091
    source "${COMMON_DIR}/lib/deploy.sh"
  fi
}
