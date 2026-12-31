# Deploy and update heff-shop

This LXC is the stable local workspace and the retaining source of the product database.

## Install

On the Proxmox host:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/heff0/heff-shop/main/install/proxmox/install.sh)"
```

Simple / Default Install is the one-liner default. It accepts documented defaults, generates secrets, and does not prompt for settings that already have a default. On the Proxmox host, choose **Default Install** or **Advanced Install** in the community-scripts menu. Advanced Install, or `ADVANCED=yes` in an existing CT, runs the longer guided prompts.

Default install hides database migrations and the storefront image build and shows progress. Full line-by-line logs:

```bash
VERBOSE=yes bash -c "$(curl -fsSL https://raw.githubusercontent.com/heff0/heff-shop/main/install/proxmox/install.sh)"
```

## Update

```bash
heffshop --update
```

`heffshop --update` uses the same quiet progress for migrations, the storefront rebuild, and the Stripe app rebuild. Full logs: `heffshop --update --verbose` or `VERBOSE=yes heffshop --update`.

CI on `main` bumps Saleor submodule pointers from upstream. After that lands, run `heffshop --update` (or enable `heffshop --autoupdate enable`) so the CT checks out the new pins, refreshes image tags from `saleor-platform`, migrates, rebuilds the storefront and Stripe app, starts unpublished DynamoDB, and creates the Stripe table if it is missing. Submodule **contents** are not edited in this repo. Updates keep `heffshop-dynamodb` and do not rotate the Stripe `SECRET_KEY`.

## What stays off this LXC

| Piece | Where it lives | Hookup |
|-------|----------------|--------|
| Caddy | Existing Caddy host | Reverse-proxy the **storefront** to `LXC_LAN_HOST:3000`, **GraphQL** (plus `/media/` and `/thumbnail/`) to `LXC_LAN_HOST:8000`, and the **Stripe app** to `LXC_LAN_HOST:6020`. Do not proxy DynamoDB. Example: [`install/common/caddy.storefront.example`](../install/common/caddy.storefront.example) |
| Cloudflare tunnel | Existing tunnel host | Point the tunnel at Caddy for the public storefront and GraphQL hosts. Do not install `cloudflared` here |
| Homarr | Existing dashboard | Add a tile for the public storefront URL (and optional LAN dashboard URL) |
| Uptime Kuma | Existing monitor | HTTP checks — [`install/common/uptime-kuma.example.md`](../install/common/uptime-kuma.example.md). No push heartbeat |
| Prometheus / Grafana | Existing metrics stack | Scrape LAN placeholders in [`install/common/prometheus/scrape.example.yml`](../install/common/prometheus/scrape.example.yml) |
| Coolify | Staging | Own database. Do not use this LXC Postgres |

## Public vs LAN

- **Public:** storefront, Saleor GraphQL, and the Stripe app host, through Cloudflare → existing Caddy → this LXC
- **LAN:** dashboard, API routes other than GraphQL/media, health `:9080`, metrics `:9100` / `:8889` / `:9187`
- **Unpublished:** Postgres, Valkey, and DynamoDB. Stripe reaches DynamoDB at `http://dynamodb:8000` on the Compose network.

Named hosts:

- GraphQL: `https://shop.heff.industries/graphql/`
- Dashboard: `https://saleor.heff.industries`
- Stripe app: `https://stripe.heff.industries`

## Stripe app and DynamoDB

The official Saleor Stripe app `2.16.9` runs in Compose as `heffshop-stripe` and is published on `:6020` for Caddy. The source is fetched by `install/common/bin/fetch-stripe-app` at pinned `saleor/apps` commit `8ab03458d51e2dd445ebdbcdab192e7244d68582`. That commit is tag `saleor-app-payment-stripe@2.16.9`. A host fetch is used instead of a `saleor/apps` submodule because that repo is a large multi-app monorepo and this deploy only builds Stripe. Saleor platform and storefront submodule pointers stay unchanged.

DynamoDB Local runs as `heffshop-dynamodb` with named volume `heffshop-dynamodb`, `-sharedDb`, and `-dbPath /home/dynamodblocal/data`. The image default in-memory mode is not used. DynamoDB has no host port.

`APL=dynamodb` and `AWS_ENDPOINT_URL=http://dynamodb:8000`. Install, `heffshop --update`, `heffshop --restart`, and systemd start bring DynamoDB and Stripe back on the same volume, table, and `SECRET_KEY`. They create table `heffshop-stripe-main` (`PK`/`SK`) if it is missing. Updates, `compose down`, and restarts never drop that table or volume.

Secrets:

- Saleor secrets stay in `install/common/.env.production` (`600`)
- Stripe `SECRET_KEY` and dummy DynamoDB Local AWS keys stay in `install/common/stripe.env` (`600`)
- `SECRET_KEY` is generated only on first install, when `stripe.env` does not exist. Updates, restarts, and shutdown recovery reuse it. Dummy AWS keys stay local to this CT.

`pg_dump` does not include DynamoDB. Keep Proxmox CT backups of this LXC so the Docker volume is retained.

After this change is merged, on the shop CT:

1. Stop any old extra Stripe container that still binds `:6020`.
2. If existing Stripe channel configs must stay decryptable, keep the live Stripe `SECRET_KEY`. The currently installed `heffshop --update` is loaded before the pull, so the first update may stop when Compose first sees Stripe. If that happens, write `install/common/stripe.env` with the live `SECRET_KEY` (mode `600`) before running `heffshop --update` again. If `stripe.env` has no `SECRET_KEY`, the new scripts generate one and old encrypted rows cannot be read.
3. Run `heffshop --update` until it finishes. The new scripts start unpublished DynamoDB, keep `heffshop-dynamodb`, create the table if missing, and build Stripe `2.16.9`.
4. Confirm the CT has no DynamoDB host listener. Reinstall the app from `https://stripe.heff.industries/api/manifest` against `https://shop.heff.industries/graphql/` if APL data is empty.

## GraphQL URL (`SALEOR_GRAPHQL_URL`)

`SALEOR_GRAPHQL_URL` in `install/common/.env.production` is the **only** setting that controls which GraphQL URL the storefront uses. Install copies it into `NEXT_PUBLIC_SALEOR_API_URL`. The dashboard keeps using the LAN API URL.

Default, once the public host is named:

```bash
SALEOR_GRAPHQL_URL=https://GRAPHQL_PUBLIC_HOST/graphql/
```

Public browsers then talk to GraphQL through the existing Caddy and Cloudflare hosts. Caddy and `cloudflared` are not installed in this LXC.

### Public dashboard and CORS

If the Saleor dashboard is published through Caddy/Cloudflare (for example `https://saleor.heff.industries/`), set `PUBLIC_DASHBOARD_URL` explicitly in `install/common/.env.production`. `heffshop --update` derives `ALLOWED_GRAPHQL_ORIGINS` from the public storefront, dashboard, and API URLs. Any extra public storefront or app origins (for example `https://shop.heff.tv`, `https://stageastuff.com`, `https://stripe.heff.industries`) must be listed in `EXTRA_GRAPHQL_ORIGINS` so browser calls to GraphQL are not blocked by CORS. If editing the env file manually, keep `ALLOWED_GRAPHQL_ORIGINS` and `EXTRA_GRAPHQL_ORIGINS` in sync and recreate `heffshop-api` and `heffshop-worker`.

Switch later by editing `SALEOR_GRAPHQL_URL` and rebuilding the storefront. No other code change is required:

```bash
# in install/common/.env.production
SALEOR_GRAPHQL_URL=https://GRAPHQL_PUBLIC_HOST/graphql/   # public GraphQL (default)
# SALEOR_GRAPHQL_URL=http://LAN_API_HOST:8000/graphql/    # LAN-only GraphQL
# SALEOR_GRAPHQL_URL=https://OTHER_HOST/graphql/          # different public host
heffshop --rebuild-storefront
```

The storefront image bakes `NEXT_PUBLIC_*` at build time, so a GraphQL URL change needs that rebuild. `heffshop --update` also rebuilds.

Caddy on the GraphQL host should allow `/graphql/`, and also `/media/` and `/thumbnail/` because Saleor puts those URLs in GraphQL responses. Other API paths and the dashboard stay off the public host.

Until `GRAPHQL_PUBLIC_HOST` is named, install sets `SALEOR_GRAPHQL_URL` to the LAN GraphQL URL so the storefront can build. After the public host is live, set `SALEOR_GRAPHQL_URL` to the public URL and run `heffshop --rebuild-storefront`. The storefront build fetches the schema from `SALEOR_GRAPHQL_URL`, so that URL must be reachable from the CT during the rebuild.

## Metrics (LAN)

| Job | Port | What |
|-----|------|------|
| Host | 9100 | `node_exporter` for this CT |
| Saleor app | 8889 | OTEL collector Prometheus exporter (API + worker OTLP) |
| Database | 9187 | `postgres_exporter` |

## Health (Uptime Kuma)

HTTP checks:

- Storefront `GET /` on `:3000` (and the public URL once named)
- API `GET /health/` on `:8000`
- Dashboard `GET /` on `:9000`

Optional aggregate: `GET /healthz` on `:9080`.

## Backups

1. **Database dumps** on this CT: `heffshop-dump.timer` runs `install/common/bin/dump-db` (default `03:15` UTC). Files land in `DUMP_DIR` (default `/var/backups/heffshop`). Change `DUMP_DIR`, `DUMP_KEEP_DAYS`, and `DUMP_ONCALENDAR` in `install/common/backups.env` when storage is named. That file wins over `.env.production`. After a schedule change, re-run `heffshop --update` as root so the timer is rewritten. Manual: `heffshop --dump`.
2. **Proxmox CT backups** (`vzdump` / backup job) for the whole LXC, including dump files if they stay on the CT disk.

Keep `secrets/rsa.pem`, `.env.production`, and `stripe.env` with those backups. Postgres and DynamoDB are not published off the Compose network.
