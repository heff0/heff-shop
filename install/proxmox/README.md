# Proxmox install

[community-scripts](https://community-scripts.org/docs) Core layout for Proxmox VE — `ct/` creates the LXC, `install/` runs inside it. Shared stack lives in [`../common/`](../common/).

This CT is the stable local workspace and the retaining source of the **product database**. Coolify staging uses its own database.

## One-line install (recommended)

**Proxmox host** (creates Debian 13 LXC, 4 CPU, 8 GB RAM, 40 GB disk):

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/heff0/heff-shop/main/install/proxmox/install.sh)"
```

This uses [community-scripts Core](https://github.com/community-scripts/core) (`core/build.func`). Unprivileged Docker needs nesting + keyctl; Core enables those on the CT.

**Simple / Default Install** (the one-liner default): pick Default Install on the community-scripts menu. The CT is created with script defaults. Inside the CT the shop accepts defaults, generates `POSTGRES_PASSWORD`, `ADMIN_PASSWORD`, `SECRET_KEY`, and a bootstrap admin email, and does not ask for ports, URLs, dump path, or SMTP. Those can be changed later in `install/common/.env.production`.

**Advanced Install**: pick Advanced Install on the same menu, or inside an existing CT:

```bash
ADVANCED=yes MODE=existing bash -c "$(curl -fsSL https://raw.githubusercontent.com/heff0/heff-shop/main/install/proxmox/install.sh)"
```

That keeps the longer guided prompts (repository, bind, ports, URLs, dump directory, channel, mail, database password, admin).

Default install and `heffshop --update` hide migrate and storefront-build logs and show a progress heartbeat. Full line-by-line output:

- Install: `VERBOSE=yes` before the one-liner, or enable verbose in Advanced Install / `var_verbose=yes`
- Update: `heffshop --update --verbose` or `VERBOSE=yes heffshop --update`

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

Caddy, Cloudflare Tunnel, Homarr, Uptime Kuma, Prometheus, and Grafana stay on their existing hosts. Public traffic is the storefront, GraphQL, and the Stripe app host. DynamoDB stays unpublished on the Compose network. The storefront GraphQL URL is `SALEOR_GRAPHQL_URL`. Hookups: [docs/deployment.md](../../docs/deployment.md).
