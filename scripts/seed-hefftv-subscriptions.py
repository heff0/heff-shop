#!/usr/bin/env python3
import json
import sys
import urllib.error
import urllib.request
from pathlib import Path

ENV_FILE = Path(sys.argv[1] if len(sys.argv) > 1 else "/opt/heff-shop/install/common/.env.production")
URL = ""
CHANNEL_SLUG = "hefftv"
PRODUCT_TYPE_SLUG = "subscription"
PRODUCT_TYPE_NAME = "Subscription"
TIERS = [
    ("tier-1", "heff.tv Subscription - Tier 1", "HTV-SUB-T1", "4.99", "Tier 1"),
    ("tier-2", "heff.tv Subscription - Tier 2", "HTV-SUB-T2", "9.99", "Tier 2"),
    ("tier-3", "heff.tv Subscription - Tier 3", "HTV-SUB-T3", "24.99", "Tier 3"),
]


def read_env(path: Path) -> dict:
    values = {}
    for line in path.read_text().splitlines():
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        values[key.strip()] = value.strip().strip('"').strip("'")
    return values


def gql(query: str, variables: dict | None = None, token: str | None = None) -> dict:
    data = json.dumps({"query": query, "variables": variables or {}}).encode()
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(URL, data=data, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=30) as response:
            payload = json.load(response)
    except urllib.error.HTTPError as error:
        raise RuntimeError(f"HTTP {error.code}: {error.read().decode()[:2000]}") from error
    if payload.get("errors"):
        raise RuntimeError(json.dumps(payload["errors"]))
    return payload["data"]


def check_errors(result: dict, context: str):
    if result.get("errors"):
        raise RuntimeError(f"{context}: {json.dumps(result['errors'])}")


env = read_env(ENV_FILE)
URL = env.get("SALEOR_GRAPHQL_URL")
if not URL:
    raise RuntimeError("Missing SALEOR_GRAPHQL_URL in the env file")
auth = gql(
    """mutation($email: String!, $password: String!) {
      tokenCreate(email: $email, password: $password) {
        token
        errors { field message code }
      }
    }""",
    {"email": env["ADMIN_EMAIL"], "password": env["ADMIN_PASSWORD"]},
)
check_errors(auth["tokenCreate"], "tokenCreate")
token = auth["tokenCreate"]["token"]

channel = gql(
    """query($slug: String!) { channel(slug: $slug) { id slug name } }""",
    {"slug": CHANNEL_SLUG},
    token,
)["channel"]
if not channel:
    raise RuntimeError(f"Channel not found: {CHANNEL_SLUG}")

categories = gql(
    """query { categories(first: 100) { edges { node { id name slug } } } }""",
    token=token,
)["categories"]["edges"]
category = next((e["node"] for e in categories if e["node"]["slug"] == "digital-service"), None)
if not category:
    raise RuntimeError("Category not found: digital-service")

types = gql(
    """query { productTypes(first: 100) { edges { node { id name slug } } } }""",
    token=token,
)["productTypes"]["edges"]
type_node = next((e["node"] for e in types if e["node"]["slug"] == PRODUCT_TYPE_SLUG), None)
if not type_node:
    created = gql(
        """mutation($input: ProductTypeInput!) {
          productTypeCreate(input: $input) {
            productType { id name slug }
            errors { field message code }
          }
        }""",
        {
            "input": {
                "name": PRODUCT_TYPE_NAME,
                "slug": PRODUCT_TYPE_SLUG,
                "kind": "NORMAL",
                "hasVariants": False,
                "isShippingRequired": False,
                "isDigital": True,
            }
        },
        token,
    )["productTypeCreate"]
    check_errors(created, "productTypeCreate")
    type_node = created["productType"]
    print(f"created product type: {type_node['name']} ({type_node['slug']})")
else:
    print(f"using product type: {type_node['name']} ({type_node['slug']})")

for tier, name, sku, price, twitch_tier in TIERS:
    slug = f"hefftv-subscription-{tier}"
    in_channel = gql(
        """query($slug: String!, $channel: String!) {
          product(slug: $slug, channel: $channel) { id name slug }
        }""",
        {"slug": slug, "channel": CHANNEL_SLUG},
        token,
    )["product"]
    product = in_channel
    if not product:
        product = gql(
            """query($slug: String!) { product(slug: $slug) { id name slug category { id slug } } }""",
            {"slug": slug},
            token,
        )["product"]

    if not product:
        created_product = gql(
            """mutation($input: ProductCreateInput!) {
              productCreate(input: $input) {
                product { id name slug }
                errors { field message code }
              }
            }""",
            {
                "input": {
                    "name": name,
                    "slug": slug,
                    "productType": type_node["id"],
                    "category": category["id"],
                    "externalReference": sku,
                    "metadata": [
                        {"key": "billing_type", "value": "subscription"},
                        {"key": "payment_provider", "value": "ko-fi"},
                        {"key": "billing_interval", "value": "monthly"},
                        {"key": "twitch_tier", "value": tier},
                        {"key": "twitch_tier_label", "value": twitch_tier},
                        {"key": "kofi_tier", "value": tier},
                    ],
                }
            },
            token,
        )["productCreate"]
        check_errors(created_product, f"productCreate {slug}")
        product = created_product["product"]
    elif not product.get("category"):
        updated_product = gql(
            """mutation($id: ID!, $input: ProductInput!) {
              productUpdate(id: $id, input: $input) {
                product { id category { id slug } }
                errors { field message code }
              }
            }""",
            {"id": product["id"], "input": {"category": category["id"]}},
            token,
        )["productUpdate"]
        check_errors(updated_product, f"productUpdate {slug}")

    variants = gql(
        """query($id: ID!) {
          product(id: $id) { productVariants(first: 20) { edges { node { id sku } } } }
        }""",
        {"id": product["id"]},
        token,
    )["product"]["productVariants"]["edges"]
    variant = next((edge["node"] for edge in variants if edge["node"]["sku"] == sku), None)
    if not variant:
        created_variant = gql(
            """mutation($input: ProductVariantCreateInput!) {
              productVariantCreate(input: $input) {
                productVariant { id sku }
                errors { field message code }
              }
            }""",
            {
                "input": {
                    "product": product["id"],
                    "sku": sku,
                    "name": "Monthly",
                    "attributes": [],
                    "trackInventory": False,
                    "externalReference": sku,
                    "metadata": [
                        {"key": "billing_type", "value": "subscription"},
                        {"key": "payment_provider", "value": "ko-fi"},
                        {"key": "billing_interval", "value": "monthly"},
                    ],
                }
            },
            token,
        )["productVariantCreate"]
        check_errors(created_variant, f"productVariantCreate {sku}")
        variant = created_variant["productVariant"]

    if not in_channel:
        listing = gql(
            """mutation($id: ID!, $input: ProductChannelListingUpdateInput!) {
              productChannelListingUpdate(id: $id, input: $input) {
                errors { field message code }
              }
            }""",
            {
                "id": product["id"],
                "input": {
                    "updateChannels": [
                        {
                            "channelId": channel["id"],
                            "isPublished": True,
                            "visibleInListings": False,
                            "isAvailableForPurchase": True,
                            "addVariants": [variant["id"]],
                        }
                    ]
                },
            },
            token,
        )["productChannelListingUpdate"]
        check_errors(listing, f"productChannelListingUpdate {slug}")

    variant_listing = gql(
        """mutation($id: ID!, $input: [ProductVariantChannelListingAddInput!]!) {
          productVariantChannelListingUpdate(id: $id, input: $input) {
            errors { field message code }
          }
        }""",
        {
            "id": variant["id"],
            "input": [
                {
                    "channelId": channel["id"],
                    "price": price,
                    "isAvailableForPurchase": True,
                }
            ],
        },
        token,
    )["productVariantChannelListingUpdate"]
    check_errors(variant_listing, f"productVariantChannelListingUpdate {sku}")

    print(f"created: {slug} -> {sku} @ ${price}/month (hefftv)")

print("done")
