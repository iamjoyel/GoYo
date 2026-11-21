"""Evict deleted media from Cloudflare's cache.

Deleting an object from R2 is strongly consistent at the bucket, but
media.goyonders.com is an R2 custom domain served through Cloudflare's cache,
and a copy cached there "will still be available" after the delete until it
expires or is purged (Cloudflare R2 consistency docs). Uploads used to be
stored `public, max-age=31536000, immutable`, so that could be a year.

This is the purge-by-URL call:
    POST https://api.cloudflare.com/client/v4/zones/{zone_id}/purge_cache
    {"files": ["https://media.goyonders.com/<key>", ...]}
with an API token holding the zone's **Cache Purge** permission. A single call
takes at most 100 URLs on the Free, Pro and Business plans.

Off unless both variables are set; nothing here runs without them:
    GOYO_CF_ZONE_ID      the goyonders.com zone id (dashboard > zone > Overview)
    GOYO_CF_PURGE_TOKEN  an API token scoped to Zone / Cache Purge / Purge,
                         for that one zone only
"""
import os

import requests

API_BASE = "https://api.cloudflare.com/client/v4"
MAX_FILES_PER_CALL = 100
TIMEOUT_SECONDS = 15

ZONE_ID = os.getenv("GOYO_CF_ZONE_ID", "").strip()
API_TOKEN = os.getenv("GOYO_CF_PURGE_TOKEN", "").strip()


class CdnPurgeError(Exception):
    """Cloudflare did not accept a purge. The message never holds the token."""


def configured() -> bool:
    return bool(ZONE_ID and API_TOKEN)


def purge_urls(urls) -> None:
    """Purge every URL, in batches Cloudflare accepts. Raises CdnPurgeError on
    the first batch it refuses; batches before it stay purged, and purging a
    URL twice is harmless, so the caller simply retries the whole list.

    A 200 with success=true means Cloudflare accepted the purge, which is all
    its API can say: it does not report whether a copy was cached."""
    if not configured():
        raise CdnPurgeError("CDN purge is not configured")
    urls = list(dict.fromkeys(u for u in urls if u))
    endpoint = f"{API_BASE}/zones/{ZONE_ID}/purge_cache"
    headers = {"Authorization": f"Bearer {API_TOKEN}",
               "Content-Type": "application/json"}
    for i in range(0, len(urls), MAX_FILES_PER_CALL):
        batch = urls[i:i + MAX_FILES_PER_CALL]
        try:
            resp = requests.post(endpoint, json={"files": batch},
                                 headers=headers, timeout=TIMEOUT_SECONDS)
        except requests.RequestException as exc:
            raise CdnPurgeError(type(exc).__name__) from None
        try:
            body = resp.json()
        except ValueError:
            body = {}
        if resp.status_code != 200 or not body.get("success"):
            codes = [e.get("code") for e in body.get("errors", [])
                     if isinstance(e, dict)]
            raise CdnPurgeError(f"HTTP {resp.status_code} {codes}")
