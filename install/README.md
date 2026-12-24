# Install targets

Platform-specific one-line installers in the style of [community-scripts.org](https://community-scripts.org). Shared Docker stack, guided setup, and compose live under **`install/common/`**.

Production installs default to **`main`**.

## Layout

```
install/
├── registry.json
├── common/                 # compose, env, guided setup, deploy, dumps, metrics
├── proxmox/                # Proxmox VE (community-scripts build.func)
├── update.sh
└── postinstall.sh
```

## One-line install

Replace `...` with `https://raw.githubusercontent.com/heff0/heff-shop/main`

| Target | Command |
|--------|---------|
| Proxmox (new LXC or existing CT) | `bash -c "$(curl -fsSL .../install/proxmox/install.sh)"` |

Simple / Default Install accepts shop defaults, generates secrets, and does not prompt for values that already have a default. On a Proxmox host the community-scripts menu still offers Default Install vs Advanced Install. Advanced Install (or `ADVANCED=yes` in an existing CT) runs the longer guided prompts.

Default output hides migrate and storefront-build logs and prints progress. Full logs:

```bash
VERBOSE=yes bash -c "$(curl -fsSL .../install/proxmox/install.sh)"
heffshop --update --verbose
```

## Shared behavior

- This LXC keeps PostgreSQL (`heffshop-db`), media (`heffshop-media`), and unpublished Stripe DynamoDB (`heffshop-dynamodb`)
- Official Stripe app `2.16.9` runs in Compose on `:6020` and reaches DynamoDB at `http://dynamodb:8000`
- Coolify staging uses its **own** database — do not point staging at this CT
- Image tags follow the checked-out `saleor-platform` submodule
- Storefront is built from the `saleor-storefront` submodule
- Storefront GraphQL URL is `SALEOR_GRAPHQL_URL` (rebuild with `heffshop --rebuild-storefront`)
- LAN metrics: node `:9100`, Saleor `:8889`, Postgres `:9187`
- Uptime Kuma: HTTP checks on storefront, API `/health/`, dashboard
- Scheduled `pg_dump` plus Proxmox CT backups
- Day-2: `heffshop --update`

Caddy and Cloudflare are documented hookups only — they are not installed in this LXC. Public traffic is the storefront plus GraphQL.
