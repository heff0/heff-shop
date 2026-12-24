#!/usr/bin/env bash
# Write env, compose, systemd, and start the Docker stack.

if ! declare -F msg_ok >/dev/null 2>&1; then
  msg_ok() { echo "[OK] $*"; }
  msg_info() { echo "[..] $*"; }
  msg_error() { echo "[!!] $*" >&2; }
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
  local stripe_env="${COMMON_DIR}/stripe.env"
  if [[ -f "$stripe_env" ]]; then
    chmod 600 "$stripe_env"
    chown "${user}:${user}" "$stripe_env"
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

env_file_get() {
  local file=$1 key=$2
  [[ -f "$file" ]] || return 0
  grep -E "^${key}=" "$file" 2>/dev/null | head -1 | cut -d= -f2- || true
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
  DYNAMODB_IMAGE="${DYNAMODB_IMAGE:-amazon/dynamodb-local:3.3.2}"
  AWS_CLI_IMAGE="${AWS_CLI_IMAGE:-amazon/aws-cli:2.32.0}"
  export SALEOR_IMAGE DASHBOARD_IMAGE POSTGRES_IMAGE CACHE_IMAGE DYNAMODB_IMAGE AWS_CLI_IMAGE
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
  ensure_stripe_app_urls
}

regex_escape() {
  printf '%s' "$1" | sed 's/[][\\.^$*+?{}|()]/\\&/g'
}

ensure_stripe_app_urls() {
  local graphql_host
  if [[ -z "${STRIPE_APP_URL:-}" && -n "${STRIPE_PUBLIC_HOST:-}" ]]; then
    STRIPE_APP_URL="https://${STRIPE_PUBLIC_HOST}"
  fi
  STRIPE_APP_URL="${STRIPE_APP_URL:-https://stripe.heff.industries}"
  STRIPE_APP_URL="${STRIPE_APP_URL%/}"
  graphql_host="$(host_from_url "${SALEOR_GRAPHQL_URL:-https://shop.heff.industries/graphql/}")"
  if [[ -z "${STRIPE_ALLOWED_DOMAIN_PATTERN:-}" ]]; then
    STRIPE_ALLOWED_DOMAIN_PATTERN="$(regex_escape "$graphql_host")"
  fi
  DYNAMODB_IMAGE="${DYNAMODB_IMAGE:-amazon/dynamodb-local:3.3.2}"
  DYNAMODB_MAIN_TABLE_NAME="${DYNAMODB_MAIN_TABLE_NAME:-heffshop-stripe-main}"
  AWS_CLI_IMAGE="${AWS_CLI_IMAGE:-amazon/aws-cli:2.32.0}"
  AWS_REGION="${AWS_REGION:-localhost}"
  SALEOR_APPS_COMMIT="${SALEOR_APPS_COMMIT:-8ab03458d51e2dd445ebdbcdab192e7244d68582}"
  STRIPE_APP_VERSION="${STRIPE_APP_VERSION:-2.16.9}"
  STRIPE_PORT="${STRIPE_PORT:-6020}"
  export STRIPE_APP_URL STRIPE_ALLOWED_DOMAIN_PATTERN STRIPE_PORT
  export DYNAMODB_IMAGE DYNAMODB_MAIN_TABLE_NAME AWS_CLI_IMAGE AWS_REGION
  export SALEOR_APPS_COMMIT STRIPE_APP_VERSION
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
  upsert_env_var "$env_file" STRIPE_PORT "${STRIPE_PORT:-6020}"
  upsert_env_var "$env_file" STRIPE_APP_URL "$STRIPE_APP_URL"
  upsert_env_var "$env_file" STRIPE_ALLOWED_DOMAIN_PATTERN "$STRIPE_ALLOWED_DOMAIN_PATTERN"
  upsert_env_var "$env_file" DYNAMODB_IMAGE "$DYNAMODB_IMAGE"
  upsert_env_var "$env_file" DYNAMODB_MAIN_TABLE_NAME "$DYNAMODB_MAIN_TABLE_NAME"
  upsert_env_var "$env_file" AWS_CLI_IMAGE "$AWS_CLI_IMAGE"
  upsert_env_var "$env_file" AWS_REGION "$AWS_REGION"
  upsert_env_var "$env_file" SALEOR_APPS_COMMIT "$SALEOR_APPS_COMMIT"
  upsert_env_var "$env_file" STRIPE_APP_VERSION "$STRIPE_APP_VERSION"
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
STRIPE_PORT=${STRIPE_PORT:-6020}
STRIPE_APP_URL=${STRIPE_APP_URL}
STRIPE_ALLOWED_DOMAIN_PATTERN=${STRIPE_ALLOWED_DOMAIN_PATTERN}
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
DYNAMODB_IMAGE=${DYNAMODB_IMAGE}
DYNAMODB_MAIN_TABLE_NAME=${DYNAMODB_MAIN_TABLE_NAME}
AWS_CLI_IMAGE=${AWS_CLI_IMAGE}
AWS_REGION=${AWS_REGION}
SALEOR_APPS_COMMIT=${SALEOR_APPS_COMMIT}
STRIPE_APP_VERSION=${STRIPE_APP_VERSION}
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
  upsert_env_var "$env_file" DYNAMODB_IMAGE "${DYNAMODB_IMAGE:-amazon/dynamodb-local:3.3.2}"
  upsert_env_var "$env_file" AWS_CLI_IMAGE "${AWS_CLI_IMAGE:-amazon/aws-cli:2.32.0}"
  upsert_env_var "$env_file" DYNAMODB_MAIN_TABLE_NAME "${DYNAMODB_MAIN_TABLE_NAME:-heffshop-stripe-main}"
  upsert_env_var "$env_file" SALEOR_APPS_COMMIT "${SALEOR_APPS_COMMIT:-8ab03458d51e2dd445ebdbcdab192e7244d68582}"
  upsert_env_var "$env_file" STRIPE_APP_VERSION "${STRIPE_APP_VERSION:-2.16.9}"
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

stripe_env_get() {
  env_file_get "${COMMON_DIR}/stripe.env" "$1"
}

# Stripe SECRET_KEY is generated only when stripe.env does not exist. Updates never rotate it.
ensure_stripe_env() {
  local stripe_env="${COMMON_DIR}/stripe.env"
  local secret_key aws_id aws_secret new_secret_key

  ensure_stripe_app_urls
  mkdir -p "$COMMON_DIR"

  new_secret_key=""
  if [[ -f "$stripe_env" ]]; then
    secret_key="$(stripe_env_get SECRET_KEY)"
    new_secret_key="$(stripe_env_get NEW_SECRET_KEY)"
    aws_id="$(stripe_env_get AWS_ACCESS_KEY_ID)"
    aws_secret="$(stripe_env_get AWS_SECRET_ACCESS_KEY)"
    if [[ -z "$secret_key" ]]; then
      msg_error "stripe.env exists but SECRET_KEY is missing. Refusing to rotate it."
      return 1
    fi
    msg_ok "Reusing existing Stripe app SECRET_KEY"
  else
    secret_key="$(openssl rand -hex 32)"
    aws_id=""
    aws_secret=""
    msg_ok "Generated Stripe app SECRET_KEY"
  fi
  if [[ -z "$aws_id" ]]; then
    aws_id="$(random_alnum 20)"
  fi
  if [[ -z "$aws_secret" ]]; then
    aws_secret="$(random_alnum 40)"
  fi

  cat >"$stripe_env" <<EOF
# Generated on this host. Do not commit. Stripe SECRET_KEY is kept across updates.
APL=dynamodb
SECRET_KEY=${secret_key}
${new_secret_key:+NEW_SECRET_KEY=${new_secret_key}}
AWS_REGION=${AWS_REGION:-localhost}
AWS_ACCESS_KEY_ID=${aws_id}
AWS_SECRET_ACCESS_KEY=${aws_secret}
AWS_ENDPOINT_URL=http://dynamodb:8000
DYNAMODB_MAIN_TABLE_NAME=${DYNAMODB_MAIN_TABLE_NAME:-heffshop-stripe-main}
APP_API_BASE_URL=${STRIPE_APP_URL}
APP_IFRAME_BASE_URL=${STRIPE_APP_URL}
ALLOWED_DOMAIN_PATTERN=${STRIPE_ALLOWED_DOMAIN_PATTERN}
NODE_ENV=production
PORT=3000
EOF
  chmod 600 "$stripe_env"
}

wait_for_dynamodb() {
  local _attempt
  msg_info "Waiting for DynamoDB"
  for _attempt in $(seq 1 60); do
    if compose exec -T dynamodb curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8000 2>/dev/null | grep -qx 400; then
      msg_ok "DynamoDB is up"
      return 0
    fi
    sleep 2
  done
  msg_error "DynamoDB did not become ready"
  compose logs --tail 80 dynamodb || true
  return 1
}

ensure_dynamodb_table() {
  msg_info "Ensuring Stripe DynamoDB table exists"
  INSTALL_DIR="$INSTALL_DIR" "${COMMON_DIR}/bin/ensure-dynamodb-table"
  msg_ok "Stripe DynamoDB table ready"
}

fetch_stripe_app() {
  msg_info "Fetching pinned Stripe app ${STRIPE_APP_VERSION:-2.16.9}"
  INSTALL_DIR="$INSTALL_DIR" COMMON_DIR="$COMMON_DIR" "${COMMON_DIR}/bin/fetch-stripe-app"
  msg_ok "Stripe app source pinned"
}

# Restart, boot, and shutdown recovery: same volume, table, and SECRET_KEY.
restore_persistent_stack() {
  local compose_dir="${COMMON_DIR}"
  [[ -f "${compose_dir}/.env.production" ]] || return 1
  cd "$compose_dir" || return 1
  # shellcheck disable=SC1091
  source "${INSTALL_DIR}/scripts/lib/container.sh"
  require_container
  set -a
  # shellcheck disable=SC1091
  source "${compose_dir}/.env.production"
  set +a
  if [[ ! -f "${compose_dir}/stripe.env" ]]; then
    msg_error "Missing ${compose_dir}/stripe.env. Refusing to generate a new Stripe SECRET_KEY on restart."
    return 1
  fi
  ensure_stripe_env
  harden_install_perms
  compose --profile init run --rm --no-deps dynamodb-volume-init
  compose up -d db cache mailpit dynamodb
  wait_for_dynamodb
  ensure_dynamodb_table
  compose up -d --remove-orphans
}

compose_build_stripe() {
  fetch_stripe_app
  export DOCKER_BUILDKIT=1
  export COMPOSE_DOCKER_CLI_BUILD=1
  local interval="${BUILD_HEARTBEAT_SECS:-20}"
  local progress=quiet
  if verbose_enabled; then
    progress=plain
  else
    export BUILDKIT_PROGRESS=quiet
  fi
  local -a build_cmd=("$CONTAINER_BIN" compose)
  if [[ "$CONTAINER_BIN" == docker ]]; then
    build_cmd+=(--progress "$progress")
  fi
  build_cmd+=(-f docker-compose.yml --env-file .env.production build "$@" stripe)
  run_logged "building Stripe app" "$interval" -- "${build_cmd[@]}"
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
  "$CONTAINER_BIN" compose -f docker-compose.yml --env-file .env.production "$@"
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

compose_build_storefront() {
  export DOCKER_BUILDKIT=1
  export COMPOSE_DOCKER_CLI_BUILD=1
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
  build_cmd+=(-f docker-compose.yml --env-file .env.production build "$@" storefront)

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
  chmod +x "$cli" "${COMMON_DIR}/bin/compose-stack" "${COMMON_DIR}/bin/ensure-dynamodb-table" \
    "${COMMON_DIR}/bin/ensure-dynamodb-table-inner.sh" "${COMMON_DIR}/bin/fetch-stripe-app" \
    "${INSTALL_DIR}/install/update.sh" \
    "${INSTALL_DIR}/install/postinstall.sh" "${INSTALL_DIR}/install/common/saleor-entrypoint.sh" \
    "${INSTALL_DIR}/install/common/health/server.py" 2>/dev/null || true
  ln -sfn "$cli" /usr/local/bin/heffshop
  printf '%s\n' '#!/bin/sh' 'exec /usr/local/bin/heffshop --update "$@"' >/usr/local/bin/shop-update
  chmod +x /usr/local/bin/shop-update
  install_backups
}

install_backups() {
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
  mkdir -p "$dump_dir"
  chmod 700 "$dump_dir"
  if [[ ! -f "$backups" ]]; then
    cat >"$backups" <<EOF
# Dump destination is configurable. JJ has not named off-box storage yet.
DUMP_DIR=${dump_dir}
DUMP_KEEP_DAYS=${keep}
DUMP_ONCALENDAR=${calendar}
EOF
    chmod 600 "$backups"
  fi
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
    compose pull api worker dashboard db cache mailpit health postgres-exporter otel-collector node-exporter dynamodb
  msg_ok "Images pulled"
  msg_info "Preparing DynamoDB volume permissions"
  compose --profile init run --rm --no-deps dynamodb-volume-init
  msg_info "Starting database, cache, and DynamoDB"
  compose up -d db cache mailpit dynamodb
  wait_for_dynamodb
  ensure_dynamodb_table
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
  ensure_stripe_env
  harden_install_perms

  cd "$compose_dir" || return 1
  # shellcheck disable=SC1091
  source "${INSTALL_DIR}/scripts/lib/container.sh"
  require_container

  bring_up_backend

  msg_info "Building storefront image (Next.js — may take several minutes)"
  compose_build_storefront "$@"
  msg_ok "Built storefront image"

  msg_info "Building Stripe app 2.16.9 (may take several minutes)"
  compose_build_stripe "$@"
  msg_ok "Built Stripe app image"

  msg_info "Starting storefront and Stripe"
  compose up -d --remove-orphans
  msg_ok "Stack running — shop ${HTTP_BIND:-0.0.0.0}:${STOREFRONT_PORT}"

  install_systemd
  echo "${BRANCH}" >"${compose_dir}/.install-version"
  harden_install_perms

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
  set -a
  # shellcheck disable=SC1091
  source "${compose_dir}/.env.production"
  set +a
  refresh_derived_urls
  set -a
  # shellcheck disable=SC1091
  source "${compose_dir}/.env.production"
  set +a
  wait_for_api
  ensure_stripe_env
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
  # Reload env after pin refresh.
  set -a
  # shellcheck disable=SC1091
  source "${compose_dir}/.env.production"
  set +a
  refresh_derived_urls
  set -a
  # shellcheck disable=SC1091
  source "${compose_dir}/.env.production"
  set +a
  ensure_stripe_env
  harden_install_perms

  bring_up_backend

  msg_info "Building storefront image (Next.js — may take several minutes)"
  compose_build_storefront "$@"
  msg_ok "Built storefront image"
  msg_info "Building Stripe app 2.16.9 (may take several minutes)"
  compose_build_stripe "$@"
  msg_ok "Built Stripe app image"
  compose up -d --remove-orphans
  if [[ ${EUID:-0} -eq 0 ]]; then
    install_systemd
  else
    systemctl restart shop 2>/dev/null || true
  fi
  echo "${BRANCH}" >"${compose_dir}/.install-version"
  harden_install_perms
  msg_ok "Stack updated"
}

clone_repo() {
  msg_info "Cloning repository (${BRANCH})"
  if [[ -d "${INSTALL_DIR}/.git" ]]; then
    msg_ok "Using existing clone at ${INSTALL_DIR}"
  else
    if ! command -v git >/dev/null 2>&1; then
      $STD apt-get update
      $STD apt-get install -y git ca-certificates openssl curl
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
