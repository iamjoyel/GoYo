"""Trailheads and hiking routes: the measuring, timing and path-finding parts.

A hill spot's coordinate is its summit, so the app also needs to know where
the walk starts and what the walk is. This package works out a route's
distance, climb and walking time, and finds a footpath between a trailhead
and its spot in OpenStreetMap.

Pure package, like itinerary/ (doctrine rule 1): no FastAPI, SQLAlchemy or
Pydantic, standard library only, and it never imports main. The network
arrives as an injected `http_get(url, *, params=None, data=None, timeout)`
returning a dict or None, so every lookup is testable without a socket and
main.py decides how requests are actually made.
"""
