#!/usr/bin/env python3
"""Local health and metrics for Uptime Kuma and Prometheus.

Does not modify Saleor or the storefront. Probes stay on the Compose network.
"""
from __future__ import annotations

import json
import os
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

API_HEALTH_URL = os.environ.get("API_HEALTH_URL", "http://api:8000/health/")
API_GRAPHQL_URL = os.environ.get("API_GRAPHQL_URL", "http://api:8000/graphql/")
STOREFRONT_URL = os.environ.get("STOREFRONT_HEALTH_URL", "http://storefront:3000/")
DASHBOARD_URL = os.environ.get("DASHBOARD_HEALTH_URL", "http://dashboard:80/")
TIMEOUT = float(os.environ.get("HEALTH_TIMEOUT_SECS", "3"))
PORT = int(os.environ.get("HEALTH_LISTEN_PORT", "9080"))


def probe(url: str, data: bytes | None = None, headers: dict[str, str] | None = None) -> tuple[bool, str]:
    req = urllib.request.Request(url, data=data, headers=headers or {}, method="POST" if data else "GET")
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT) as resp:
            code = getattr(resp, "status", 200)
            return 200 <= int(code) < 400, str(code)
    except urllib.error.HTTPError as exc:
        return False, str(exc.code)
    except Exception as exc:  # noqa: BLE001 — health endpoint must not crash
        return False, exc.__class__.__name__


def graphql_ok() -> tuple[bool, str]:
    payload = json.dumps({"query": "{ shop { name } }"}).encode()
    return probe(API_GRAPHQL_URL, data=payload, headers={"Content-Type": "application/json"})


def snapshot() -> dict[str, dict[str, str | bool]]:
    checks = {
        "api_health": probe(API_HEALTH_URL),
        "api_graphql": graphql_ok(),
        "storefront": probe(STOREFRONT_URL),
        "dashboard": probe(DASHBOARD_URL),
    }
    return {name: {"ok": ok, "detail": detail} for name, (ok, detail) in checks.items()}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt: str, *args) -> None:  # noqa: A003
        return

    def _send(self, code: int, body: bytes, content_type: str) -> None:
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:  # noqa: N802
        path = self.path.split("?", 1)[0]
        if path in ("/healthz", "/readyz", "/health"):
            data = snapshot()
            ok = all(item["ok"] for item in data.values())
            body = json.dumps({"ok": ok, "checks": data}, separators=(",", ":")).encode()
            self._send(200 if ok else 503, body, "application/json")
            return
        if path == "/metrics":
            data = snapshot()
            lines = [
                "# HELP heffshop_up 1 if the probe succeeded",
                "# TYPE heffshop_up gauge",
            ]
            for name, item in data.items():
                lines.append(f'heffshop_up{{check="{name}"}} {1 if item["ok"] else 0}')
            overall = 1 if all(item["ok"] for item in data.values()) else 0
            lines.append(f"heffshop_up{{check=\"stack\"}} {overall}")
            body = ("\n".join(lines) + "\n").encode()
            self._send(200, body, "text/plain; version=0.0.4")
            return
        self._send(404, b"not found\n", "text/plain")


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
