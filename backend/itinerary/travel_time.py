"""How long one hop takes, per travel mode, from what is actually known.

The router behind main.py's get_route_info is the free public OSRM server,
and it serves ONE profile: car. Asked for walking, cycling or "foot" it
returns the car route with the car's minutes (measured 2026-11-09: the same
Edinburgh pair came back as 2041 m / 5.4 min under every profile). There is
no transit data anywhere in GoYo -- no GTFS feed, no timetable API.

So the honest inputs are a road distance and, for driving only, a routed
time. Everything else is worked out here from the distance, and transit is
an estimate that says it is one (TRANSIT_NOTICE, surfaced in the plan
summary). What this module must never do is hand back the car's minutes
under another mode's name -- that was "Public transit" producing a driving
itinerary.

Pure module, standard library only, like the rest of itinerary/.
"""

from __future__ import annotations

import math

# The only mode the router times. Every other mode is derived below.
ROUTED_MODES = ("driving",)

# Used when the router could not be reached, so driving has no routed time.
DRIVING_FALLBACK_KMH = 45.0
WALKING_KMH = 4.5
CYCLING_KMH = 15.0

# Public transit, as a labelled estimate: a walk to a stop plus the wait,
# then a city bus or tram's average speed including its stops. Never slower
# than walking the same hop -- a traveller would just walk.
TRANSIT_ACCESS_MINUTES = 10
TRANSIT_KMH = 18.0

TRANSIT_NOTICE = (
    "Public transit times are estimates. GoYo has no timetables, so each hop "
    "allows for a walk to a stop, a wait and the ride. Check live times in "
    "your local transit app before you set off."
)


def minutes_for(mode: str, road_km: float,
                routed_driving_minutes: int | None = None) -> int:
    """Minutes for one hop of `road_km` by `mode`.

    `routed_driving_minutes` is the router's own time for the hop by car, and
    is only ever used for driving. Raises ValueError for a mode that is not
    canonical (requirements.py has already mapped aliases such as "bus") or a
    distance that is negative or not finite -- a guess here would be a wrong
    time with nothing on screen to say so.
    """
    if not isinstance(road_km, (int, float)) or not math.isfinite(road_km) or road_km < 0:
        raise ValueError(f"road distance must be a finite, non-negative number, got {road_km!r}")

    if mode == "driving":
        if routed_driving_minutes is not None:
            return max(1, round(routed_driving_minutes))
        return _at_speed(road_km, DRIVING_FALLBACK_KMH)
    if mode == "walking":
        return _at_speed(road_km, WALKING_KMH)
    if mode == "cycling":
        return _at_speed(road_km, CYCLING_KMH)
    if mode == "transit":
        ride = TRANSIT_ACCESS_MINUTES + _at_speed(road_km, TRANSIT_KMH)
        return min(ride, _at_speed(road_km, WALKING_KMH))
    raise ValueError(f"no travel time for mode {mode!r}")


def _at_speed(road_km: float, kmh: float) -> int:
    return max(1, round(road_km / kmh * 60))
