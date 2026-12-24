#!/usr/bin/env bash

# Copyright (c) 2026 heff0
# License: MIT
# Source: https://github.com/heff0/heff-shop
#
# In-container install for Proxmox LXC (community-scripts Core lxc/install.func).

source /dev/stdin <<<"$FUNCTIONS_FILE_PATH"
color
verb_ip6
catch_errors
setting_up_container
network_check
update_os

BRANCH="${BRANCH:-main}"
if [[ -z "${REPO_RAW:-}" && -n "${COMMUNITY_SCRIPTS_URL:-}" ]]; then
  REPO_RAW="${COMMUNITY_SCRIPTS_URL%/install/proxmox}"
fi
REPO_RAW="${REPO_RAW:-https://raw.githubusercontent.com/heff0/heff-shop/${BRANCH}}"
export BRANCH REPO_RAW VERBOSE ADVANCED MODE
export COMMUNITY_SCRIPTS_CORE_URL="${COMMUNITY_SCRIPTS_CORE_URL:-https://raw.githubusercontent.com/community-scripts/core/main}"

_RAW_BUST="${RAW_BUST:-$(date +%s)}"

_load_raw() {
  local rel="$1"
  local url="${REPO_RAW}/${rel}?${_RAW_BUST}"
  local content
  content="$(curl -fsSL -H 'Cache-Control: no-cache' "$url")" || {
    msg_error "Failed to download ${url}"
    exit 1
  }
  [[ -n "$content" ]] || {
    msg_error "Empty download ${url}"
    exit 1
  }
  # shellcheck disable=SC1090
  source /dev/stdin <<<"$content"
}

_load_raw "install/common/lib/defaults.sh"
_load_raw "install/common/lib/guided-config.sh"
_load_raw "install/common/lib/deploy.sh"

if ! declare -f source_common_libs >/dev/null 2>&1; then
  msg_error "defaults.sh loaded but source_common_libs is missing"
  exit 1
fi
if ! declare -f guided_config >/dev/null 2>&1; then
  msg_error "guided-config.sh loaded but guided_config is missing"
  exit 1
fi
if ! declare -f deploy_stack >/dev/null 2>&1; then
  msg_error "deploy.sh loaded but deploy_stack is missing"
  exit 1
fi

msg_info "Installing Docker"
setup_docker
msg_ok "Installed Docker"

msg_info "Installing git"
$STD apt-get install -y git ca-certificates openssl curl
msg_ok "Installed git"

guided_config
clone_repo

COMMON_DIR="${INSTALL_DIR}/install/common"
export PLATFORM_DIR="${INSTALL_DIR}/saleor-platform"
export STOREFRONT_DIR="${INSTALL_DIR}/saleor-storefront"
export SECRETS_DIR="${COMMON_DIR}/secrets"
# shellcheck disable=SC1091
source "${COMMON_DIR}/lib/defaults.sh"
# shellcheck disable=SC1091
source "${COMMON_DIR}/lib/guided-config.sh"
# shellcheck disable=SC1091
source "${COMMON_DIR}/lib/deploy.sh"

deploy_stack

motd_ssh
customize
cleanup_lxc

msg_ok "Installation complete"
echo -e "${INFO}${YW}Storefront:${CL} ${PUBLIC_STOREFRONT_URL:-http://${LOCAL_IP:-127.0.0.1}:${STOREFRONT_PORT}}"
echo -e "${INFO}${YW}Dashboard (LAN only):${CL} ${PUBLIC_DASHBOARD_URL:-}"
echo -e "${INFO}${YW}Storefront GraphQL:${CL} ${SALEOR_GRAPHQL_URL:-see SALEOR_GRAPHQL_URL}"
echo -e "${INFO}${YW}Install dir:${CL} ${INSTALL_DIR} (owner ${SERVICE_USER:-heffshop})"
echo -e "${INFO}${YW}Secrets:${CL} ${COMMON_DIR}/.env.production + secrets/rsa.pem + stripe.env"
echo -e "${INFO}${YW}Stripe:${CL} ${STRIPE_APP_URL:-https://stripe.heff.industries} (DynamoDB unpublished)"
echo -e "${INFO}${YW}Update later:${CL} heffshop --update"
echo -e "${INFO}${YW}Health:${CL} http://${LOCAL_IP:-127.0.0.1}:${HEALTH_PORT:-9080}/healthz"
echo -e "${INFO}${YW}Dumps:${CL} ${DUMP_DIR:-/var/backups/heffshop} via heffshop-dump.timer"
echo -e "${INFO}${YW}Caddy and Cloudflare stay off this LXC. See docs/deployment.md${CL}"
