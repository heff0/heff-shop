# Proxmox install

[community-scripts](https://community-scripts.org/docs) Core layout for Proxmox VE — `ct/` creates the LXC, `install/` runs inside it. Shared stack lives in [`../common/`](../common/).

This CT is the stable local workspace and the retaining source of the **product database**. Coolify staging uses its own database.

## One-line install (recommended)

**Proxmox host** (creates Debian 13 LXC, 4 CPU, 8 GB RAM, 40 GB disk):

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/heff0/heff-shop/main/install/proxmox/install.sh)"
```

This uses [community-scripts Core](https://github.com/community-scripts/core) (`core/build.func`). Unprivileged Docker needs nesting + keyctl; Core enables those on the CT.

## Existing LXC/VM

```bash
MODE=existing bash -c "$(curl -fsSL https://raw.githubusercontent.com/heff0/heff-shop/main/install/proxmox/install.sh)"
```

## Updates

Re-run the CT script on the Proxmox host and choose update, or inside the container:

```bash
heffshop --update
```

Default install: `/opt/heff-shop` owned by `heffshop` (uid 10001). Secrets in `install/common/.env.production` (0600) and `install/common/secrets/rsa.pem` (0400).

Caddy, Cloudflare Tunnel, Homarr, Uptime Kuma, Prometheus, and Grafana stay on their existing hosts. Public traffic is the storefront and GraphQL. The storefront GraphQL URL is `SALEOR_GRAPHQL_URL`. Hookups: [docs/deployment.md](../../docs/deployment.md).
