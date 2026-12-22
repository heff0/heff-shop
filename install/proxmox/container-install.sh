#!/usr/bin/env bash
# Compatibility shim — Core fetches install/heffshop-install.sh.
BRANCH="${BRANCH:-main}"
REPO_RAW="${REPO_RAW:-https://raw.githubusercontent.com/heff0/heff-shop/${BRANCH}}"
# shellcheck disable=SC1090
source <(curl -fsSL "${REPO_RAW}/install/proxmox/install/heffshop-install.sh")
