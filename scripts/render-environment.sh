#!/usr/bin/env bash
# Render a complete heff-shop environment (main Saleor stack + Stripe app)
# from checked-in profiles + an uncommitted secrets file.
#
# Usage:
#   scripts/render-environment.sh <staging|production> [secrets-file]
#
# Default secrets path: /etc/heff-shop/<environment>.secrets
# Outputs (all mode 0600, overwritten atomically):
#   install/common/.env.production
#   install/common/backups.env
#   install/common/offbox.env
#   deploy/stripe-app/.env.stripe
#
# Refuses to overwrite symlinked outputs. Fails closed on missing or
# placeholder secrets, invalid hosts/URLs/origins, or a failed chown.
# Set SKIP_ENV_CHOWN=1 only for local/dev rendering without a heffshop user.

set -euo pipefail

usage() {
  echo "Usage: $0 <staging|production> [secrets-file]" >&2
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

env_name="${1:-}"
if [[ -z "$env_name" ]]; then
  usage
  exit 2
fi

case "$env_name" in
  staging | production) ;;
  *)
    usage
    die "Unknown environment: $env_name"
    ;;
esac

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_DIR="${ROOT}/environments/${env_name}"
SECRETS_FILE="${2:-/etc/heff-shop/${env_name}.secrets}"
MAIN_ENV_OUT="${ROOT}/install/common/.env.production"
BACKUPS_ENV_OUT="${ROOT}/install/common/backups.env"
OFFBOX_ENV_OUT="${ROOT}/install/common/offbox.env"
STRIPE_ENV_OUT="${ROOT}/deploy/stripe-app/.env.stripe"

[[ -f "${ENV_DIR}/environment.env" ]] || die "Missing ${ENV_DIR}/environment.env"
[[ -f "${ENV_DIR}/stripe-app.env" ]] || die "Missing ${ENV_DIR}/stripe-app.env"
[[ -f "$SECRETS_FILE" ]] || die "Missing secrets file: $SECRETS_FILE (see ${ENV_DIR}/secrets.env.example)"

for out in "$MAIN_ENV_OUT" "$BACKUPS_ENV_OUT" "$OFFBOX_ENV_OUT" "$STRIPE_ENV_OUT"; do
  [[ -L "$out" ]] && die "Refusing to overwrite symlinked output: $out"
  [[ -d "$(dirname "$out")" ]] || die "Missing output directory: $(dirname "$out")"
done

load_env_file() {
  local file=$1 line key value
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
    if [[ ! "$line" =~ ^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
      die "Invalid KEY=VALUE line in ${file}: ${line%%=*}"
    fi
    key="${BASH_REMATCH[1]}"
    value="${BASH_REMATCH[2]}"
    if [[ "$value" =~ ^\"(.*)\"$ ]]; then
      value="${BASH_REMATCH[1]}"
    elif [[ "$value" =~ ^\'(.*)\'$ ]]; then
      value="${BASH_REMATCH[1]}"
    fi
    printf -v "$key" '%s' "$value"
    export "$key"
  done < "$file"
}

load_env_file "${ENV_DIR}/environment.env"
load_env_file "${ENV_DIR}/stripe-app.env"
load_env_file "$SECRETS_FILE"

require_var() {
  local name=$1
  [[ -n "${!name:-}" ]] || die "Missing required variable ${name} in profiles/secrets"
}

is_placeholder() {
  local lowered
  lowered="${1,,}"
  [[ "$lowered" == *replace-with* || "$lowered" == *replace-password* || "$lowered" == *change-me* || "$lowered" == *changeme* ]]
}

check_not_placeholder() {
  local name=$1
  local value="${!name:-}"
  if [[ -n "$value" ]] && is_placeholder "$value"; then
    die "${name} still contains a placeholder value; update ${SECRETS_FILE}"
  fi
}

valid_host() {
  local h=$1
  [[ -n "$h" && ${#h} -le 253 ]] || return 1
  [[ "$h" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$ ]]
}

valid_port() {
  [[ "$1" =~ ^[0-9]+$ ]] && ((10#$1 >= 1 && 10#$1 <= 65535))
}

validate_http_url() {
  local url=$1 name=$2 require_https=${3:-0}
  [[ "$url" =~ ^https?:// ]] || die "${name} must start with http:// or https://"
  if [[ "$require_https" == "1" && "$url" != https://* ]]; then
    die "${name} must use https:// (got: $url)"
  fi
  [[ "$url" =~ ^https?://([^/?#@[:space:]]+)(/[^?#[:space:]]*)?$ ]] \
    || die "${name} has invalid URL syntax (credentials/query/fragment/spaces are not allowed): $url"
  local authority="${BASH_REMATCH[1]}" port=""
  if [[ "$authority" =~ ^([A-Za-z0-9.-]+)(:([0-9]+))?$ ]]; then
    port="${BASH_REMATCH[3]:-}"
  else
    die "${name} has invalid host/port: $url"
  fi
  valid_host "${BASH_REMATCH[1]}" || die "${name} has invalid host: $url"
  if [[ -n "$port" ]] && ! valid_port "$port"; then
    die "${name} has invalid port: $url"
  fi
}

validate_origin_value() {
  local origin=$1 name=$2 host port
  origin="${origin%/}"
  [[ "$origin" =~ ^https?://([A-Za-z0-9.-]+)(:([0-9]+))?$ ]] \
    || die "${name} contains an invalid origin (must be scheme://host[:port], no path): $origin"
  host="${BASH_REMATCH[1]}"
  port="${BASH_REMATCH[3]:-}"
  valid_host "$host" || die "${name} contains an invalid host: $origin"
  if [[ -n "$port" ]] && ! valid_port "$port"; then
    die "${name} contains an invalid port: $origin"
  fi
  printf '%s' "$origin"
}

validate_host_list() {
  local value=$1 name=$2 item result=""
  [[ -z "$value" ]] && { printf '%s' ""; return 0; }
  IFS=',' read -r -a items <<<"$value"
  for item in "${items[@]}"; do
    item="${item//[[:space:]]/}"
    [[ -n "$item" ]] || continue
    valid_host "$item" || die "${name} contains an invalid host: $item"
    result="${result:+${result},}${item}"
  done
  printf '%s' "$result"
}

validate_origin_list() {
  local value=$1 name=$2 item result=""
  [[ -z "$value" ]] && { printf '%s' ""; return 0; }
  IFS=',' read -r -a items <<<"$value"
  for item in "${items[@]}"; do
    item="${item//[[:space:]]/}"
    [[ -n "$item" ]] || continue
    item="$(validate_origin_value "$item" "$name")" || exit 1
    result="${result:+${result},}${item}"
  done
  printf '%s' "$result"
}

validate_email() {
  local value=$1 name=$2
  [[ "$value" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] \
    || die "${name} is not a valid email address: $value"
}

validate_abs_path() {
  local value=$1 name=$2
  [[ "$value" =~ ^/[A-Za-z0-9._/-]+$ ]] || die "${name} must be an absolute path with safe characters: $value"
  [[ "/${value}/" != *"/../"* && "/${value}/" != *"/./"* ]] || die "${name} must not contain . or .. path segments: $value"
}

validate_no_control() {
  local value=$1 name=$2
  [[ "$value" != *$'\n'* && "$value" != *$'\r'* ]] || die "${name} must not contain newlines"
}

for var in \
  POSTGRES_PASSWORD \
  SECRET_KEY \
  ADMIN_EMAIL \
  ADMIN_PASSWORD \
  STRIPE_APP_SECRET_KEY \
  PUBLIC_STOREFRONT_URL \
  PUBLIC_API_URL \
  PUBLIC_DASHBOARD_URL \
  SALEOR_GRAPHQL_URL \
  STRIPE_APP_PUBLIC_URL \
  DEFAULT_CHANNEL_SLUG \
  DEFAULT_FROM_EMAIL; do
  require_var "$var"
done

for var in \
  POSTGRES_PASSWORD SECRET_KEY ADMIN_PASSWORD STRIPE_APP_SECRET_KEY ADMIN_EMAIL \
  EMAIL_URL USER_EMAIL_URL CRON_SECRET KUMA_PUSH_URL \
  SILO_WEBDAV_URL SILO_USER SILO_APP_PASSWORD \
  SALEOR_APPS_DIR SALEOR_APPS_DATA_DIR DUMP_DIR; do
  check_not_placeholder "$var"
done

if [[ "${ENVIRONMENT:-}" != "$env_name" ]]; then
  die "ENVIRONMENT=${ENVIRONMENT:-<unset>} does not match requested environment ${env_name}"
fi

validate_email "$ADMIN_EMAIL" "ADMIN_EMAIL"
validate_email "$DEFAULT_FROM_EMAIL" "DEFAULT_FROM_EMAIL"
[[ "$DEFAULT_CHANNEL_SLUG" =~ ^[A-Za-z0-9_-]+$ ]] || die "DEFAULT_CHANNEL_SLUG contains invalid characters: $DEFAULT_CHANNEL_SLUG"
[[ "${COMPOSE_PROJECT_NAME:-}" =~ ^[a-z0-9][a-z0-9_-]*$ ]] \
  || die "COMPOSE_PROJECT_NAME must be a lowercase Compose project name: ${COMPOSE_PROJECT_NAME:-<unset>}"

EMAIL_URL="${EMAIL_URL:-smtp://mailpit:1025}"
USER_EMAIL_URL="${USER_EMAIL_URL:-$EMAIL_URL}"
for var in EMAIL_URL USER_EMAIL_URL; do
  value="${!var}"
  validate_no_control "$value" "$var"
  [[ "$value" =~ ^smtps?://[^[:space:]]+$ ]] || die "${var} must start with smtp:// or smtps:// and contain no spaces"
done
if [[ "$env_name" == "production" ]]; then
  if [[ -z "${EMAIL_URL:-}" || "${EMAIL_URL,,}" == *mailpit* ]]; then
    die "Production secrets must set a real EMAIL_URL (not Mailpit)"
  fi
  [[ "${USER_EMAIL_URL,,}" != *mailpit* ]] || die "Production USER_EMAIL_URL must not point at Mailpit"
fi

strip_trailing_slash() {
  local value=$1
  printf '%s' "${value%/}"
}

host_from_url() {
  local url=$1
  url="${url#http://}"
  url="${url#https://}"
  url="${url%%/*}"
  url="${url%%:*}"
  printf '%s' "$url"
}

authority_from_url() {
  local url=$1
  url="${url#http://}"
  url="${url#https://}"
  url="${url%%/*}"
  printf '%s' "$url"
}

scheme_from_url() {
  case "$1" in
    https://*) printf '%s' https ;;
    *) printf '%s' http ;;
  esac
}

origin_from_url() {
  local url=$1
  printf '%s' "${url%/}"
}

escape_regex() {
  printf '%s' "$1" | sed 's/[.[\*^$()+?{}|]/\\&/g'
}

validate_http_url "$PUBLIC_STOREFRONT_URL" "PUBLIC_STOREFRONT_URL" 1
validate_http_url "$PUBLIC_DASHBOARD_URL" "PUBLIC_DASHBOARD_URL" 1
validate_http_url "$SALEOR_GRAPHQL_URL" "SALEOR_GRAPHQL_URL" 1
validate_http_url "$STRIPE_APP_PUBLIC_URL" "STRIPE_APP_PUBLIC_URL" 1
validate_http_url "$PUBLIC_API_URL" "PUBLIC_API_URL" 0

STOREFRONT_PUBLIC_DOMAIN="${STOREFRONT_PUBLIC_DOMAIN:-$(host_from_url "$PUBLIC_STOREFRONT_URL")}"
GRAPHQL_PUBLIC_HOST="${GRAPHQL_PUBLIC_HOST:-$(host_from_url "$SALEOR_GRAPHQL_URL")}"
valid_host "$STOREFRONT_PUBLIC_DOMAIN" || die "STOREFRONT_PUBLIC_DOMAIN is not a valid host: $STOREFRONT_PUBLIC_DOMAIN"
valid_host "$GRAPHQL_PUBLIC_HOST" || die "GRAPHQL_PUBLIC_HOST is not a valid host: $GRAPHQL_PUBLIC_HOST"


parse_platform_images() {
  local compose="${ROOT}/saleor-platform/docker-compose.yml"
  if [[ -n "${SALEOR_IMAGE:-}" && -n "${DASHBOARD_IMAGE:-}" ]]; then
    POSTGRES_IMAGE="${POSTGRES_IMAGE:-library/postgres:15-alpine}"
    CACHE_IMAGE="${CACHE_IMAGE:-valkey/valkey:8.1-alpine}"
    return 0
  fi

  [[ -f "$compose" ]] || die "Missing ${compose}; run: git submodule update --init --recursive"

  SALEOR_IMAGE="$(awk '
    $1 == "api:" { in_api=1; next }
    in_api && $1 == "image:" { print $2; exit }
    in_api && $1 ~ /^[a-zA-Z0-9_-]+:$/ { in_api=0 }
  ' "$compose")"
  DASHBOARD_IMAGE="$(awk '
    $1 == "dashboard:" { in_d=1; next }
    in_d && $1 == "image:" { print $2; exit }
    in_d && $1 ~ /^[a-zA-Z0-9_-]+:$/ { in_d=0 }
  ' "$compose")"
  POSTGRES_IMAGE="$(awk '
    $1 == "db:" { in_d=1; next }
    in_d && $1 == "image:" { print $2; exit }
    in_d && $1 ~ /^[a-zA-Z0-9_-]+:$/ { in_d=0 }
  ' "$compose")"
  CACHE_IMAGE="$(awk '
    $1 == "cache:" { in_d=1; next }
    in_d && $1 == "image:" { print $2; exit }
    in_d && $1 ~ /^[a-zA-Z0-9_-]+:$/ { in_d=0 }
  ' "$compose")"

  [[ -n "$SALEOR_IMAGE" && -n "$DASHBOARD_IMAGE" ]] || die "Could not parse Saleor images from ${compose}"
  POSTGRES_IMAGE="${POSTGRES_IMAGE:-library/postgres:15-alpine}"
  CACHE_IMAGE="${CACHE_IMAGE:-valkey/valkey:8.1-alpine}"
}

parse_platform_images

PUBLIC_STOREFRONT_URL="$(strip_trailing_slash "$PUBLIC_STOREFRONT_URL")"
PUBLIC_API_URL="${PUBLIC_API_URL%/}/"
[[ "$PUBLIC_DASHBOARD_URL" == */ ]] || PUBLIC_DASHBOARD_URL="${PUBLIC_DASHBOARD_URL}/"
PUBLIC_DASHBOARD_URL="$(strip_trailing_slash "$PUBLIC_DASHBOARD_URL")"
STRIPE_APP_PUBLIC_URL="$(strip_trailing_slash "$STRIPE_APP_PUBLIC_URL")"

if [[ "$(host_from_url "$SALEOR_GRAPHQL_URL")" != "$GRAPHQL_PUBLIC_HOST" ]]; then
  die "GRAPHQL_PUBLIC_HOST (${GRAPHQL_PUBLIC_HOST}) does not match SALEOR_GRAPHQL_URL host ($(host_from_url "$SALEOR_GRAPHQL_URL"))"
fi
if [[ "$(host_from_url "$PUBLIC_STOREFRONT_URL")" != "$STOREFRONT_PUBLIC_DOMAIN" ]]; then
  die "STOREFRONT_PUBLIC_DOMAIN (${STOREFRONT_PUBLIC_DOMAIN}) does not match PUBLIC_STOREFRONT_URL host ($(host_from_url "$PUBLIC_STOREFRONT_URL"))"
fi

graphql_path="${SALEOR_GRAPHQL_URL#https://}"
graphql_path="/${graphql_path#*/}"
if [[ "$SALEOR_GRAPHQL_URL" != */* ]]; then
  SALEOR_GRAPHQL_URL="${SALEOR_GRAPHQL_URL}/graphql/"
elif [[ "$SALEOR_GRAPHQL_URL" == */graphql ]]; then
  SALEOR_GRAPHQL_URL="${SALEOR_GRAPHQL_URL}/"
elif [[ "$SALEOR_GRAPHQL_URL" != */graphql/ ]]; then
  die "SALEOR_GRAPHQL_URL must end with /graphql/ (got: $SALEOR_GRAPHQL_URL)"
fi

STOREFRONT_PUBLIC_DOMAIN="$(validate_host_list "$STOREFRONT_PUBLIC_DOMAIN" "STOREFRONT_PUBLIC_DOMAIN")"
EXTRA_GRAPHQL_ORIGINS="$(validate_origin_list "${EXTRA_GRAPHQL_ORIGINS:-}" "EXTRA_GRAPHQL_ORIGINS")"
EXTRA_CLIENT_HOSTS="$(validate_host_list "${EXTRA_CLIENT_HOSTS:-}" "EXTRA_CLIENT_HOSTS")"
EXTRA_ALLOWED_HOSTS="$(validate_host_list "${EXTRA_ALLOWED_HOSTS:-}" "EXTRA_ALLOWED_HOSTS")"

api_host="$(host_from_url "$PUBLIC_API_URL")"
store_host="$(host_from_url "$PUBLIC_STOREFRONT_URL")"
dash_host="$(host_from_url "$PUBLIC_DASHBOARD_URL")"
graphql_host="$(host_from_url "$SALEOR_GRAPHQL_URL")"
graphql_authority="$(authority_from_url "$SALEOR_GRAPHQL_URL")"

ALLOWED_HOSTS="localhost,127.0.0.1,api,${api_host}"
[[ -n "$graphql_host" && "$graphql_host" != "$api_host" ]] && ALLOWED_HOSTS="${ALLOWED_HOSTS},${graphql_host}"
[[ -n "$EXTRA_ALLOWED_HOSTS" ]] && ALLOWED_HOSTS="${ALLOWED_HOSTS},${EXTRA_ALLOWED_HOSTS}"

ALLOWED_CLIENT_HOSTS="localhost,127.0.0.1,${store_host},${dash_host}"
[[ -n "$EXTRA_CLIENT_HOSTS" ]] && ALLOWED_CLIENT_HOSTS="${ALLOWED_CLIENT_HOSTS},${EXTRA_CLIENT_HOSTS}"

ALLOWED_GRAPHQL_ORIGINS="$(origin_from_url "$PUBLIC_STOREFRONT_URL"),$(origin_from_url "$PUBLIC_DASHBOARD_URL"),$(origin_from_url "$PUBLIC_API_URL")"
[[ -n "$EXTRA_GRAPHQL_ORIGINS" ]] && ALLOWED_GRAPHQL_ORIGINS="${ALLOWED_GRAPHQL_ORIGINS},${EXTRA_GRAPHQL_ORIGINS}"

NEXT_PUBLIC_SALEOR_API_URL="${SALEOR_GRAPHQL_URL}"
NEXT_PUBLIC_STOREFRONT_URL="${PUBLIC_STOREFRONT_URL}"

if [[ "$SALEOR_GRAPHQL_URL" == https://* ]]; then
  DASHBOARD_API_URL="${SALEOR_GRAPHQL_URL}"
else
  DASHBOARD_API_URL="${PUBLIC_API_URL}graphql/"
fi

SALEOR_PUBLIC_URL="$(scheme_from_url "$SALEOR_GRAPHQL_URL")://${graphql_authority}/"
DASHBOARD_EXTENSIONS_API_URL="${DASHBOARD_EXTENSIONS_API_URL:-https://apps.saleor.io/api/v1/extensions}"
validate_http_url "$DASHBOARD_EXTENSIONS_API_URL" "DASHBOARD_EXTENSIONS_API_URL" 0
STRIPE_APP_ALLOWED_DOMAIN_PATTERN="^$(escape_regex "$SALEOR_GRAPHQL_URL")$"

for var in STOREFRONT_PORT API_PORT DASHBOARD_PORT HEALTH_PORT NODE_EXPORTER_PORT POSTGRES_EXPORTER_PORT SALEOR_METRICS_PORT STRIPE_APP_PORT; do
  [[ -z "${!var:-}" ]] || valid_port "${!var}" || die "${var} must be a port 1-65535: ${!var}"
done
for var in HTTP_BIND HEALTH_BIND METRICS_BIND STRIPE_APP_BIND; do
  value="${!var:-0.0.0.0}"
  valid_host "$value" || die "${var} must be an IP/hostname: $value"
done

SALEOR_APPS_DIR="${SALEOR_APPS_DIR:-/opt/saleor-apps}"
SALEOR_APPS_DATA_DIR="${SALEOR_APPS_DATA_DIR:-/opt/saleor-apps-data/stripe}"
DUMP_DIR="${DUMP_DIR:-/var/backups/heffshop}"
DUMP_KEEP_DAYS="${DUMP_KEEP_DAYS:-14}"
DUMP_ONCALENDAR="${DUMP_ONCALENDAR:-*-*-* 03:15:00}"
validate_abs_path "$SALEOR_APPS_DIR" "SALEOR_APPS_DIR"
validate_abs_path "$SALEOR_APPS_DATA_DIR" "SALEOR_APPS_DATA_DIR"
validate_abs_path "$DUMP_DIR" "DUMP_DIR"
[[ "$DUMP_KEEP_DAYS" =~ ^[0-9]+$ ]] && ((10#$DUMP_KEEP_DAYS >= 1 && 10#$DUMP_KEEP_DAYS <= 3650)) \
  || die "DUMP_KEEP_DAYS must be an integer 1-3650: $DUMP_KEEP_DAYS"
validate_no_control "$DUMP_ONCALENDAR" "DUMP_ONCALENDAR"
[[ -n "$DUMP_ONCALENDAR" ]] || die "DUMP_ONCALENDAR must not be empty"

if [[ -n "${CRON_SECRET:-}" ]]; then
  validate_no_control "$CRON_SECRET" "CRON_SECRET"
  [[ "$CRON_SECRET" != *[[:space:]]* ]] || die "CRON_SECRET must not contain whitespace"
fi

if [[ -n "${KUMA_PUSH_URL:-}" ]]; then
  validate_no_control "$KUMA_PUSH_URL" "KUMA_PUSH_URL"
  [[ "$KUMA_PUSH_URL" =~ ^https?://[^[:space:]]+$ ]] || die "KUMA_PUSH_URL must be an http(s) URL"
fi

offbox_count=0
for var in SILO_WEBDAV_URL SILO_USER SILO_APP_PASSWORD; do
  [[ -n "${!var:-}" ]] && offbox_count=$((offbox_count + 1))
done
SILO_INSECURE="${SILO_INSECURE:-0}"
if [[ "$offbox_count" -gt 0 ]]; then
  [[ "$offbox_count" -eq 3 ]] || die "Off-box backup config is partial: set all of SILO_WEBDAV_URL, SILO_USER, SILO_APP_PASSWORD (or leave all empty)"
  validate_no_control "$SILO_WEBDAV_URL" "SILO_WEBDAV_URL"
  [[ "$SILO_WEBDAV_URL" =~ ^https?://[^[:space:]]+$ ]] || die "SILO_WEBDAV_URL must be an http(s) URL"
  [[ "$SILO_USER" != *[[:space:]]* ]] || die "SILO_USER must not contain whitespace"
  validate_no_control "$SILO_APP_PASSWORD" "SILO_APP_PASSWORD"
else
  [[ "$SILO_INSECURE" == "0" ]] || die "SILO_INSECURE is set but SILO_WEBDAV_URL/SILO_USER/SILO_APP_PASSWORD are empty"
fi
[[ "$SILO_INSECURE" == "0" || "$SILO_INSECURE" == "1" ]] || die "SILO_INSECURE must be 0 or 1"

quote_env_value() {
  local value=$1
  validate_no_control "$value" "environment value"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  value="${value//\$/\\\$}"
  value="${value//\`/\\\`}"
  printf '"%s"' "$value"
}

emit_env() {
  local key=$1 value=${2-}
  printf '%s=%s\n' "$key" "$(quote_env_value "$value")"
}

umask 077

TMP_MAIN="$(mktemp "${MAIN_ENV_OUT}.XXXXXX")"
TMP_BACKUPS="$(mktemp "${BACKUPS_ENV_OUT}.XXXXXX")"
TMP_OFFBOX="$(mktemp "${OFFBOX_ENV_OUT}.XXXXXX")"
TMP_STRIPE="$(mktemp "${STRIPE_ENV_OUT}.XXXXXX")"
trap 'rm -f "$TMP_MAIN" "$TMP_BACKUPS" "$TMP_OFFBOX" "$TMP_STRIPE"' EXIT

{
  echo "# Generated by scripts/render-environment.sh (${env_name}) — do not commit."
  echo "# Secrets live here only (chmod 600). RSA key: install/common/secrets/rsa.pem"
  emit_env ENVIRONMENT "${ENVIRONMENT}"
  emit_env COMPOSE_PROJECT_NAME "${COMPOSE_PROJECT_NAME}"
  emit_env HTTP_BIND "${HTTP_BIND:-0.0.0.0}"
  emit_env STOREFRONT_PORT "${STOREFRONT_PORT:-3000}"
  emit_env API_PORT "${API_PORT:-8000}"
  emit_env DASHBOARD_PORT "${DASHBOARD_PORT:-9000}"
  emit_env PUBLIC_STOREFRONT_URL "${PUBLIC_STOREFRONT_URL}"
  emit_env STOREFRONT_PUBLIC_DOMAIN "${STOREFRONT_PUBLIC_DOMAIN}"
  emit_env PUBLIC_API_URL "${PUBLIC_API_URL}"
  emit_env PUBLIC_DASHBOARD_URL "${PUBLIC_DASHBOARD_URL}/"
  emit_env SALEOR_GRAPHQL_URL "${SALEOR_GRAPHQL_URL}"
  emit_env GRAPHQL_PUBLIC_HOST "${GRAPHQL_PUBLIC_HOST}"
  emit_env SALEOR_PUBLIC_URL "${SALEOR_PUBLIC_URL}"
  emit_env DEFAULT_CHANNEL_SLUG "${DEFAULT_CHANNEL_SLUG}"
  emit_env DEFAULT_FROM_EMAIL "${DEFAULT_FROM_EMAIL}"
  emit_env EMAIL_URL "${EMAIL_URL}"
  emit_env USER_EMAIL_URL "${USER_EMAIL_URL}"
  emit_env POSTGRES_PASSWORD "${POSTGRES_PASSWORD}"
  emit_env SECRET_KEY "${SECRET_KEY}"
  emit_env ADMIN_EMAIL "${ADMIN_EMAIL}"
  emit_env ADMIN_PASSWORD "${ADMIN_PASSWORD}"
  emit_env SALEOR_IMAGE "${SALEOR_IMAGE}"
  emit_env DASHBOARD_IMAGE "${DASHBOARD_IMAGE}"
  emit_env POSTGRES_IMAGE "${POSTGRES_IMAGE}"
  emit_env CACHE_IMAGE "${CACHE_IMAGE}"
  emit_env ALLOWED_HOSTS "${ALLOWED_HOSTS}"
  emit_env ALLOWED_CLIENT_HOSTS "${ALLOWED_CLIENT_HOSTS}"
  emit_env ALLOWED_GRAPHQL_ORIGINS "${ALLOWED_GRAPHQL_ORIGINS}"
  emit_env EXTRA_GRAPHQL_ORIGINS "${EXTRA_GRAPHQL_ORIGINS}"
  emit_env EXTRA_CLIENT_HOSTS "${EXTRA_CLIENT_HOSTS}"
  emit_env EXTRA_ALLOWED_HOSTS "${EXTRA_ALLOWED_HOSTS}"
  emit_env NEXT_PUBLIC_SALEOR_API_URL "${NEXT_PUBLIC_SALEOR_API_URL}"
  emit_env NEXT_PUBLIC_STOREFRONT_URL "${NEXT_PUBLIC_STOREFRONT_URL}"
  emit_env DASHBOARD_API_URL "${DASHBOARD_API_URL}"
  emit_env DASHBOARD_EXTENSIONS_API_URL "${DASHBOARD_EXTENSIONS_API_URL}"
  emit_env DEBUG "${DEBUG:-False}"
  emit_env PLAYGROUND_ENABLED "${PLAYGROUND_ENABLED:-False}"
  emit_env HTTP_IP_FILTER_ENABLED "${HTTP_IP_FILTER_ENABLED:-True}"
  emit_env HTTP_IP_FILTER_ALLOW_LOOPBACK_IPS "${HTTP_IP_FILTER_ALLOW_LOOPBACK_IPS:-True}"
  emit_env HEALTH_BIND "${HEALTH_BIND:-${HTTP_BIND:-0.0.0.0}}"
  emit_env HEALTH_PORT "${HEALTH_PORT:-9080}"
  emit_env METRICS_BIND "${METRICS_BIND:-${HTTP_BIND:-0.0.0.0}}"
  emit_env NODE_EXPORTER_PORT "${NODE_EXPORTER_PORT:-9100}"
  emit_env POSTGRES_EXPORTER_PORT "${POSTGRES_EXPORTER_PORT:-9187}"
  emit_env SALEOR_METRICS_PORT "${SALEOR_METRICS_PORT:-8889}"
  emit_env DUMP_DIR "${DUMP_DIR}"
  emit_env DUMP_KEEP_DAYS "${DUMP_KEEP_DAYS}"
  emit_env DUMP_ONCALENDAR "${DUMP_ONCALENDAR}"
  emit_env OTEL_SERVICE_NAME "${OTEL_SERVICE_NAME:-saleor}"
  emit_env OTEL_TRACES_EXPORTER "${OTEL_TRACES_EXPORTER:-otlp}"
  emit_env OTEL_METRICS_EXPORTER "${OTEL_METRICS_EXPORTER:-otlp}"
  emit_env OTEL_EXPORTER_OTLP_ENDPOINT "${OTEL_EXPORTER_OTLP_ENDPOINT:-http://otel-collector:4317}"
} >"$TMP_MAIN"

{
  echo "# Generated by scripts/render-environment.sh (${env_name}) — do not commit."
  echo "# Backup settings (dump-db) and optional Kuma push heartbeat."
  emit_env DUMP_DIR "${DUMP_DIR}"
  emit_env DUMP_KEEP_DAYS "${DUMP_KEEP_DAYS}"
  emit_env DUMP_ONCALENDAR "${DUMP_ONCALENDAR}"
  [[ -n "${KUMA_PUSH_URL:-}" ]] && emit_env KUMA_PUSH_URL "${KUMA_PUSH_URL}"
} >"$TMP_BACKUPS"

{
  echo "# Generated by scripts/render-environment.sh (${env_name}) — do not commit."
  echo "# Optional off-box WebDAV backup destination (Silo Nextcloud)."
  if [[ "$offbox_count" -eq 3 ]]; then
    emit_env SILO_WEBDAV_URL "${SILO_WEBDAV_URL}"
    emit_env SILO_USER "${SILO_USER}"
    emit_env SILO_APP_PASSWORD "${SILO_APP_PASSWORD}"
    emit_env SILO_INSECURE "${SILO_INSECURE}"
  fi
} >"$TMP_OFFBOX"

{
  echo "# Generated by scripts/render-environment.sh (${env_name}) — do not commit."
  emit_env NODE_ENV "production"
  emit_env ENV "${ENVIRONMENT}"
  emit_env APL "file"
  emit_env PORT "3000"
  emit_env APP_API_BASE_URL "${STRIPE_APP_PUBLIC_URL}"
  emit_env APP_IFRAME_BASE_URL "${STRIPE_APP_PUBLIC_URL}"
  emit_env APP_NAME "${APP_NAME:-Stripe}"
  emit_env MANIFEST_APP_ID "${MANIFEST_APP_ID:-saleor.app.payment.stripe}"
  emit_env APP_LOG_LEVEL "${APP_LOG_LEVEL:-info}"
  emit_env AWS_REGION "${AWS_REGION:-localhost}"
  emit_env AWS_ENDPOINT_URL "${AWS_ENDPOINT_URL:-http://heff-dynamodb:8000}"
  emit_env AWS_ACCESS_KEY_ID "${AWS_ACCESS_KEY_ID:-local}"
  emit_env AWS_SECRET_ACCESS_KEY "${AWS_SECRET_ACCESS_KEY:-local}"
  emit_env DYNAMODB_MAIN_TABLE_NAME "${DYNAMODB_MAIN_TABLE_NAME:-stripe-main-table}"
  emit_env OTEL_ENABLED "${OTEL_ENABLED:-false}"
  emit_env ALLOWED_DOMAIN_PATTERN "${STRIPE_APP_ALLOWED_DOMAIN_PATTERN}"
  emit_env SECRET_KEY "${STRIPE_APP_SECRET_KEY}"
  emit_env CRON_SECRET "${CRON_SECRET:-}"
  emit_env SALEOR_APPS_DIR "${SALEOR_APPS_DIR}"
  emit_env SALEOR_APPS_DATA_DIR "${SALEOR_APPS_DATA_DIR}"
  emit_env STRIPE_APP_BIND "${STRIPE_APP_BIND:-0.0.0.0}"
  emit_env STRIPE_APP_PORT "${STRIPE_APP_PORT:-6020}"
} >"$TMP_STRIPE"

chmod 600 "$TMP_MAIN" "$TMP_BACKUPS" "$TMP_OFFBOX" "$TMP_STRIPE"
mv "$TMP_MAIN" "$MAIN_ENV_OUT"
mv "$TMP_BACKUPS" "$BACKUPS_ENV_OUT"
mv "$TMP_OFFBOX" "$OFFBOX_ENV_OUT"
mv "$TMP_STRIPE" "$STRIPE_ENV_OUT"
trap - EXIT

owner="${HEFFSHOP_ENV_OWNER:-heffshop}"
if [[ "${SKIP_ENV_CHOWN:-0}" == "1" ]]; then
  echo "WARNING: SKIP_ENV_CHOWN=1; rendered files remain owned by $(id -un)." >&2
else
  id -u "$owner" >/dev/null 2>&1 || die "Owner user ${owner} not found; create it, set HEFFSHOP_ENV_OWNER, or set SKIP_ENV_CHOWN=1"
  owner_group="$(id -gn "$owner")"
  chown "${owner}:${owner_group}" "$MAIN_ENV_OUT" "$BACKUPS_ENV_OUT" "$OFFBOX_ENV_OUT" "$STRIPE_ENV_OUT" \
    || die "Failed to chown rendered files to ${owner}:${owner_group}"
fi
chmod 600 "$MAIN_ENV_OUT" "$BACKUPS_ENV_OUT" "$OFFBOX_ENV_OUT" "$STRIPE_ENV_OUT"

echo "Rendered ${env_name}:"
echo "  ${MAIN_ENV_OUT}"
echo "  ${BACKUPS_ENV_OUT}"
echo "  ${OFFBOX_ENV_OUT}"
echo "  ${STRIPE_ENV_OUT}"
