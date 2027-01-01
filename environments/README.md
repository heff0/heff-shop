# Staging and production environments (as code)

> **Status / production reference:** this is the env-as-code change on
> `hefftv/heff-shop` branch `heff/stripe-live-readiness` (PR #4,
> <https://github.com/heff0/heff-shop/pull/4>) and is **not merged yet**.
> Production host config, gates, cutover sequence, and High-8/High-9 checklists
> live in the private `hefftv/saleor-ship` repo
> (`docs/production-cutover-plan.md`, `hosts/heffshop-prod/`). Do not apply old
> scratch patches to production; pin reviewed commits/images instead.

Both environments are defined by checked-in profiles in this directory and
rendered into the runtime env files used by the Docker Compose stacks:

| | Staging | Production |
|---|---|---|
| Profile | `environments/staging/environment.env` | `environments/production/environment.env` |
| Stripe app profile | `environments/staging/stripe-app.env` | `environments/production/stripe-app.env` |
| Secrets example | `environments/staging/secrets.env.example` | `environments/production/secrets.env.example` |
| Storefront / GraphQL | `https://staging-shop.heff.industries` | `https://shop.heff.industries` |
| Dashboard | `https://staging-saleor.heff.industries/` | `https://saleor.heff.industries/` |
| Stripe app | `https://staging-stripe.heff.industries` | `https://stripe.heff.industries` |
| Default Saleor channel | `test` | `default-channel` |
| Mail | Mailpit by default (override in secrets) | Stalwart SMTPS required |
| Data | Existing CT `common` volumes (fresh for a new staging host) | Fresh production volumes |

Each environment is a complete stack on its own Docker host.

> **Existing-stack warning:** the profiles assume fresh hosts/volumes unless you
> deliberately reuse them. The existing CT stack uses Compose project `common`
> (`common_heffshop-db` / `common_heffshop-cache` / `common_heffshop-media`);
> the staging profile sets `COMPOSE_PROJECT_NAME=common` to match it, while the
> production profile uses `heffshop-production` for a fresh production host.
> Do not run the production profile over the existing CT unless you intend to
> create new empty volumes. The Stripe Compose stack hardcodes
> `heff-saleor-stripe` / `heff-dynamodb` names and `heff-dynamodb-data`; it is
> also intended for fresh hosts.

- **Main stack:** `install/common/docker-compose.yml` (Saleor API/worker,
  Postgres, Valkey, storefront, dashboard, mail, media, health/metrics, OTEL)
- **Stripe stack:** `deploy/stripe-app/docker-compose.yml` (DynamoDB Local +
  self-hosted Saleor Stripe app + one-shot DynamoDB table initializer)

Do not share the same PostgreSQL or DynamoDB volumes between staging and
production. Production starts with a fresh DynamoDB; migrations come after
initial deployment.
Production must also start with an empty APL file (`.saleor-app-auth.json`) and
no copied test connected-account records; re-onboard live Stripe accounts after
installing the app with live keys.

## 1. Secrets (never committed)

Copy the matching example to the host (outside the repo) and fill it in:

```bash
sudo install -d -m 700 /etc/heff-shop
sudo cp environments/production/secrets.env.example /etc/heff-shop/production.secrets
sudo chmod 600 /etc/heff-shop/production.secrets
```

Required values: `POSTGRES_PASSWORD`, `SECRET_KEY`, `ADMIN_EMAIL`,
`ADMIN_PASSWORD`, `STRIPE_APP_SECRET_KEY`; production also requires a real
`EMAIL_URL`/`USER_EMAIL_URL` (Stalwart SMTPS). Use unique secrets per
environment; generate hex keys with `openssl rand -hex 32`. Optional backup
values: `KUMA_PUSH_URL`, and either all three of
`SILO_WEBDAV_URL`/`SILO_USER`/`SILO_APP_PASSWORD` plus `SILO_INSECURE`
(default `0`) or none. Placeholder markers (`replace-with`, `replace-password`,
`change-me`) are rejected, including inside `EMAIL_URL`/`USER_EMAIL_URL`.

## 2. Render

```bash
git submodule update --init --recursive
scripts/render-environment.sh staging /etc/heff-shop/staging.secrets
# or
scripts/render-environment.sh production /etc/heff-shop/production.secrets
```

The renderer parses `KEY=VALUE` lines without executing them, rejects
placeholder values (`replace-with-...`), and chowns outputs to `heffshop` when
that account exists. It derives and writes, at mode `0600`:

- `install/common/.env.production` — all public URLs, CORS allowlists,
  `PUBLIC_DASHBOARD_URL`, `EXTRA_GRAPHQL_ORIGINS`, image tags from the
  `saleor-platform` submodule, and secrets for the main stack. Rendered env
  files are chowned to `heffshop` (mode `0600`) when that service user exists;
  production systemd units run as `User=heffshop` and must be able to read
  them (preflight checks this). `production.secrets` stays root-only `0600`.
- `deploy/stripe-app/.env.stripe` — Stripe app env, including an anchored
  `ALLOWED_DOMAIN_PATTERN` derived from `SALEOR_GRAPHQL_URL`, and the app's
  `SECRET_KEY` from `STRIPE_APP_SECRET_KEY`.

The old manual `.env.production` example remains available for reference;
the profiles above are the source of truth for staging and production.

## 3. Deploy the main Saleor stack

```bash
# On the target Docker host, from the repo root
mkdir -p install/common/secrets
chmod 700 install/common/secrets
if [[ ! -s install/common/secrets/rsa.pem ]]; then
  openssl genrsa -out install/common/secrets/rsa.pem 4096
  chmod 400 install/common/secrets/rsa.pem
fi

# Start only the main Saleor stack services. The base compose file still has
# legacy `stripe` and main-stack `dynamodb` services; production/staging use the
# separate deploy/stripe-app stack below, so do NOT start those legacy services
# unless you intentionally want them (avoid duplicate containers/volumes/port
# 6020).
docker compose -f install/common/docker-compose.yml \
  --env-file install/common/.env.production up -d --build \
  api worker dashboard storefront health postgres-exporter otel-collector \
  node-exporter db cache
# Add `mailpit` only for environments using Mailpit (e.g., staging).
# Production uses real Stalwart SMTPS and does not start mailpit.
```

The RSA key must be unique per environment and kept with backups. Ports:
storefront `3000`, GraphQL/API `8000`, dashboard `9000`, health `9080`,
metrics `9100`/`8889`/`9187`; the media volume is served on `8002` by the host
media service (see `hefftv/saleor-ship` `hosts/heffshop-prod/`). Expose only
through Caddy/Cloudflare; firewall direct origin access.

## 4. Deploy the Stripe app stack

The patched Stripe app source lives in a clean, pinned `hefftv/apps` checkout
built into an immutable image with `deploy/stripe-app/Dockerfile`. The running
stack does **not** bind-mount a source working tree; only the APL file is
mounted. Runtime secrets/config come from `deploy/stripe-app/.env.stripe`
(rendered by `render-environment.sh`).

Prepare an empty APL file outside the repo (mode `600`; must be 0 bytes before
fresh app registration):

```bash
sudo install -d -m 700 "${SALEOR_APPS_DATA_DIR:-/opt/saleor-apps-data/stripe}"
sudo touch "${SALEOR_APPS_DATA_DIR:-/opt/saleor-apps-data/stripe}/.saleor-app-auth.json"
sudo chmod 600 "${SALEOR_APPS_DATA_DIR:-/opt/saleor-apps-data/stripe}/.saleor-app-auth.json"
test ! -s "${SALEOR_APPS_DATA_DIR:-/opt/saleor-apps-data/stripe}/.saleor-app-auth.json"
```

Build and pin the image from a clean checkout at the reviewed commit (on
production use `hefftv/saleor-ship` `hosts/heffshop-prod/scripts/build-stripe-image.sh`,
which checks the commit/label and writes `/etc/heff-shop/stripe-app-image.env`):

```bash
# <apps-src> is a clean checkout of the pinned hefftv/apps commit
docker build --build-arg APP_COMMIT=<sha> \
  -f deploy/stripe-app/Dockerfile \
  -t hefftv/saleor-apps-stripe:<short-sha> \
  <apps-src>
```

Provide `STRIPE_APP_IMAGE` to Compose (environment variable or an env file), then
start DynamoDB, initialize the table, and start the app (use the same
`--env-file` so Compose interpolation sees `SALEOR_APPS_DATA_DIR`,
`STRIPE_APP_PORT`, and the bind address):

```bash
export STRIPE_APP_IMAGE=hefftv/saleor-apps-stripe:<short-sha>
docker compose -f deploy/stripe-app/docker-compose.yml \
  --env-file deploy/stripe-app/.env.stripe up -d --wait dynamodb
docker compose -f deploy/stripe-app/docker-compose.yml \
  --env-file deploy/stripe-app/.env.stripe run --rm stripe-init
docker compose -f deploy/stripe-app/docker-compose.yml \
  --env-file deploy/stripe-app/.env.stripe up -d stripe-app
```

The Stripe app listens on `${STRIPE_APP_PORT:-6020}` (published on
`STRIPE_APP_BIND`, default `0.0.0.0`; restrict to `127.0.0.1` only when Caddy
is on the same host, otherwise firewall the origin port). `/api/manifest`,
`/api/register`, and `/api/webhooks*` must be reachable from Saleor/Stripe;
the UI stays Access-gated.

Generate the Saleor app installation in the dashboard after DNS/TLS are live.
Stripe API keys (test for staging, live for production) are entered through the
Stripe app configuration UI and encrypted in DynamoDB; they are not part of
these env files. On a fresh production install, complete the
`hefftv/saleor-ship` `docs/production-cutover-plan.md` gates (fresh empty
DynamoDB/APL, High-9 live scopes/API version/webhook + v2 thin destination
distinct secrets, High-8 active live connected account per channel) before
enabling checkout.

## 5. Seed optional `hefftv` subscription products

`scripts/seed-hefftv-subscriptions.py` is idempotent and creates the three
`hefftv`-only digital subscription products (Twitch-equivalent pricing:
$4.99 / $9.99 / $24.99 monthly). They are published in `hefftv` but not visible
in listings, have no shipping/stock tracking, and carry metadata pointing at
Ko-fi payments. Run it after the Saleor stack is up and the admin account exists:

```bash
python3 scripts/seed-hefftv-subscriptions.py install/common/.env.production
```

It reads `SALEOR_GRAPHQL_URL`, `ADMIN_EMAIL`, and `ADMIN_PASSWORD` from the
rendered env file. Skip this step if staging/production should not seed the
subscription catalog yet. Seed only after the `hefftv` channel exists and the
owner approves production catalog seeding.

## 6. Infrastructure hooks (outside this repo)

Infrastructure Agent / cloud DNS must create or update:

- DNS: `staging-shop`, `staging-saleor`, `staging-stripe` (staging) and
  `shop`, `saleor`, `stripe` (production) as defined in the profiles.
- Caddy/Cloudflare tunnel routes and Access policies for the hosts and public
  callback paths (`/graphql/`, `/media/`, `/thumbnail/`, `/.well-known/*`,
  `/api/manifest`, `/api/register`, `/api/webhooks*`).
- Firewall rules for origin ports `3000`, `8000`, `9000`, `9080`, `6020` and
  the metrics ports; only the proxy/private network should reach them.
- Monitoring/backup destinations; `backups.env`/`offbox.env` are rendered from
  the profile + secrets. Wire the generated `KUMA_PUSH_URL` to a Kuma Push
  monitor and configure an external/off-site copy if host-loss coverage is
  required.

## Checks

After rendering, verify no secret placeholders remain and that
`ALLOWED_GRAPHQL_ORIGINS` includes the public dashboard origin plus every
storefront/app origin. For Stripe, verify `ALLOWED_DOMAIN_PATTERN` matches the
Saleor GraphQL URL exactly and that `/api/manifest` returns HTTP 200 through
the public hostname.
