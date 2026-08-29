"""Deciding whether an online place is one GoYo already has.

The single most consequential module here: a false match hides a place the
traveller could have seen, and a false miss creates a duplicate of one they
already have. Both are worse than doing nothing, so the rules below are
deliberately conservative -- a name alone never matches, and a coordinate
alone never matches.

Pure: no network, no database, no clock.
"""

from __future__ import annotations

import math
import re
import unicodedata
from difflib import SequenceMatcher

from .types import ExternalPlace, PlaceMatch

_EARTH_RADIUS_KM = 6371.0

# Words that carry no identity: "Edinburgh Castle" and "The Castle of
# Edinburgh" are the same rock. Dropped only for COMPARISON -- the stored name
# is never rewritten.
_NOISE_WORDS = frozenset({
    "the", "a", "an", "of", "and", "at", "in", "on", "de", "du", "la", "le",
    "national", "royal", "old", "new", "museum", "gallery", "palace", "castle",
    "park", "garden", "gardens", "monument", "cathedral", "church", "house",
    "street", "hill", "village", "centre", "center",
})

# How close two places must be before a name is even worth trusting. Generous
# enough for a source that pins a big site at its gate and GoYo at its centre,
# tight enough that two same-named churches in one city stay separate.
_SAME_PLACE_KM = 0.6
# An alternative name is weaker evidence than the primary one, so it has to be
# backed by a tighter coordinate agreement.
_ALT_NAME_KM = 0.35

# Similarity thresholds on the normalised names.
_STRONG_NAME = 0.90
_ALT_NAME = 0.86

# Beyond this a candidate is not the same place whatever it is called.
_MAX_MATCH_KM = 2.0

# How much of the longer name the shorter one must be before containment
# counts as evidence. "holyrood" is 62% of "holyroodhouse"; "scott" is 29% of
# "scottish portrait".
_CONTAINMENT_RATIO = 0.5


def normalise_name(name: str | None) -> str:
    """A name reduced to what identifies it.

    Lowercased, accents folded, punctuation dropped, noise words removed,
    whitespace collapsed. "Palace of Holyroodhouse" and "Holyrood Palace" both
    reduce to "holyroodhouse" / "holyrood" -- close enough for the similarity
    check to see them, which is exactly the case the spec calls out.
    """
    if not name:
        return ""
    folded = unicodedata.normalize("NFKD", str(name))
    folded = "".join(c for c in folded if not unicodedata.combining(c))
    folded = folded.lower()
    # Apostrophes CLOSE rather than split: "Arthur's Seat" must reduce to
    # "arthurs seat", not "arthur s seat", or it stops matching "Arthurs
    # Seat". Possessives are everywhere in place names.
    folded = re.sub(r"[‘’']", "", folded)
    folded = re.sub(r"[^a-z0-9\s]", " ", folded)
    words = [w for w in folded.split() if w and w not in _NOISE_WORDS]
    # Every word was noise ("The Castle") -- fall back to the plain form
    # rather than declaring the name empty, which would match everything.
    if not words:
        words = folded.split()
    return " ".join(words)


def name_similarity(left: str | None, right: str | None) -> float:
    """0..1 over the normalised names. 0 when either side has nothing."""
    a, b = normalise_name(left), normalise_name(right)
    if not a or not b:
        return 0.0
    if a == b:
        return 1.0
    # One name containing the other is a strong signal SequenceMatcher
    # under-rates ("holyrood" inside "holyroodhouse") -- but only when the
    # shorter name is most of the longer one. Without the length test, "scott"
    # sits inside "scottish portrait" and Scottish National Portrait Gallery
    # matched Scott Monument on live data.
    shorter, longer = sorted((a, b), key=len)
    if shorter in longer and len(shorter) / len(longer) >= _CONTAINMENT_RATIO:
        return max(0.92, SequenceMatcher(None, a, b).ratio())
    return SequenceMatcher(None, a, b).ratio()


def haversine_km(lat1, lon1, lat2, lon2) -> float:
    """Great-circle distance, or inf when either point is unknown -- an
    unknown coordinate must never read as "nearby"."""
    if None in (lat1, lon1, lat2, lon2):
        return math.inf
    phi1, phi2 = math.radians(lat1), math.radians(lat2)
    d_phi = math.radians(lat2 - lat1)
    d_lambda = math.radians(lon2 - lon1)
    a = (math.sin(d_phi / 2) ** 2
         + math.cos(phi1) * math.cos(phi2) * math.sin(d_lambda / 2) ** 2)
    return 2 * _EARTH_RADIUS_KM * math.asin(min(1.0, math.sqrt(a)))


def match_external_place(
    external: ExternalPlace,
    goyo_places: list[dict],
    known_external_ids: dict[str, int] | None = None,
) -> PlaceMatch:
    """Line one external place up against GoYo's own.

    `goyo_places` are dicts with at least `id`, `name`, `lat`, `lon`, and
    optionally `alternative_names`. `known_external_ids` maps an already-stored
    external id ("wikidata:Q123") to a GoYo place id.

    The ladder, strongest evidence first:

      1. An external id already recorded against a GoYo place. Certain.
      2. A near-identical name AND coordinates that agree.
      3. An alternative name AND coordinates that agree more tightly.
      4. Otherwise a new candidate -- never a guess.

    Name alone never matches and distance alone never matches. Two museums a
    street apart are different museums; the same museum recorded twice is one
    place with two names.
    """
    key = f"{external.source}:{external.external_id}"
    if known_external_ids and key in known_external_ids:
        return PlaceMatch(external, known_external_ids[key], 1.0,
                          "already linked to this source")

    best: PlaceMatch | None = None
    for place in goyo_places:
        distance = haversine_km(
            external.lat, external.lon, place.get("lat"), place.get("lon"))
        if distance > _MAX_MATCH_KM:
            continue

        primary = name_similarity(external.name, place.get("name"))
        if primary >= _STRONG_NAME and distance <= _SAME_PLACE_KM:
            candidate = PlaceMatch(
                external, place["id"], min(1.0, primary),
                f"name matches and it is {distance:.2f} km away")
            if best is None or candidate.confidence > best.confidence:
                best = candidate
            continue

        # Each side's alternative names are compared against the OTHER side's
        # name, never its own. Comparing an external alt name to the external
        # name scores ~1.0 by definition, which made every place within the
        # alt-name radius a match: St Margaret's matched Camera Obscura, and
        # Museum of Edinburgh matched Dunbars Close.
        alt = max(
            (name_similarity(n, external.name)
             for n in (place.get("alternative_names") or [])),
            default=0.0,
        )
        alt = max(alt, max(
            (name_similarity(n, place.get("name"))
             for n in external.alternative_names),
            default=0.0,
        ))
        if alt >= _ALT_NAME and distance <= _ALT_NAME_KM:
            candidate = PlaceMatch(
                external, place["id"], min(0.95, alt),
                f"known by that name too, {distance:.2f} km away")
            if best is None or candidate.confidence > best.confidence:
                best = candidate

    if best is not None:
        return best
    return PlaceMatch(external, None, 0.0, "not in GoYo yet")


def match_all(
    externals: list[ExternalPlace],
    goyo_places: list[dict],
    known_external_ids: dict[str, int] | None = None,
) -> list[PlaceMatch]:
    """Match every external place, never matching one GoYo place twice.

    Without the claim, three sources naming the same castle slightly
    differently would all match it and it would be counted three times in the
    candidate pool.
    """
    claimed: set[int] = set()
    results: list[PlaceMatch] = []
    # Strongest evidence first, so a confident match claims its place before a
    # weaker one can.
    ordered = sorted(
        externals,
        key=lambda e: (-e.sitelink_count, e.name.lower()),
    )
    for external in ordered:
        match = match_external_place(external, goyo_places, known_external_ids)
        if match.place_id is not None and match.place_id in claimed:
            match = PlaceMatch(external, None, 0.0,
                               "another source already matched that place")
        if match.place_id is not None:
            claimed.add(match.place_id)
        results.append(match)
    return results
