#!/usr/bin/env bash
# Guided whiptail/read prompts (all install targets).
#
# community-scripts msg_info leaves a spinner up until msg_ok. Stop it before
# every interactive prompt so the modal cannot clip over whiptail.
#
# Default / simple path matches community-scripts Default Install:
# MODE=default (or unset) accepts defaults, generates secrets, and asks nothing
# that already has a default. MODE=advanced (Advanced Install) or ADVANCED=yes
# keeps the longer guided prompts. UNATTENDED=yes always takes the simple path.

_before_prompt() {
  if declare -f stop_spinner >/dev/null 2>&1; then
    stop_spinner
  fi
}

_after_guided() {
  if declare -f stop_spinner >/dev/null 2>&1; then
    stop_spinner
  fi
  if [[ -t 1 ]]; then
    printf '\033[?1049l\033[?25h' 2>/dev/null || true
  fi
  stty sane 2>/dev/null || true
}

prompt_input() {
  _before_prompt
  local title=$1 prompt=$2 default=${3:-}
  if command -v whiptail >/dev/null 2>&1; then
    whiptail --backtitle "heff-shop install" --title "$title" --inputbox "$prompt" 12 72 "$default" 3>&1 1>&2 2>&3
  else
    local value
    read -rp "$prompt [$default]: " value
    printf '%s' "${value:-$default}"
  fi
}

prompt_password() {
  _before_prompt
  local title=$1 prompt=$2 default=${3:-}
  if command -v whiptail >/dev/null 2>&1; then
    whiptail --backtitle "heff-shop install" --title "$title" --passwordbox "$prompt" 12 72 "$default" 3>&1 1>&2 2>&3
  else
    local value
    read -rsp "$prompt: " value
    echo >&2
    printf '%s' "${value:-$default}"
  fi
}

ensure_admin_email() {
  if [[ -n "${ADMIN_EMAIL:-}" ]]; then
    return 0
  fi
  ADMIN_EMAIL="admin@$(random_alnum 8).local"
}

ensure_public_urls() {
  local ip
  ip="${LOCAL_IP:-}"
  [[ -z "$ip" ]] && ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
  [[ -z "$ip" ]] && ip="127.0.0.1"
  if [[ -z "${PUBLIC_STOREFRONT_URL:-}" && -n "${STOREFRONT_PUBLIC_DOMAIN:-}" ]]; then
    PUBLIC_STOREFRONT_URL="https://${STOREFRONT_PUBLIC_DOMAIN}"
  fi
  if [[ -z "${PUBLIC_STOREFRONT_URL:-}" ]]; then
    PUBLIC_STOREFRONT_URL="http://${LAN_STOREFRONT_HOST:-$ip}:${STOREFRONT_PORT:-3000}"
  fi
  if [[ -z "${PUBLIC_API_URL:-}" ]]; then
    PUBLIC_API_URL="http://${LAN_API_HOST:-$ip}:${API_PORT:-8000}/"
  fi
  if [[ -z "${PUBLIC_DASHBOARD_URL:-}" ]]; then
    PUBLIC_DASHBOARD_URL="http://${LAN_DASHBOARD_HOST:-$ip}:${DASHBOARD_PORT:-9000}/"
  fi
  PUBLIC_STOREFRONT_URL="${PUBLIC_STOREFRONT_URL%/}"
  [[ "${PUBLIC_API_URL}" == */ ]] || PUBLIC_API_URL="${PUBLIC_API_URL}/"
  [[ "${PUBLIC_DASHBOARD_URL}" == */ ]] || PUBLIC_DASHBOARD_URL="${PUBLIC_DASHBOARD_URL}/"
  if [[ -z "${SALEOR_GRAPHQL_URL:-}" && -n "${GRAPHQL_PUBLIC_HOST:-}" ]]; then
    SALEOR_GRAPHQL_URL="https://${GRAPHQL_PUBLIC_HOST}/graphql/"
  fi
  if [[ -z "${SALEOR_GRAPHQL_URL:-}" ]]; then
    SALEOR_GRAPHQL_URL="${PUBLIC_API_URL}graphql/"
  fi
  SALEOR_GRAPHQL_URL="${SALEOR_GRAPHQL_URL%/}"
  [[ "${SALEOR_GRAPHQL_URL}" == */graphql ]] || SALEOR_GRAPHQL_URL="${SALEOR_GRAPHQL_URL}/graphql"
  SALEOR_GRAPHQL_URL="${SALEOR_GRAPHQL_URL}/"
  export PUBLIC_STOREFRONT_URL PUBLIC_API_URL PUBLIC_DASHBOARD_URL SALEOR_GRAPHQL_URL
}

# True when the operator asked for the longer guided prompts.
advanced_shop_config() {
  case "${ADVANCED:-}" in
    yes | YES | true | TRUE | 1 | on | ON) return 0 ;;
  esac
  [[ "${MODE:-}" == "advanced" || "${METHOD:-}" == "advanced" ]]
}

apply_simple_defaults() {
  [[ -z "${POSTGRES_PASSWORD:-}" ]] && POSTGRES_PASSWORD="$(random_alnum 20)"
  [[ -z "${ADMIN_PASSWORD:-}" ]] && ADMIN_PASSWORD="$(random_alnum 20)"
  [[ -z "${SECRET_KEY:-}" ]] && SECRET_KEY="$(random_alnum 50)"
  ensure_admin_email
  if declare -f ensure_graphql_url >/dev/null 2>&1; then
    ensure_graphql_url
  else
    ensure_public_urls
  fi
  export POSTGRES_PASSWORD ADMIN_PASSWORD SECRET_KEY ADMIN_EMAIL
}

guided_config_simple() {
  local reason=${1:-"simple defaults"}
  msg_info "Using ${reason} — generated secrets, no extra prompts"
  apply_simple_defaults
  msg_ok "Defaults loaded (passwords stored in .env.production)"
  _after_guided
}

guided_config_advanced() {
  msg_info "Guided setup — repository"
  REPO="$(prompt_input "Repository" "Git clone URL:" "$REPO")"
  BRANCH="$(prompt_input "Branch" "Git branch to deploy:" "$BRANCH")"
  INSTALL_DIR="$(prompt_input "Install path" "Directory on this host:" "$INSTALL_DIR")"
  COMMON_DIR="${INSTALL_DIR}/install/common"
  REPO_RAW="https://raw.githubusercontent.com/heff0/heff-shop/${BRANCH}"
  COMMON_RAW="${REPO_RAW}/install/common"
  export COMMON_DIR REPO_RAW COMMON_RAW
  msg_ok "Repository settings saved"

  msg_info "Guided setup — site"
  msg_custom "ℹ️" "${YW:-}" "Caddy and Cloudflare stay on their existing hosts. Public shoppers use the storefront plus GraphQL. Dashboard and the rest of the API stay on the LAN."
  HTTP_BIND="$(prompt_input "HTTP bind" "LAN bind address (default 0.0.0.0 so Caddy/Kuma/Prometheus can reach the CT):" "${HTTP_BIND:-0.0.0.0}")"
  STOREFRONT_PORT="$(prompt_input "Storefront port" "Port published for the shop UI:" "$STOREFRONT_PORT")"
  API_PORT="$(prompt_input "API port" "LAN port for Saleor API and GraphQL:" "$API_PORT")"
  DASHBOARD_PORT="$(prompt_input "Dashboard port" "LAN port for Saleor Dashboard (not public):" "$DASHBOARD_PORT")"
  PUBLIC_STOREFRONT_URL="$(prompt_input "Storefront URL" "Public shop URL via Cloudflare (https://STOREFRONT_PUBLIC_DOMAIN; Enter = http://IP:port until named):" "$PUBLIC_STOREFRONT_URL")"
  PUBLIC_API_URL="$(prompt_input "API URL" "LAN Saleor API URL (http://LAN_API_HOST:port/; Enter = http://IP:port/):" "$PUBLIC_API_URL")"
  PUBLIC_DASHBOARD_URL="$(prompt_input "Dashboard URL" "LAN dashboard URL (http://LAN_DASHBOARD_HOST:port/; Enter = http://IP:port/):" "$PUBLIC_DASHBOARD_URL")"
  SALEOR_GRAPHQL_URL="$(prompt_input "Storefront GraphQL URL" "SALEOR_GRAPHQL_URL baked into the storefront (https://GRAPHQL_PUBLIC_HOST/graphql/; Enter = LAN GraphQL until the public host is named):" "${SALEOR_GRAPHQL_URL:-}")"
  DUMP_DIR="$(prompt_input "Dump directory" "Database dump directory (JJ has not named off-box storage):" "${DUMP_DIR:-/var/backups/heffshop}")"
  DEFAULT_CHANNEL_SLUG="$(prompt_input "Channel" "Default Saleor channel slug:" "$DEFAULT_CHANNEL_SLUG")"
  DEFAULT_FROM_EMAIL="$(prompt_input "From email" "Default From address for shop mail:" "$DEFAULT_FROM_EMAIL")"
  EMAIL_URL="$(prompt_input "SMTP URL" "EMAIL_URL (blank = Mailpit on this CT):" "${EMAIL_URL:-}")"
  msg_ok "Site settings saved"

  msg_info "Guided setup — database"
  msg_custom "ℹ️" "${YW:-}" "PostgreSQL stays on this LXC as the product database. Coolify staging uses its own database."
  local pg_default
  pg_default="$(random_alnum 20)"
  POSTGRES_PASSWORD="$(prompt_password "PostgreSQL" "PostgreSQL password (blank = generate):" "$pg_default")"
  [[ -z "$POSTGRES_PASSWORD" ]] && POSTGRES_PASSWORD="$pg_default"
  msg_ok "Database settings saved"

  msg_info "Guided setup — admin"
  msg_custom "ℹ️" "${YW:-}" "Saleor superuser is created on first migrate. Password is stored in .env.production."
  ADMIN_EMAIL="$(prompt_input "Admin email" "Dashboard superuser email (Enter to generate):" "${ADMIN_EMAIL:-}")"
  ensure_admin_email
  local admin_default
  admin_default="$(random_alnum 20)"
  ADMIN_PASSWORD="$(prompt_password "Admin password" "Dashboard superuser password (blank = generate):" "$admin_default")"
  [[ -z "$ADMIN_PASSWORD" ]] && ADMIN_PASSWORD="$admin_default"
  msg_ok "Admin settings saved"
  _after_guided
}

guided_config() {
  if [[ "${UNATTENDED:-}" == "yes" ]]; then
    guided_config_simple "unattended defaults (UNATTENDED=yes)"
    return 0
  fi

  if advanced_shop_config; then
    guided_config_advanced
    return 0
  fi

  guided_config_simple "simple defaults (Default Install)"
}
