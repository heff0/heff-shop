#!/usr/bin/env python3
"""Rewrite Next.js images config in a deploy-time storefront copy.

Keeps images.dangerouslyAllowLocalIP false. Restricts remotePatterns to the
shop media host. Optionally serves images without the Next optimizer.
Does not edit the saleor-storefront submodule.
"""
from __future__ import annotations

import argparse
import pathlib
import re
import sys


def find_matching_brace(text: str, open_idx: int) -> int:
    depth = 0
    i = open_idx
    in_str = None
    escape = False
    while i < len(text):
        ch = text[i]
        if in_str:
            if escape:
                escape = False
            elif ch == "\\":
                escape = True
            elif ch == in_str:
                in_str = None
        elif ch in ("'", '"', "`"):
            in_str = ch
        elif ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return i
        i += 1
    raise ValueError("unbalanced braces in next config")


def images_block(hosts: list[str], unoptimized: bool) -> str:
    patterns = []
    for host in hosts:
        patterns.append(
            "\t\t\t{\n"
            f'\t\t\t\tprotocol: "https",\n'
            f'\t\t\t\thostname: "{host}",\n'
            "\t\t\t},"
        )
        patterns.append(
            "\t\t\t{\n"
            f'\t\t\t\tprotocol: "http",\n'
            f'\t\t\t\thostname: "{host}",\n'
            "\t\t\t},"
        )
    joined = "\n".join(patterns)
    unopt = "true" if unoptimized else "false"
    return (
        "images: {\n"
        "\t\tremotePatterns: [\n"
        f"{joined}\n"
        "\t\t],\n"
        "\t\tdangerouslyAllowLocalIP: false,\n"
        f"\t\tunoptimized: {unopt},\n"
        "\t}"
    )


def patch_config(text: str, hosts: list[str], unoptimized: bool) -> str:
    match = re.search(r"\bimages\s*:\s*\{", text)
    block = images_block(hosts, unoptimized)
    if not match:
        insert_at = text.rfind("}")
        if insert_at < 0:
            raise ValueError("could not find insertion point in next config")
        return text[:insert_at] + "\t" + block + ",\n" + text[insert_at:]
    open_idx = text.find("{", match.start())
    close_idx = find_matching_brace(text, open_idx)
    return text[: match.start()] + block + text[close_idx + 1 :]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("config_path")
    parser.add_argument("--host", action="append", dest="hosts", required=True)
    parser.add_argument("--unoptimized", action="store_true")
    args = parser.parse_args()
    path = pathlib.Path(args.config_path)
    original = path.read_text(encoding="utf-8")
    hosts = []
    for host in args.hosts:
        host = host.strip().lower()
        if host and host not in hosts:
            if not re.fullmatch(r"[a-z0-9.-]+", host):
                raise SystemExit(f"refusing unsafe media host: {host}")
            hosts.append(host)
    if not hosts:
        raise SystemExit("at least one media host is required")
    path.write_text(patch_config(original, hosts, args.unoptimized), encoding="utf-8")
    patched = path.read_text(encoding="utf-8")
    if "dangerouslyAllowLocalIP: false" not in patched:
        raise SystemExit("patched config missing dangerouslyAllowLocalIP false")
    if 'hostname: "*"' in patched:
        raise SystemExit("patched config still allows any image hostname")
    return 0


if __name__ == "__main__":
    sys.exit(main())
