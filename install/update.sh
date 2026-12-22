#!/usr/bin/env bash
# Curl entry → heffshop --update
#
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/heff0/heff-shop/main/install/update.sh)"
#
# Prefer on-host: heffshop --update
# Verbose migrate/build logs: heffshop --update --verbose  or  VERBOSE=yes

set -euo pipefail

BRANCH="${BRANCH:-main}"
INSTALL_DIR="${INSTALL_DIR:-/opt/heff-shop}"
REPO_RAW="${REPO_RAW:-https://raw.githubusercontent.com/heff0/heff-shop/${BRANCH}}"
CLI_LOCAL="${INSTALL_DIR}/install/common/bin/heffshop"

if [[ -x /usr/local/bin/heffshop ]]; then
  exec /usr/local/bin/heffshop --update "$@"
fi
if [[ -x "$CLI_LOCAL" ]]; then
  exec "$CLI_LOCAL" --update "$@"
fi

exec bash <(curl -fsSL "${REPO_RAW}/install/common/bin/heffshop") --update "$@"
