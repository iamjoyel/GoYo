"""The shapes this package passes around. No behaviour, no imports."""

from __future__ import annotations

from dataclasses import dataclass, field


@dataclass
class ExternalPlace:
    """One notable place as an open data source describes it.

    Everything the source did not say stays None. `visit_minutes`, `rating`
    and opening hours are deliberately absent from this class entirely --
    Wikidata and OSM do not carry them reliably, and a field here would invite
    someone to fill it in with a plausible number later.
    """

    name: str
    source: str                       # "wikidata" | "osm"
    external_id: str                  # "Q123" | "node/456"
    lat: float | None = None
    lon: float | None = None
    description: str | None = None
    category: str | None = None
    source_url: str | None = None
    alternative_names: list[str] = field(default_factory=list)
    # How many Wikipedia language editions carry an article about this place.
    # The best free proxy for "how well known is it" -- see scoring.py, which
    # is careful never to call this a popularity rating.
    sitelink_count: int = 0

    def all_names(self) -> list[str]:
        return [self.name, *self.alternative_names]


@dataclass
class PlaceMatch:
    """An external place lined up against a GoYo one, and why."""

    external: ExternalPlace
    place_id: int | None              # None means nothing in GoYo matched it
    confidence: float                 # 0..1
    reason: str

    @property
    def is_match(self) -> bool:
        return self.place_id is not None
