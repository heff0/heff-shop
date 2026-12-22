# Deploy and update heff-shop

This LXC is the stable local workspace and the retaining source of the product database.

## Install

On the Proxmox host:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/heff0/heff-shop/main/install/proxmox/install.sh)"
```

## Update

```bash
heffshop --update
```

CI on `main` bumps Saleor submodule pointers from upstream. After that lands, run `heffshop --update` (or enable `heffshop --autoupdate enable`) so the CT checks out the new pins, refreshes image tags from `saleor-platform`, migrates, and rebuilds the storefront. Submodule **contents** are not edited in this repo.

## What stays off this LXC

| Piece | Where it lives | Hookup |
|-------|----------------|--------|
| Caddy | Existing Caddy host | Reverse-proxy **storefront only** to `LXC_LAN_HOST:3000`. Example: [`install/common/caddy.storefront.example`](../install/common/caddy.storefront.example) |
| Cloudflare tunnel | Existing tunnel host | Point the tunnel at Caddy for `https://STOREFRONT_PUBLIC_DOMAIN`. Do not install `cloudflared` here |
| Homarr | Existing dashboard | Add a tile for the public storefront URL (and optional LAN dashboard URL) |
| Uptime Kuma | Existing monitor | HTTP checks — [`install/common/uptime-kuma.example.md`](../install/common/uptime-kuma.example.md). No push heartbeat |
| Prometheus / Grafana | Existing metrics stack | Scrape LAN placeholders in [`install/common/prometheus/scrape.example.yml`](../install/common/prometheus/scrape.example.yml) |
| Coolify | Staging | Own database. Do not use this LXC Postgres |

## Public vs LAN

- **Public:** storefront only, through Cloudflare → Caddy → this LXC `:3000`
- **LAN:** API `:8000`, dashboard `:9000`, health `:9080`, metrics `:9100` / `:8889` / `:9187`

Public storefront domain and LAN hostnames are still unnamed. Until they are set, install defaults to `http://<ct-ip>:<port>`.

The storefront bakes `NEXT_PUBLIC_SALEOR_API_URL` from the LAN API URL. Public browsers can load the shop UI only if they can also reach GraphQL. That reachability path is not decided here.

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

Keep `secrets/rsa.pem` and `.env.production` with those backups. Postgres is not published off the Compose network.
