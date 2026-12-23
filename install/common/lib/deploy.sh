#!/usr/bin/env bash
# Write env, compose, systemd, and start the Docker stack.

if ! declare -F msg_ok >/dev/null 2>&1; then
  msg_ok() { echo "[OK] $*"; }
  msg_info() { echo "[..] $*"; }
  msg_error() { echo "[!!] $*" >&2; }
fi

if ! declare -F load_env_file >/dev/null 2>&1; then
  if [[ -f "${COMMON_DIR:-}/lib/envfile.sh" ]]; then
    # shellcheck disable=SC1091
    source "${COMMON_DIR}/lib/envfile.sh"
  elif [[ -n "${BASH_SOURCE[0]:-}" && -f "$(dirname "${BASH_SOURCE[0]}")/envfile.sh" ]]; then
    # shellcheck disable=SC1091
    source "$(dirname "${BASH_SOURCE[0]}")/envfile.sh"
  fi
fi

verbose_enabled() {
  case "${VERBOSE:-no}" in
    yes | YES | true | TRUE | 1 | on | ON) return 0 ;;
    *) return 1 ;;
  esac
}

# Hide line-by-line command output unless VERBOSE is on. Heartbeats keep the
# community-scripts spinner from looking stuck. On failure, print the log tail.
run_logged() {
  local label=$1
  local interval=$2
  shift 2
  if [[ "${1:-}" == "--" ]]; then
    shift
  fi
  if verbose_enabled; then
    "$@"
    return
  fi

  local log pid rc=0 elapsed=0 line
  log="$(mktemp "${TMPDIR:-/tmp}/heffshop-run.XXXXXX")"
  "$@" >"$log" 2>&1 &
  pid=$!

  while kill -0 "$pid" 2>/dev/null; do
    sleep 1
    elapsed=$((elapsed + 1))
    ((elapsed % interval == 0)) || continue
    kill -0 "$pid" 2>/dev/null || break
    line="$(
      tr '\r' '\n' <"$log" 2>/dev/null \
        | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g' \
        | grep -E '[[:alnum:]]' \
        | tail -1 \
        | cut -c1-100 || true
    )" || true
    printf '\n[..] %s… %dm%02ds%s\n' \
      "$label" "$((elapsed / 60))" "$((elapsed % 60))" \
      "${line:+ — ${line}}" >&2
  done

  wait "$pid" || rc=$?
  if [[ $rc -ne 0 ]]; then
    msg_error "${label} failed — last log lines:"
    tail -n 50 "$log" >&2 || true
  fi
  rm -f "$log"
  return "$rc"
}

ensure_service_user() {
  local user="${SERVICE_USER:-heffshop}"
  local uid="${SERVICE_UID:-10001}"
  if ! id -u "$user" >/dev/null 2>&1; then
    useradd --system --uid "$uid" --home-dir "$INSTALL_DIR" --no-create-home \
      --shell /usr/sbin/nologin "$user"
    msg_ok "Created service user ${user} (uid ${uid})"
  else
    msg_ok "Using service user ${user}"
  fi
  if getent group docker >/dev/null 2>&1; then
    usermod -aG docker "$user" 2>/dev/null || true
  fi
}

harden_install_perms() {
  local user="${SERVICE_USER:-heffshop}"
  local env_file="${COMMON_DIR}/.env.production"
  local rsa_path="${SECRETS_DIR:-${COMMON_DIR}/secrets}/rsa.pem"

  chown -R "${user}:${user}" "$INSTALL_DIR" 2>/dev/null || true
  if [[ -f "$env_file" ]]; then
    chmod 600 "$env_file"
    chown "${user}:${user}" "$env_file"
  fi
  if [[ -d "${COMMON_DIR}/secrets" ]]; then
    chmod 700 "${COMMON_DIR}/secrets"
    chown "${user}:${user}" "${COMMON_DIR}/secrets"
  fi
  if [[ -f "$rsa_path" ]]; then
    chmod 400 "$rsa_path"
    chown "${user}:${user}" "$rsa_path"
  fi
}

install_git() {
  local user="${SERVICE_USER:-heffshop}"
  if [[ ! -d "${INSTALL_DIR}/.git" ]]; then
    return 1
  fi
  if [[ "$(id -un 2>/dev/null || true)" == "$user" ]]; then
    git -C "$INSTALL_DIR" "$@"
    return
  fi
  if [[ ${EUID:-0} -eq 0 ]] && id -u "$user" >/dev/null 2>&1 \
    && [[ "$(stat -c '%U' "${INSTALL_DIR}/.git" 2>/dev/null || true)" == "$user" ]]; then
    if command -v runuser >/dev/null 2>&1; then
      runuser -u "$user" -- git -C "$INSTALL_DIR" "$@"
    else
      su -s /bin/sh "$user" -c "git -C $(printf '%q' "$INSTALL_DIR") $(printf '%q ' "$@")"
    fi
    return
  fi
  git -c "safe.directory=${INSTALL_DIR}" -C "$INSTALL_DIR" "$@"
}

upsert_env_var() {
  local file=$1 key=$2 value=$3 tmp
  [[ -f "$file" ]] || return 1
  tmp="$(mktemp)"
  awk -v k="$key" -v v="$value" '
    BEGIN { done = 0 }
    index($0, k "=") == 1 && !done { print k "=" v; done = 1; next }
    { print }
    END { if (!done) print k "=" v }
  ' "$file" >"$tmp" && mv "$tmp" "$file"
}

# env_file_get / load_env_file live in envfile.sh and parse instead of sourcing.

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

normalize_graphql_url() {
  local url=$1
  url="${url%/}"
  if [[ "$url" != */graphql ]]; then
    url="${url}/graphql"
  fi
  printf '%s/' "$url"
}

# Read image tags from the checked-out saleor-platform compose file.
# Does not edit the submodule.
parse_platform_images() {
  local compose="${PLATFORM_DIR}/docker-compose.yml"
  [[ -f "$compose" ]] || {
    msg_error "Missing ${compose} — clone with submodules"
    return 1
  }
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
  [[ -n "$SALEOR_IMAGE" && -n "$DASHBOARD_IMAGE" ]] || {
    msg_error "Could not parse Saleor images from ${compose}"
    return 1
  }
  POSTGRES_IMAGE="${POSTGRES_IMAGE:-library/postgres:15-alpine}"
  CACHE_IMAGE="${CACHE_IMAGE:-valkey/valkey:8.1-alpine}"
  export SALEOR_IMAGE DASHBOARD_IMAGE POSTGRES_IMAGE CACHE_IMAGE
}

ensure_public_urls() {
  local ip
  ip="${LOCAL_IP:-}"
  [[ -z "$ip" ]] && ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
  [[ -z "$ip" ]] && ip="127.0.0.1"
  if [[ -z "${PUBLIC_STOREFRONT_URL:-}" && -n "${STOREFRONT_PUBLIC_DOMAIN:-}" ]]; then
    PUBLIC_STOREFRONT_URL="https://${STOREFRONT_PUBLIC_DOMAIN}"
  fi
  if [[ -z "${PUBLIC_API_URL:-}" && -n "${LAN_API_HOST:-}" ]]; then
    PUBLIC_API_URL="http://${LAN_API_HOST}:${API_PORT:-8000}/"
  fi
  if [[ -z "${PUBLIC_DASHBOARD_URL:-}" && -n "${LAN_DASHBOARD_HOST:-}" ]]; then
    PUBLIC_DASHBOARD_URL="http://${LAN_DASHBOARD_HOST}:${DASHBOARD_PORT:-9000}/"
  fi
  if [[ -z "${PUBLIC_STOREFRONT_URL:-}" ]]; then
    PUBLIC_STOREFRONT_URL="http://${LAN_STOREFRONT_HOST:-$ip}:${STOREFRONT_PORT:-3000}"
  fi
  if [[ -z "${PUBLIC_API_URL:-}" ]]; then
    PUBLIC_API_URL="http://${ip}:${API_PORT:-8000}/"
  fi
  if [[ -z "${PUBLIC_DASHBOARD_URL:-}" ]]; then
    PUBLIC_DASHBOARD_URL="http://${ip}:${DASHBOARD_PORT:-9000}/"
  fi
  PUBLIC_STOREFRONT_URL="${PUBLIC_STOREFRONT_URL%/}"
  [[ "${PUBLIC_API_URL}" == */ ]] || PUBLIC_API_URL="${PUBLIC_API_URL}/"
  [[ "${PUBLIC_DASHBOARD_URL}" == */ ]] || PUBLIC_DASHBOARD_URL="${PUBLIC_DASHBOARD_URL}/"
  export PUBLIC_STOREFRONT_URL PUBLIC_API_URL PUBLIC_DASHBOARD_URL
}

# SALEOR_GRAPHQL_URL is the only storefront GraphQL setting.
ensure_graphql_url() {
  ensure_public_urls
  if [[ -z "${SALEOR_GRAPHQL_URL:-}" && -n "${GRAPHQL_PUBLIC_HOST:-}" ]]; then
    SALEOR_GRAPHQL_URL="https://${GRAPHQL_PUBLIC_HOST}/graphql/"
  fi
  if [[ -z "${SALEOR_GRAPHQL_URL:-}" ]]; then
    # Public GraphQL host is still unnamed. Use LAN GraphQL so codegen can reach the API.
    SALEOR_GRAPHQL_URL="${PUBLIC_API_URL}graphql/"
  fi
  SALEOR_GRAPHQL_URL="$(normalize_graphql_url "$SALEOR_GRAPHQL_URL")"
  export SALEOR_GRAPHQL_URL
}

derive_runtime_urls() {
  ensure_graphql_url
  local api_host store_host dash_host graphql_host graphql_authority ip
  api_host="$(host_from_url "$PUBLIC_API_URL")"
  store_host="$(host_from_url "$PUBLIC_STOREFRONT_URL")"
  dash_host="$(host_from_url "$PUBLIC_DASHBOARD_URL")"
  graphql_host="$(host_from_url "$SALEOR_GRAPHQL_URL")"
  graphql_authority="$(authority_from_url "$SALEOR_GRAPHQL_URL")"
  ip="${LOCAL_IP:-}"
  [[ -z "$ip" ]] && ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
  ALLOWED_HOSTS="localhost,127.0.0.1,api,${api_host}"
  [[ -n "$graphql_host" && "$graphql_host" != "$api_host" ]] && ALLOWED_HOSTS="${ALLOWED_HOSTS},${graphql_host}"
  [[ -n "$ip" && "$ip" != "$api_host" ]] && ALLOWED_HOSTS="${ALLOWED_HOSTS},${ip}"
  ALLOWED_CLIENT_HOSTS="localhost,127.0.0.1,${store_host},${dash_host}"
  [[ -n "$ip" ]] && ALLOWED_CLIENT_HOSTS="${ALLOWED_CLIENT_HOSTS},${ip}"
  ALLOWED_GRAPHQL_ORIGINS="$(origin_from_url "$PUBLIC_STOREFRONT_URL"),$(origin_from_url "$PUBLIC_DASHBOARD_URL"),$(origin_from_url "$PUBLIC_API_URL")"
  NEXT_PUBLIC_SALEOR_API_URL="${SALEOR_GRAPHQL_URL}"
  NEXT_PUBLIC_STOREFRONT_URL="${PUBLIC_STOREFRONT_URL}"
  DASHBOARD_API_URL="${PUBLIC_API_URL}graphql/"
  # Saleor builds media/thumbnail URLs from PUBLIC_URL. Point it at the GraphQL host.
  SALEOR_PUBLIC_URL="$(scheme_from_url "$SALEOR_GRAPHQL_URL")://${graphql_authority}/"
  if [[ -z "${EMAIL_URL:-}" ]]; then
    EMAIL_URL="smtp://mailpit:1025"
  fi
  export ALLOWED_HOSTS ALLOWED_CLIENT_HOSTS ALLOWED_GRAPHQL_ORIGINS
  export NEXT_PUBLIC_SALEOR_API_URL NEXT_PUBLIC_STOREFRONT_URL DASHBOARD_API_URL
  export SALEOR_PUBLIC_URL EMAIL_URL
}

refresh_derived_urls() {
  local env_file="${COMMON_DIR}/.env.production"
  [[ -f "$env_file" ]] || return 0
  derive_runtime_urls
  upsert_env_var "$env_file" SALEOR_GRAPHQL_URL "$SALEOR_GRAPHQL_URL"
  upsert_env_var "$env_file" SALEOR_PUBLIC_URL "$SALEOR_PUBLIC_URL"
  upsert_env_var "$env_file" NEXT_PUBLIC_SALEOR_API_URL "$NEXT_PUBLIC_SALEOR_API_URL"
  upsert_env_var "$env_file" NEXT_PUBLIC_STOREFRONT_URL "$NEXT_PUBLIC_STOREFRONT_URL"
  upsert_env_var "$env_file" DASHBOARD_API_URL "$DASHBOARD_API_URL"
  upsert_env_var "$env_file" ALLOWED_HOSTS "$ALLOWED_HOSTS"
  upsert_env_var "$env_file" ALLOWED_CLIENT_HOSTS "$ALLOWED_CLIENT_HOSTS"
  upsert_env_var "$env_file" ALLOWED_GRAPHQL_ORIGINS "$ALLOWED_GRAPHQL_ORIGINS"
  chmod 600 "$env_file"
}

write_env_file() {
  local env_file=$1
  parse_platform_images
  derive_runtime_urls
  cat >"$env_file" <<EOF
# Generated by install — edit and re-run: systemctl restart shop
# Secrets live here only (chmod 600). RSA key: install/common/secrets/rsa.pem
HTTP_BIND=${HTTP_BIND:-0.0.0.0}
STOREFRONT_PORT=${STOREFRONT_PORT}
API_PORT=${API_PORT}
DASHBOARD_PORT=${DASHBOARD_PORT}
PUBLIC_STOREFRONT_URL=${PUBLIC_STOREFRONT_URL}
PUBLIC_API_URL=${PUBLIC_API_URL}
PUBLIC_DASHBOARD_URL=${PUBLIC_DASHBOARD_URL}
SALEOR_GRAPHQL_URL=${SALEOR_GRAPHQL_URL}
SALEOR_PUBLIC_URL=${SALEOR_PUBLIC_URL}
DEFAULT_CHANNEL_SLUG=${DEFAULT_CHANNEL_SLUG}
DEFAULT_FROM_EMAIL=${DEFAULT_FROM_EMAIL}
EMAIL_URL=${EMAIL_URL}
POSTGRES_PASSWORD=${POSTGRES_PASSWORD}
SECRET_KEY=${SECRET_KEY}
ADMIN_EMAIL=${ADMIN_EMAIL}
ADMIN_PASSWORD=${ADMIN_PASSWORD}
SALEOR_IMAGE=${SALEOR_IMAGE}
DASHBOARD_IMAGE=${DASHBOARD_IMAGE}
POSTGRES_IMAGE=${POSTGRES_IMAGE}
CACHE_IMAGE=${CACHE_IMAGE}
ALLOWED_HOSTS=${ALLOWED_HOSTS}
ALLOWED_CLIENT_HOSTS=${ALLOWED_CLIENT_HOSTS}
ALLOWED_GRAPHQL_ORIGINS=${ALLOWED_GRAPHQL_ORIGINS}
NEXT_PUBLIC_SALEOR_API_URL=${NEXT_PUBLIC_SALEOR_API_URL}
NEXT_PUBLIC_STOREFRONT_URL=${NEXT_PUBLIC_STOREFRONT_URL}
DASHBOARD_API_URL=${DASHBOARD_API_URL}
DEBUG=False
PLAYGROUND_ENABLED=False
HTTP_IP_FILTER_ENABLED=${HTTP_IP_FILTER_ENABLED:-True}
HTTP_IP_FILTER_ALLOW_LOOPBACK_IPS=${HTTP_IP_FILTER_ALLOW_LOOPBACK_IPS:-True}
HEALTH_BIND=${HEALTH_BIND:-${HTTP_BIND:-0.0.0.0}}
HEALTH_PORT=${HEALTH_PORT:-9080}
METRICS_BIND=${METRICS_BIND:-${HTTP_BIND:-0.0.0.0}}
NODE_EXPORTER_PORT=${NODE_EXPORTER_PORT:-9100}
POSTGRES_EXPORTER_PORT=${POSTGRES_EXPORTER_PORT:-9187}
SALEOR_METRICS_PORT=${SALEOR_METRICS_PORT:-8889}
DUMP_DIR=${DUMP_DIR:-/var/backups/heffshop}
DUMP_KEEP_DAYS=${DUMP_KEEP_DAYS:-14}
DUMP_ONCALENDAR="${DUMP_ONCALENDAR:-*-*-* 03:15:00}"
MEDIA_IMAGE_HOST=${MEDIA_IMAGE_HOST:-shop.heff.industries}
FIREWALL_ENABLE=${FIREWALL_ENABLE:-yes}
FIREWALL_LAN_CIDRS=${FIREWALL_LAN_CIDRS:-192.168.0.0/24,10.30.0.0/24}
FIREWALL_LAN_CIDRS_V6=${FIREWALL_LAN_CIDRS_V6:-fe80::/10}
OTEL_SERVICE_NAME=${OTEL_SERVICE_NAME:-saleor}
OTEL_TRACES_EXPORTER=${OTEL_TRACES_EXPORTER:-otlp}
OTEL_METRICS_EXPORTER=${OTEL_METRICS_EXPORTER:-otlp}
OTEL_EXPORTER_OTLP_ENDPOINT=${OTEL_EXPORTER_OTLP_ENDPOINT:-http://otel-collector:4317}
EOF
  chmod 600 "$env_file"
}

refresh_image_pins() {
  local env_file="${COMMON_DIR}/.env.production"
  [[ -f "$env_file" ]] || return 0
  parse_platform_images
  upsert_env_var "$env_file" SALEOR_IMAGE "$SALEOR_IMAGE"
  upsert_env_var "$env_file" DASHBOARD_IMAGE "$DASHBOARD_IMAGE"
  upsert_env_var "$env_file" POSTGRES_IMAGE "$POSTGRES_IMAGE"
  upsert_env_var "$env_file" CACHE_IMAGE "$CACHE_IMAGE"
  chmod 600 "$env_file"
}

ensure_rsa_key() {
  local rsa_path="${SECRETS_DIR}/rsa.pem"
  mkdir -p "$SECRETS_DIR"
  if [[ ! -f "$rsa_path" ]]; then
    if verbose_enabled; then
      openssl genrsa -out "$rsa_path" 4096
    else
      openssl genrsa -out "$rsa_path" 4096 >/dev/null 2>&1
    fi
    msg_ok "Generated Saleor RSA private key"
  else
    msg_ok "Reusing existing Saleor RSA private key"
  fi
  chmod 400 "$rsa_path"
}

ensure_secret_key() {
  if [[ -z "${SECRET_KEY:-}" ]]; then
    SECRET_KEY="$(random_alnum 50)"
  fi
  export SECRET_KEY
}

sync_submodules() {
  msg_info "Checking out Saleor submodules at recorded commits"
  install_git submodule sync --recursive
  install_git submodule update --init --recursive
  if [[ ! -f "${PLATFORM_DIR}/docker-compose.yml" || ! -f "${STOREFRONT_DIR}/Dockerfile" ]]; then
    msg_error "Submodules missing after checkout"
    return 1
  fi
  local plat store
  plat="$(git -c "safe.directory=${PLATFORM_DIR}" -C "${PLATFORM_DIR}" rev-parse --short HEAD 2>/dev/null || echo '?')"
  store="$(git -c "safe.directory=${STOREFRONT_DIR}" -C "${STOREFRONT_DIR}" rev-parse --short HEAD 2>/dev/null || echo '?')"
  msg_ok "Submodules ready (platform ${plat}; storefront ${store})"
}

compose() {
  local -a files=(-f docker-compose.yml)
  if [[ -f docker-compose.override.yml ]]; then
    files+=(-f docker-compose.override.yml)
  fi
  "$CONTAINER_BIN" compose "${files[@]}" --env-file .env.production "$@"
}

wait_for_api() {
  local url="http://127.0.0.1:${API_PORT:-8000}/graphql/"
  local _attempt
  msg_info "Waiting for Saleor GraphQL"
  for _attempt in $(seq 1 90); do
    if curl -fsS --max-time 3 -H 'Content-Type: application/json' \
      -d '{"query":"{ shop { name } }"}' "$url" >/dev/null 2>&1; then
      msg_ok "Saleor API is up"
      return 0
    fi
    sleep 2
  done
  msg_error "Saleor API did not become ready at ${url}"
  compose logs --tail 80 api || true
  return 1
}

run_migrate() {
  msg_info "Applying Saleor migrations"
  run_logged "applying migrations" 5 -- \
    compose run --rm --no-deps -T api python3 manage.py migrate --noinput
  msg_ok "Migrations applied"
}

ensure_superuser() {
  local email="${ADMIN_EMAIL:-}"
  local password="${ADMIN_PASSWORD:-}"
  [[ -n "$email" && -n "$password" ]] || return 0
  msg_info "Ensuring dashboard superuser ${email}"
  compose run --rm --no-deps -T \
    -e DJANGO_SUPERUSER_EMAIL="$email" \
    -e DJANGO_SUPERUSER_PASSWORD="$password" \
    api python3 manage.py createsuperuser --noinput >/dev/null 2>&1 || true
  msg_ok "Superuser ready (password is in .env.production)"
}

maybe_populatedb() {
  if [[ "${POPULATE_DB:-no}" == "yes" ]]; then
    msg_info "Loading Saleor example data (POPULATE_DB=yes)"
    run_logged "loading example data" 5 -- \
      compose run --rm --no-deps -T api python3 manage.py populatedb --noinput || true
    msg_ok "Example data loaded"
  fi
}

ipv4_is_public() {
  local ip=$1 a b c d
  [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  IFS=. read -r a b c d <<<"$ip"
  [[ "$a" -eq 0 || "$a" -eq 10 || "$a" -eq 127 ]] && return 1
  [[ "$a" -eq 169 && "$b" -eq 254 ]] && return 1
  [[ "$a" -eq 192 && "$b" -eq 168 ]] && return 1
  [[ "$a" -eq 172 && "$b" -ge 16 && "$b" -le 31 ]] && return 1
  [[ "$a" -eq 100 && "$b" -ge 64 && "$b" -le 127 ]] && return 1
  [[ "$a" -ge 224 ]] && return 1
  return 0
}

ipv6_is_public() {
  local ip=${1,,}
  [[ "$ip" == *:* ]] || return 1
  [[ "$ip" == "::1" || "$ip" == "::" ]] && return 1
  [[ "$ip" == fe80:* || "$ip" == fc* || "$ip" == fd* ]] && return 1
  return 0
}

resolve_host_addrs() {
  local host=$1
  if command -v getent >/dev/null 2>&1; then
    getent ahosts "$host" 2>/dev/null | awk '{print $1}' | awk 'NF && !seen[$0]++'
    return 0
  fi
  return 0
}

# Copy the storefront submodule into a deploy-time build context and restrict
# Next image hosts. Does not change submodule pointers or contents.
prepare_storefront_build() {
  local src="${STOREFRONT_DIR}"
  local dest="${COMMON_DIR}/storefront-build"
  local cfg host media_host extra_host public_ip="" addr unoptimized=0
  local -a patch_hosts=()

  [[ -f "${src}/Dockerfile" && -f "${src}/next.config.js" ]] || {
    msg_error "Storefront submodule is missing Dockerfile or next.config.js"
    return 1
  }
  if ! command -v python3 >/dev/null 2>&1; then
    if [[ ${EUID:-0} -eq 0 ]]; then
      apt-get install -y python3 >/dev/null
    fi
  fi
  if ! command -v python3 >/dev/null 2>&1; then
    msg_error "python3 is required to patch the storefront image config"
    return 1
  fi

  rm -rf "$dest"
  mkdir -p "$dest"
  tar -C "$src" --exclude .git -cf - . | tar -C "$dest" -xf -

  media_host="${MEDIA_IMAGE_HOST:-shop.heff.industries}"
  patch_hosts+=("$media_host")
  extra_host="$(host_from_url "${SALEOR_PUBLIC_URL:-${PUBLIC_API_URL:-}}")"
  extra_host="${extra_host,,}"
  if [[ -n "$extra_host" && "$extra_host" != "$media_host" && "$extra_host" != "localhost" && "$extra_host" != "127.0.0.1" && "$extra_host" =~ ^[a-z0-9.-]+$ ]]; then
    patch_hosts+=("$extra_host")
  fi

  while IFS= read -r addr; do
    [[ -n "$addr" ]] || continue
    if ipv4_is_public "$addr" || ipv6_is_public "$addr"; then
      public_ip="$addr"
      break
    fi
  done < <(resolve_host_addrs "$media_host")

  if [[ -n "$public_ip" ]]; then
    unoptimized=0
    msg_ok "Media host ${media_host} resolves to a public address — storefront will fetch that path"
  else
    unoptimized=1
    msg_ok "Media host ${media_host} is not a public address — serving images without the Next optimizer"
  fi

  local -a patch_cmd=(python3 "${COMMON_DIR}/lib/patch-storefront-images.py" "${dest}/next.config.js")
  for host in "${patch_hosts[@]}"; do
    patch_cmd+=(--host "$host")
  done
  if [[ "$unoptimized" -eq 1 ]]; then
    patch_cmd+=(--unoptimized)
  fi
  "${patch_cmd[@]}"

  write_storefront_compose_override "$media_host" "$public_ip"
}

write_storefront_compose_override() {
  local media_host=$1 public_ip=$2
  local override="${COMMON_DIR}/docker-compose.override.yml"
  if [[ -n "$public_ip" ]]; then
    cat >"$override" <<EOF
# Generated at deploy. Pins the storefront media host to a public address
# so the Next optimizer can fetch photos with dangerouslyAllowLocalIP left off.
services:
  storefront:
    extra_hosts:
      - "${media_host}:${public_ip}"
EOF
  else
    rm -f "$override"
  fi
}

compose_build_storefront() {
  export DOCKER_BUILDKIT=1
  export COMPOSE_DOCKER_CLI_BUILD=1
  prepare_storefront_build
  local interval="${BUILD_HEARTBEAT_SECS:-20}"
  local progress=quiet
  if verbose_enabled; then
    progress=plain
  else
    # BuildKit writes progress to /dev/tty unless this is quiet.
    export BUILDKIT_PROGRESS=quiet
  fi
  local -a build_cmd=("$CONTAINER_BIN" compose)
  if [[ "$CONTAINER_BIN" == docker ]]; then
    build_cmd+=(--progress "$progress")
  fi
  build_cmd+=(-f docker-compose.yml)
  if [[ -f docker-compose.override.yml ]]; then
    build_cmd+=(-f docker-compose.override.yml)
  fi
  build_cmd+=(--env-file .env.production build "$@" storefront)

  run_logged "building storefront" "$interval" -- "${build_cmd[@]}"
}

install_systemd() {
  local unit=/etc/systemd/system/shop.service
  local bin after requires
  local user="${SERVICE_USER:-heffshop}"
  bin="$(command -v "$CONTAINER_BIN")"
  after="network-online.target"
  requires=""
  if [[ "$CONTAINER_BIN" == docker ]]; then
    after="docker.service network-online.target"
    requires="Requires=docker.service"
  fi
  cat >"$unit" <<EOF
[Unit]
Description=heff-shop Saleor stack
After=${after}
Wants=network-online.target
${requires}

[Service]
Type=oneshot
RemainAfterExit=yes
User=${user}
Group=${user}
SupplementaryGroups=docker
WorkingDirectory=${COMMON_DIR}
ExecStart=${COMMON_DIR}/bin/compose-stack up
ExecStop=${COMMON_DIR}/bin/compose-stack down
TimeoutStartSec=0

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable -q --now shop

  local cli="${INSTALL_DIR}/install/common/bin/heffshop"
  chmod +x "$cli" "${COMMON_DIR}/bin/compose-stack" "${COMMON_DIR}/bin/dump-db" \
    "${COMMON_DIR}/bin/apply-firewall" "${INSTALL_DIR}/install/update.sh" \
    "${INSTALL_DIR}/install/postinstall.sh" "${INSTALL_DIR}/install/common/saleor-entrypoint.sh" \
    "${INSTALL_DIR}/install/common/health/server.py" \
    "${INSTALL_DIR}/install/common/lib/patch-storefront-images.py" 2>/dev/null || true
  ln -sfn "$cli" /usr/local/bin/heffshop
  printf '%s\n' '#!/bin/sh' 'exec /usr/local/bin/heffshop --update "$@"' >/usr/local/bin/shop-update
  chmod +x /usr/local/bin/shop-update
  install_backups
  install_firewall
}

rewrite_backups_env() {
  local dump_dir keep calendar backups
  backups="${COMMON_DIR}/backups.env"
  dump_dir="${DUMP_DIR:-/var/backups/heffshop}"
  keep="${DUMP_KEEP_DAYS:-14}"
  calendar="${DUMP_ONCALENDAR:-*-*-* 03:15:00}"
  # Keep an operator-chosen dump destination and schedule across updates.
  if [[ -f "$backups" ]]; then
    dump_dir="$(env_file_get "$backups" DUMP_DIR)"
    keep="$(env_file_get "$backups" DUMP_KEEP_DAYS)"
    calendar="$(env_file_get "$backups" DUMP_ONCALENDAR)"
    dump_dir="${dump_dir:-${DUMP_DIR:-/var/backups/heffshop}}"
    keep="${keep:-${DUMP_KEEP_DAYS:-14}}"
    calendar="${calendar:-${DUMP_ONCALENDAR:-*-*-* 03:15:00}}"
  fi
  mkdir -p "$dump_dir" 2>/dev/null || true
  chmod 700 "$dump_dir" 2>/dev/null || true
  cat >"$backups" <<EOF
# Dump destination is configurable. JJ has not named off-box storage yet.
DUMP_DIR=${dump_dir}
DUMP_KEEP_DAYS=${keep}
DUMP_ONCALENDAR="${calendar}"
EOF
  chmod 600 "$backups"
  DUMP_ONCALENDAR="$calendar"
  export DUMP_ONCALENDAR
}

install_backups() {
  local calendar
  rewrite_backups_env
  calendar="${DUMP_ONCALENDAR:-*-*-* 03:15:00}"
  chmod +x "${COMMON_DIR}/bin/dump-db"
  cat >/etc/systemd/system/heffshop-dump.service <<EOF
[Unit]
Description=heff-shop PostgreSQL dump
After=docker.service shop.service
Wants=docker.service

[Service]
Type=oneshot
Environment=INSTALL_DIR=${INSTALL_DIR}
EnvironmentFile=-${COMMON_DIR}/backups.env
ExecStart=${COMMON_DIR}/bin/dump-db
Nice=10
EOF
  cat >/etc/systemd/system/heffshop-dump.timer <<EOF
[Unit]
Description=heff-shop PostgreSQL dump timer

[Timer]
OnCalendar=${calendar}
Persistent=true
RandomizedDelaySec=10m

[Install]
WantedBy=timers.target
EOF
  systemctl daemon-reload
  systemctl enable -q --now heffshop-dump.timer
}

install_firewall() {
  local script="${COMMON_DIR}/bin/apply-firewall"
  local unit=/etc/systemd/system/heffshop-firewall.service
  [[ -x "$script" ]] || chmod +x "$script" 2>/dev/null || true
  [[ -f "$script" ]] || return 0
  if [[ ${EUID:-0} -ne 0 ]]; then
    msg_info "Firewall apply needs root — skip"
    return 0
  fi
  cat >"$unit" <<EOF
[Unit]
Description=heff-shop IPv4/IPv6 LAN firewall
After=docker.service network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
Environment=INSTALL_DIR=${INSTALL_DIR}
EnvironmentFile=-${COMMON_DIR}/.env.production
ExecStart=${script}

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  if "$script"; then
    systemctl enable -q heffshop-firewall.service
    msg_ok "IPv4/IPv6 LAN firewall applied (MCP :6010 not opened)"
  else
    msg_error "Firewall apply failed — shop stack is otherwise unchanged"
  fi
}

# Safe live-adjacent checks. Never print secret values. Never lock out staff.
apply_safe_host_hardening() {
  local stripe_auth="/opt/saleor-apps/apps/stripe/.saleor-app-auth.json"
  if [[ -f "$stripe_auth" ]]; then
    chmod 600 "$stripe_auth" 2>/dev/null || true
    msg_ok "Stripe app auth file mode set to 600 (value not printed)"
  fi
  if [[ -d /opt/saleor-apps ]]; then
    find /opt/saleor-apps -type d -perm -0002 -exec chmod o-w {} + 2>/dev/null || true
  fi
}

report_post_update_followups() {
  local stripe_auth="/opt/saleor-apps/apps/stripe/.saleor-app-auth.json"
  echo "Post-update follow-ups (no secret values):"
  if command -v ss >/dev/null 2>&1 && ss -lnt 2>/dev/null | grep -q ':6010 '; then
    echo "  MCP :6010 is listening. Update does not change MCP auth or publish :6010."
  else
    echo "  MCP :6010 auth is a live-only step if that proxy is installed."
  fi
  if [[ -f "$stripe_auth" ]]; then
    echo "  Stripe app auth file is present; mode is now 600 if the update could chmod it."
  else
    echo "  Stripe app auth file was not found at the documented path."
  fi
  echo "  Saleor superuser replacement stays a staff-safe manual step."
  echo "  Valkey password, metrics scrape auth, and the Stalwart certificate stay JJ choices."
  echo "  Confirm dumps: heffshop --dump and ls /var/backups/heffshop"
  echo "  Keep PLAYGROUND_ENABLED=False and allowStorefrontTraffic on."
}

quote_runtime_dump_calendar() {
  local env_file="${COMMON_DIR}/.env.production"
  local calendar
  [[ -f "$env_file" ]] || return 0
  calendar="$(env_file_get "$env_file" DUMP_ONCALENDAR)"
  calendar="${calendar:-${DUMP_ONCALENDAR:-*-*-* 03:15:00}}"
  upsert_env_var "$env_file" DUMP_ONCALENDAR "\"${calendar}\""
  upsert_env_var "$env_file" PLAYGROUND_ENABLED "False"
  upsert_env_var "$env_file" MEDIA_IMAGE_HOST "${MEDIA_IMAGE_HOST:-shop.heff.industries}"
  chmod 600 "$env_file"
}

cleanup_project_docker() {
  local dry=${1:-0}
  local bin="${CONTAINER_BIN:-docker}"
  command -v "$bin" >/dev/null 2>&1 || {
    msg_info "Docker not available — skip project prune"
    return 0
  }
  local ids
  ids="$("$bin" ps -aq -f status=exited -f name=heffshop 2>/dev/null || true)"
  if [[ -n "$ids" ]]; then
    if [[ "$dry" -eq 1 ]]; then
      msg_info "dry-run: would remove exited containers: $(echo "$ids" | tr '\n' ' ')"
    else
      # shellcheck disable=SC2086
      "$bin" rm $ids >/dev/null
      msg_ok "Removed exited heffshop containers"
    fi
  else
    msg_info "No exited heffshop containers"
  fi
}

bring_up_backend() {
  msg_info "Pulling Saleor images"
  run_logged "pulling images" 10 -- \
    compose pull api worker dashboard db cache mailpit health postgres-exporter otel-collector node-exporter
  msg_ok "Images pulled"
  msg_info "Starting database and cache"
  compose up -d db cache mailpit
  run_migrate
  ensure_superuser
  maybe_populatedb
  msg_info "Starting API, worker, and dashboard"
  compose up -d api worker dashboard
  wait_for_api
}

deploy_stack() {
  local compose_dir="${COMMON_DIR}"
  local env_file="${compose_dir}/.env.production"

  ensure_service_user
  chown -R "${SERVICE_USER:-heffshop}:${SERVICE_USER:-heffshop}" "$INSTALL_DIR" 2>/dev/null || true
  sync_submodules
  ensure_secret_key
  ensure_rsa_key
  write_env_file "$env_file"
  quote_runtime_dump_calendar
  harden_install_perms

  cd "$compose_dir" || return 1
  # shellcheck disable=SC1091
  source "${INSTALL_DIR}/scripts/lib/container.sh"
  require_container

  bring_up_backend

  msg_info "Building storefront image (Next.js — may take several minutes)"
  compose_build_storefront "$@"
  msg_ok "Built storefront image"

  msg_info "Starting storefront"
  compose up -d --remove-orphans
  msg_ok "Stack running — shop ${HTTP_BIND:-0.0.0.0}:${STOREFRONT_PORT}"

  install_systemd
  echo "${BRANCH}" >"${compose_dir}/.install-version"
  harden_install_perms
  apply_safe_host_hardening
  report_post_update_followups

  if [[ -x "${INSTALL_DIR}/install/postinstall.sh" ]]; then
    export INSTALL_DIR
    "${INSTALL_DIR}/install/postinstall.sh" --fresh
  fi
}

rebuild_storefront() {
  local compose_dir="${COMMON_DIR}"
  [[ -f "${compose_dir}/.env.production" ]] || return 1
  cd "$compose_dir" || return 1
  # shellcheck disable=SC1091
  source "${INSTALL_DIR}/scripts/lib/container.sh"
  require_container
  load_env_file "${compose_dir}/.env.production"
  refresh_derived_urls
  load_env_file "${compose_dir}/.env.production"
  wait_for_api
  msg_info "Rebuilding storefront for SALEOR_GRAPHQL_URL=${SALEOR_GRAPHQL_URL}"
  compose_build_storefront "$@"
  compose up -d --remove-orphans
  msg_ok "Storefront rebuilt for ${SALEOR_GRAPHQL_URL}"
}

update_stack() {
  local compose_dir="${COMMON_DIR}"
  [[ -d "$INSTALL_DIR/.git" ]] || return 1

  ensure_service_user
  chown -R "${SERVICE_USER:-heffshop}:${SERVICE_USER:-heffshop}" "$INSTALL_DIR" 2>/dev/null || true
  msg_info "Pulling latest ${BRANCH} from origin"
  install_git fetch origin "$BRANCH"
  install_git checkout "$BRANCH"
  install_git pull --ff-only origin "$BRANCH"
  msg_ok "Repository updated"
  sync_submodules
  refresh_image_pins

  cd "$compose_dir" || return 1
  # shellcheck disable=SC1091
  source "${INSTALL_DIR}/scripts/lib/container.sh"
  require_container
  # Reload env after pin refresh. Parse instead of sourcing so an unquoted
  # DUMP_ONCALENDAR cannot execute 03:15:00.
  load_env_file "${compose_dir}/.env.production"
  refresh_derived_urls
  load_env_file "${compose_dir}/.env.production"
  quote_runtime_dump_calendar
  load_env_file "${compose_dir}/.env.production"

  bring_up_backend

  msg_info "Building storefront image (Next.js — may take several minutes)"
  compose_build_storefront "$@"
  msg_ok "Built storefront image"
  compose up -d --remove-orphans
  if [[ ${EUID:-0} -eq 0 ]]; then
    install_systemd
  else
    rewrite_backups_env
    systemctl restart shop 2>/dev/null || true
  fi
  echo "${BRANCH}" >"${compose_dir}/.install-version"
  harden_install_perms
  apply_safe_host_hardening
  if [[ -x "${COMMON_DIR}/bin/dump-db" ]]; then
    INSTALL_DIR="$INSTALL_DIR" "${COMMON_DIR}/bin/dump-db" || msg_error "Dump after update failed — run heffshop --dump"
  fi
  report_post_update_followups
  msg_ok "Stack updated"
}

clone_repo() {
  msg_info "Cloning repository (${BRANCH})"
  if [[ -d "${INSTALL_DIR}/.git" ]]; then
    msg_ok "Using existing clone at ${INSTALL_DIR}"
  else
    if ! command -v git >/dev/null 2>&1; then
      $STD apt-get update
      $STD apt-get install -y git ca-certificates openssl curl python3
    fi
    $STD git clone --branch "$BRANCH" "$REPO" "$INSTALL_DIR"
    git -C "$INSTALL_DIR" config --local --add safe.directory "$INSTALL_DIR" 2>/dev/null || true
    msg_ok "Cloned repository"
  fi
  COMMON_DIR="${INSTALL_DIR}/install/common"
  PLATFORM_DIR="${INSTALL_DIR}/saleor-platform"
  STOREFRONT_DIR="${INSTALL_DIR}/saleor-storefront"
  SECRETS_DIR="${COMMON_DIR}/secrets"
}
