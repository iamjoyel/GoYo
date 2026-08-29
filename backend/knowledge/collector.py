"""The one entry point: what does the open web know about this destination.

Orchestrates the sources, applies the cache, and refuses to fail. Everything
persistent is the caller's -- this module is handed a `cache` object with two
methods and does not know or care whether it is a database, a dict or nothing
at all.

Pure apart from the injected `http_get` and `cache`.
"""

from __future__ import annotations

import os
import time

from . import wikidata
from .types import ExternalPlace

# Knowledge about a city changes on the timescale of Wikipedia edits, not of a
# traveller's afternoon, so a week-old answer is a good answer. The point of
# the cache is that the second person to ask for Edinburgh pays nothing.
_CACHE_TTL_SECONDS = 7 * 24 * 3600

# A hard ceiling on how long the whole layer may take. Quick Build's promise is
# speed; if the sources are slow the trip is built without them.
_BUDGET_SECONDS = 25.0


def is_enabled() -> bool:
    """Off with a single environment variable, per the requirement that this
    can be disabled without touching Quick Build."""
    return os.getenv("GOYO_KNOWLEDGE_ENABLED", "1").strip().lower() not in (
        "0", "false", "no", "off")


def collect(
    destination: str,
    bbox,
    cache=None,
    http_get=None,
    now=None,
) -> list[ExternalPlace]:
    """Notable places in `bbox`, from cache when possible.

    `cache` may be None, or any object with:
        get(destination) -> (places, stored_at_epoch) | None
        put(destination, places) -> None

    Returns [] rather than raising, always. A caller that gets [] carries on
    with GoYo's own places, which is exactly what happened before this layer
    existed.
    """
    if not is_enabled():
        return []

    clock = now or time.time
    key = _cache_key(destination)

    try:
        cached = cache.get(key) if cache is not None else None
    except Exception:
        cached = None
    if cached:
        places, stored_at = cached
        if clock() - float(stored_at or 0) <= _CACHE_TTL_SECONDS:
            return list(places or [])

    started = clock()
    try:
        places = wikidata.fetch_places(bbox, http_get=http_get)
    except Exception:
        # fetch_places already swallows its own failures; this is the belt to
        # its braces, because a raise here would take the whole trip with it.
        return _stale_or_empty(cached)

    if clock() - started > _BUDGET_SECONDS and not places:
        return _stale_or_empty(cached)

    if places and cache is not None:
        try:
            cache.put(key, places)
        except Exception:
            # A cache that cannot be written is a slower next request, not a
            # failed this one.
            pass

    # Nothing found now but something found before: yesterday's knowledge beats
    # none. A source having a bad afternoon must not empty a destination.
    if not places:
        return _stale_or_empty(cached)
    return places


def _stale_or_empty(cached) -> list[ExternalPlace]:
    if not cached:
        return []
    places, _ = cached
    return list(places or [])


def _cache_key(destination: str) -> str:
    """Destinations are typed by people: "Edinburgh", "edinburgh", " Edinburgh
    " are one place and must share one cache entry."""
    return " ".join((destination or "").strip().lower().split())
