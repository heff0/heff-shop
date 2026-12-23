#!/usr/bin/env bash
# Copyright (c) 2026 heff0
# License: MIT
# Source: https://github.com/heff0/heff-shop
#
# Proxmox host — creates an unprivileged LXC via community-scripts Core.
# One line (Proxmox shell as root):
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/heff0/heff-shop/main/install/proxmox/ct/heffshop.sh)"

BRANCH="${BRANCH:-main}"
INSTALL_REF="${INSTALL_REF:-${BRANCH}}"
REPO_RAW="${REPO_RAW:-https://raw.githubusercontent.com/heff0/heff-shop/${INSTALL_REF}}"
export COMMUNITY_SCRIPTS_URL="${COMMUNITY_SCRIPTS_URL:-${REPO_RAW}/install/proxmox}"
export COMMUNITY_SCRIPTS_CORE_URL="${COMMUNITY_SCRIPTS_CORE_URL:-https://raw.githubusercontent.com/community-scripts/core/main}"
export BRANCH INSTALL_REF REPO_RAW

_cs_boot="${COMMUNITY_SCRIPTS_CORE_DIR:-}/core/build.func"
# shellcheck disable=SC1090
source "$_cs_boot" 2>/dev/null || source <(curl -fsSL -H 'Cache-Control: no-cache' "${COMMUNITY_SCRIPTS_CORE_URL}/core/build.func")

APP="heffshop"
var_tags="${var_tags:-saleor;shop;docker}"
var_cpu="${var_cpu:-4}"
var_ram="${var_ram:-8192}"
var_disk="${var_disk:-40}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_unprivileged="${var_unprivileged:-1}"
var_brg="${var_brg:-vmbr0}"

header_info "$APP"
variables
color
catch_errors

function update_script() {
  header_info
  check_container_storage
  check_container_resources

  if [[ ! -d /opt/heff-shop ]]; then
    msg_error "No ${APP} installation found under /opt/heff-shop"
    exit
  fi

  INSTALL_DIR=/opt/heff-shop
  BRANCH="${BRANCH:-main}"
  COMMON_DIR="${INSTALL_DIR}/install/common"
  export INSTALL_DIR BRANCH COMMON_DIR
  export PLATFORM_DIR="${INSTALL_DIR}/saleor-platform"
  export STOREFRONT_DIR="${INSTALL_DIR}/saleor-storefront"
  export SECRETS_DIR="${COMMON_DIR}/secrets"
  # shellcheck disable=SC1091
  source "${COMMON_DIR}/lib/defaults.sh"
  # shellcheck disable=SC1091
  source "${COMMON_DIR}/lib/envfile.sh"
  # shellcheck disable=SC1091
  source "${COMMON_DIR}/lib/deploy.sh"
  if [[ -f "${COMMON_DIR}/.env.production" ]]; then
    load_env_file "${COMMON_DIR}/.env.production"
  fi

  update_stack
  msg_ok "Updated ${APP}"
  exit
}

start
build_container
description

msg_ok "Completed successfully!\n"
echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
echo -e "${INFO}${YW}Storefront (LAN until public domain is named):${CL}"
echo -e "${GATEWAY}${BGN}http://${IP}:3000${CL}"
echo -e "${INFO}${YW}Dashboard stays on the LAN:${CL} http://${IP}:9000"
echo -e "${INFO}${YW}GraphQL for the storefront:${CL} SALEOR_GRAPHQL_URL (public host unnamed until set)"
echo -e "${INFO}${YW}Health for Uptime Kuma:${CL} http://${IP}:9080/healthz  and HTTP checks on :3000 :8000/health/ :9000"
echo -e "${INFO}${YW}Prometheus LAN scrapes:${CL} :9100 host  :8889 Saleor  :9187 database"
echo -e "${INFO}${YW}Install dir inside CT:${CL} /opt/heff-shop (user heffshop)"
echo -e "${INFO}${YW}This CT keeps the product database. Coolify staging uses its own DB.${CL}"
echo -e "${INFO}${YW}Caddy and Cloudflare stay on their existing hosts — not installed here.${CL}"
echo -e "${INFO}${YW}Update later:${CL} heffshop --update"
