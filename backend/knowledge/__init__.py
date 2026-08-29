"""Destination knowledge: what the open web knows about a place.

A layer IN FRONT of the itinerary engine, never inside it. It discovers the
notable places in a destination from free, open data (Wikidata first, OSM for
geography), matches them against the places GoYo already has, and hands the
combined candidate pool to the Quick Build that already exists. It chooses no
days, no order and no times -- `itinerary/` still owns all of that.

Two rules shape every module here:

  * **It must be switchable off.** Every entry point degrades to "GoYo's own
    places, exactly as before" -- an unreachable source, a slow one, a
    malformed answer, or `GOYO_KNOWLEDGE_ENABLED=0`. A trip must never fail
    because the knowledge layer did.

  * **It must not invent anything.** Missing opening hours, visit durations
    and ratings stay None so the engine can fall back to its own category
    defaults. A confident-looking guess in this layer would end up presented
    to a traveller as fact.

Like `itinerary/`, this package imports no FastAPI and no SQLAlchemy: the
network lives behind an injected `http_get`, and persistence is the caller's
job. That is what keeps it testable without a database or a socket.
"""
