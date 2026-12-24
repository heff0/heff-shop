# heff-shop

Saleor powered storefront. Contains saleor/storefront + Saleor/core. Serves multi-channel.

This Proxmox LXC is the stable local workspace and the retaining source of the product database. Saleor platform and storefront stay git submodules.

## Install

On a **Proxmox host** (creates an LXC) or inside an existing CT as root:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/heff0/heff-shop/main/install/proxmox/install.sh)"
```

That one-liner uses **simple / Default Install**: community-scripts CT defaults, generated secrets, and no extra shop prompts. Choose **Advanced Install** on the Proxmox menu (or `ADVANCED=yes` inside an existing CT) for the longer guided prompts.

Default install hides database-migration and storefront-build logs and shows progress instead. Full line-by-line output: `VERBOSE=yes` on the one-liner, verbose mode in Advanced Install, or `heffshop --update --verbose`.

Then open the storefront on the CT LAN address (`:3000`). Dashboard (`:9000`) stays on the LAN. Public shoppers use GraphQL through the existing Caddy and Cloudflare hosts. The GraphQL URL is `SALEOR_GRAPHQL_URL`.

## Update

Inside the CT:

```bash
heffshop --update
```

That pulls this repo, checks out the recorded submodule commits, refreshes image tags from `saleor-platform`, migrates the database, rebuilds the storefront and Stripe app, and keeps volumes including unpublished DynamoDB (`heffshop-dynamodb`).

A scheduled GitHub Action on `main` fast-forwards the submodule pointers from `saleor/saleor-platform` and `heff0/saleor-storefront`. After that commit lands, update the CT.

## Hookups (not installed in this LXC)

- **Caddy** on the existing Caddy host proxies the storefront, GraphQL, and Stripe app to this CT. DynamoDB is not proxied.
- **Cloudflare tunnel** on the existing tunnel host publishes the storefront, GraphQL, and Stripe app.
- **`SALEOR_GRAPHQL_URL`** is the storefront GraphQL setting. Change it and run `heffshop --rebuild-storefront`.
- **Uptime Kuma** HTTP-checks storefront, API `/health/`, and dashboard.
- **Prometheus** scrapes CT host, Saleor app, and database metrics on the LAN.
- **Homarr** links the public storefront (and optional LAN dashboard).
- **Coolify staging** uses its own database.

Details, dump schedule, and placeholders: [docs/deployment.md](docs/deployment.md) · [install/proxmox/README.md](install/proxmox/README.md).
