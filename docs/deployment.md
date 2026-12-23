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

`heffshop --update` uses the same quiet progress for migrations and the storefront rebuild. Full logs: `heffshop --update --verbose` or `VERBOSE=yes heffshop --update`.

CI on `main` bumps Saleor submodule pointers from upstream. After that lands, run `heffshop --update` (or enable `heffshop --autoupdate enable`) so the CT checks out the new pins, refreshes image tags from `saleor-platform`, migrates, and rebuilds the storefront. Submodule **contents** are not edited in this repo.

## What stays off this LXC

| Piece | Where it lives | Hookup |
|-------|----------------|--------|
| Caddy | Existing Caddy host | Reverse-proxy the **storefront** to `LXC_LAN_HOST:3000` and **GraphQL** (plus `/media/` and `/thumbnail/`) to `LXC_LAN_HOST:8000`. Example: [`install/common/caddy.storefront.example`](../install/common/caddy.storefront.example) |
| Cloudflare tunnel | Existing tunnel host | Point the tunnel at Caddy for the public storefront and GraphQL hosts. Do not install `cloudflared` here |
| Homarr | Existing dashboard | Add a tile for the public storefront URL (and optional LAN dashboard URL) |
| Uptime Kuma | Existing monitor | HTTP checks — [`install/common/uptime-kuma.example.md`](../install/common/uptime-kuma.example.md). No push heartbeat |
| Prometheus / Grafana | Existing metrics stack | Scrape LAN placeholders in [`install/common/prometheus/scrape.example.yml`](../install/common/prometheus/scrape.example.yml) |
| Coolify | Staging | Own database. Do not use this LXC Postgres |

## Public vs LAN

- **Public:** storefront and Saleor GraphQL, through Cloudflare → existing Caddy → this LXC
- **LAN:** dashboard `:9000`, API routes other than GraphQL/media, health `:9080`, metrics `:9100` / `:8889` / `:9187`

Public storefront domain, public GraphQL host, and LAN hostnames are still unnamed. Until they are set, install defaults to `http://<ct-ip>:<port>`.

## GraphQL URL (`SALEOR_GRAPHQL_URL`)

`SALEOR_GRAPHQL_URL` in `install/common/.env.production` is the **only** setting that controls which GraphQL URL the storefront uses. Install copies it into `NEXT_PUBLIC_SALEOR_API_URL`. The dashboard keeps using the LAN API URL.

Default, once the public host is named:

```bash
SALEOR_GRAPHQL_URL=https://GRAPHQL_PUBLIC_HOST/graphql/
```

Public browsers then talk to GraphQL through the existing Caddy and Cloudflare hosts. Caddy and `cloudflared` are not installed in this LXC.

Switch later by editing `SALEOR_GRAPHQL_URL` and rebuilding the storefront. No other code change is required:

```bash
# in install/common/.env.production
SALEOR_GRAPHQL_URL=https://GRAPHQL_PUBLIC_HOST/graphql/   # public GraphQL (default)
# SALEOR_GRAPHQL_URL=http://LAN_API_HOST:8000/graphql/    # LAN-only GraphQL
# SALEOR_GRAPHQL_URL=https://OTHER_HOST/graphql/          # different public host
heffshop --rebuild-storefront
```

The storefront image bakes `NEXT_PUBLIC_*` at build time, so a GraphQL URL change needs that rebuild. `heffshop --update` also rebuilds.

Storefront image hosts are restricted at deploy time to `MEDIA_IMAGE_HOST` (default `shop.heff.industries`). `images.dangerouslyAllowLocalIP` stays false. If that media host resolves to a public address, Compose pins the fetch path with `extra_hosts`. Otherwise the storefront serves product images without the Next optimizer.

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

1. **Database dumps** on this CT: `heffshop-dump.timer` runs `install/common/bin/dump-db` (default `03:15` UTC). Files land in `DUMP_DIR` (default `/var/backups/heffshop`). Change `DUMP_DIR`, `DUMP_KEEP_DAYS`, and `DUMP_ONCALENDAR` in `install/common/backups.env` when storage is named. Keep `DUMP_ONCALENDAR` quoted, for example `"*-*-* 03:15:00"`. Dump and update parse env files instead of sourcing them. That file wins over `.env.production`. After a schedule change, re-run `heffshop --update` as root so the timer is rewritten. Manual: `heffshop --dump`.
2. **Proxmox CT backups** (`vzdump` / backup job) for the whole LXC, including dump files if they stay on the CT disk.

Keep `secrets/rsa.pem` and `.env.production` with those backups. Postgres is not published off the Compose network.
