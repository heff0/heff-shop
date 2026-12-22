# Uptime Kuma HTTP checks (Kuma stays off this LXC)

Use HTTP(s) checks. Do not configure a push heartbeat.

| Check | URL placeholder | Notes |
|-------|-----------------|-------|
| Storefront (LAN) | `http://LAN_STOREFRONT_HOST:3000/` | Direct CT check |
| Storefront (public) | `https://STOREFRONT_PUBLIC_DOMAIN/` | After Cloudflare + Caddy are hooked up |
| API | `http://LAN_API_HOST:8000/health/` | LAN only |
| Dashboard | `http://LAN_DASHBOARD_HOST:9000/` | LAN only |

LAN hostnames and the public storefront domain are still unnamed.
