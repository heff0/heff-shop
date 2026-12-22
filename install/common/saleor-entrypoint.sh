#!/bin/sh
# Load the persisted RSA key into the environment, then run the image command.
# Saleor reads RSA_PRIVATE_KEY (PEM). Compose env files cannot carry multiline PEMs.
set -eu
if [ -r /run/secrets/rsa.pem ]; then
  RSA_PRIVATE_KEY="$(cat /run/secrets/rsa.pem)"
  export RSA_PRIVATE_KEY
fi
exec "$@"
