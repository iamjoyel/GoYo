"""Spec for itinerary/needs.py -- what a traveller's stated needs mean, and
what GoYo can honestly say about them.

The rule every test here leans on: an unknown is an unknown, not a yes. A
venue with no `diet:vegan` tag is not a vegan venue, and a `limited` tag is
not a confirmation either. Only an explicit tag counts, in either direction.
"""

from __future__ import annotations

from itinerary import needs
from itinerary.types import Area, Candidate, Day, Leg, TripRequirements


def _requirements(**overrides):
    defaults = dict(
        area=Area(name="Testland", osm_type="relation", osm_id=1, bbox=(0.0, 1.0, 0.0, 1.0)),
        start_date="2026-07-01",
        end_date="2026-07-01",
    )
    defaults.update(overrides)
    return TripRequirements(**defaults)


def _venue(name="Cafe", wheelchair=None, cuisine=None, **diet):
    return {"name": name, "lat": 0.0, "lon": 0.0, "kind": "cafe", "cuisine": cuisine,
            "wheelchair": wheelchair, "diet": dict(diet)}


# --------------------------------------------------------------------------
# venue_verdict
# --------------------------------------------------------------------------

def test_an_explicit_yes_or_only_tag_confirms_a_diet():
    assert needs.venue_verdict(_venue(vegan="yes"), "vegan") == "yes"
    assert needs.venue_verdict(_venue(halal="only"), "halal") == "yes"
    assert needs.venue_verdict(_venue(gluten_free="yes"), "gluten-free") == "yes"


def test_a_missing_tag_is_unknown_never_yes():
    assert needs.venue_verdict(_venue(), "vegan") is None
    assert needs.venue_verdict(_venue(), "halal") is None
    assert needs.venue_verdict(_venue(), "wheelchair accessible") is None


def test_limited_is_not_a_confirmation():
    assert needs.venue_verdict(_venue(vegan="limited"), "vegan") is None
    assert needs.venue_verdict(_venue(wheelchair="limited"), "wheelchair accessible") is None


def test_an_explicit_no_refuses():
    assert needs.venue_verdict(_venue(vegan="no"), "vegan") == "no"
    assert needs.venue_verdict(_venue(wheelchair="no"), "wheelchair accessible") == "no"


def test_wheelchair_yes_and_designated_confirm():
    assert needs.venue_verdict(_venue(wheelchair="yes"), "wheelchair accessible") == "yes"
    assert needs.venue_verdict(_venue(wheelchair="designated"), "wheelchair accessible") == "yes"


def test_a_vegan_cuisine_or_vegan_options_imply_vegetarian():
    assert needs.venue_verdict(_venue(cuisine="vegan"), "vegan") == "yes"
    assert needs.venue_verdict(_venue(cuisine="indian;vegetarian"), "vegetarian") == "yes"
    assert needs.venue_verdict(_venue(vegan="yes"), "vegetarian") == "yes"


def test_a_need_osm_has_no_tag_for_is_always_unknown():
    assert needs.venue_verdict(_venue(vegan="yes"), "no seafood") is None


def test_a_venue_from_an_older_cache_without_tags_is_unknown():
    old_shape = {"name": "Old", "lat": 0.0, "lon": 0.0, "kind": "cafe", "cuisine": None}
    assert needs.venue_verdict(old_shape, "vegan") is None
    assert needs.venue_verdict(old_shape, "wheelchair accessible") is None


# --------------------------------------------------------------------------
# which needs apply where
# --------------------------------------------------------------------------

def test_meal_needs_are_the_checkable_diet_needs_plus_wheelchair():
    # "no seafood" has no OSM tag, so no meal could ever confirm it; the plan
    # summary says so once instead of every meal saying it.
    req = _requirements(mobility_needs=["wheelchair accessible", "no long walks"],
                        dietary_needs=["vegan", "no seafood"])
    assert needs.meal_needs(req) == ["vegan", "wheelchair accessible"]


def test_no_needs_means_no_meal_needs():
    assert needs.meal_needs(_requirements()) == []


def test_walking_is_limited_only_on_a_walking_trip_that_asked():
    assert needs.limits_walking(_requirements(travel_mode="walking", mobility_needs=["no long walks"]))
    assert not needs.limits_walking(_requirements(travel_mode="walking"))
    assert not needs.limits_walking(_requirements(travel_mode="driving", mobility_needs=["no long walks"]))


def test_a_hop_is_too_far_past_either_the_leg_or_the_day_cap():
    assert not needs.too_far_to_walk(0.5, walked_km=0.0)
    assert needs.too_far_to_walk(needs.MAX_WALK_LEG_KM + 0.1, walked_km=0.0)
    assert needs.too_far_to_walk(0.8, walked_km=needs.MAX_WALK_DAY_KM - 0.5)


def test_an_unmeasured_hop_is_never_assumed_short():
    assert needs.too_far_to_walk(float("nan"), walked_km=0.0)
    assert needs.too_far_to_walk(float("inf"), walked_km=0.0)


def test_every_spot_is_unverified_for_wheelchair_because_goyo_records_no_access_data():
    req = _requirements(mobility_needs=["wheelchair accessible"])
    spot = Candidate(place_id=1, name="Castle", lat=0.0, lon=0.0, category_names=["Castle"])
    assert needs.spot_unverified(spot, req) == ["wheelchair accessible"]


def test_a_food_spot_is_also_unverified_for_diet():
    req = _requirements(dietary_needs=["vegan"])
    cafe = Candidate(place_id=1, name="Cafe", lat=0.0, lon=0.0, category_names=["Cafe"])
    castle = Candidate(place_id=2, name="Castle", lat=0.0, lon=0.0, category_names=["Castle"])
    assert needs.spot_unverified(cafe, req) == ["vegan"]
    assert needs.spot_unverified(castle, req) == []


# --------------------------------------------------------------------------
# summarise -- every stated need gets a verdict, none disappears
# --------------------------------------------------------------------------

def _meal(name, verified=(), unverified=()):
    return Leg(kind="meal", name=name, lat=0.0, lon=0.0, arrival_hhmm="12:00",
               departure_hhmm="12:45", duration_minutes=45, note="nearby place to eat",
               verified_needs=list(verified), unverified_needs=list(unverified))


def _spot(unverified=()):
    return Leg(kind="spot", name="Castle", lat=0.0, lon=0.0, arrival_hhmm="10:00",
               departure_hhmm="11:00", duration_minutes=60, place_id=1,
               unverified_needs=list(unverified))


def _by_need(entries):
    return {e["need"]: e for e in entries}


def test_no_needs_no_summary():
    assert needs.summarise(_requirements(), []) == []


def test_a_need_goyo_cannot_check_is_named_not_dropped():
    req = _requirements(mobility_needs=["traveling with kids"], dietary_needs=["no seafood"])
    out = _by_need(needs.summarise(req, [Day(day_index=0, date="2026-07-01")]))
    assert out["traveling with kids"]["status"] == "not_verified"
    assert out["no seafood"]["status"] == "not_verified"
    assert out["no seafood"]["note"]


def test_wheelchair_is_never_fully_verified_while_spots_have_no_data():
    req = _requirements(mobility_needs=["wheelchair accessible"])
    day = Day(day_index=0, date="2026-07-01",
              legs=[_spot(["wheelchair accessible"]), _meal("Accessible Cafe", verified=["wheelchair accessible"])])
    out = _by_need(needs.summarise(req, [day]))
    assert out["wheelchair accessible"]["status"] == "partly_verified"


def test_diet_verified_only_when_every_meal_venue_confirms_it():
    req = _requirements(dietary_needs=["vegan"])
    all_ok = Day(day_index=0, date="2026-07-01",
                 legs=[_meal("A", ["vegan"]), _meal("B", ["vegan"])])
    half = Day(day_index=0, date="2026-07-01",
               legs=[_meal("A", ["vegan"]), _meal("B", unverified=["vegan"])])
    none = Day(day_index=0, date="2026-07-01", legs=[_meal("A", unverified=["vegan"])])
    assert _by_need(needs.summarise(req, [all_ok]))["vegan"]["status"] == "verified"
    assert _by_need(needs.summarise(req, [half]))["vegan"]["status"] == "partly_verified"
    assert _by_need(needs.summarise(req, [none]))["vegan"]["status"] == "not_verified"


def test_a_generic_meal_break_never_counts_as_confirmed():
    # No venue, no tags: "nothing was checked", which is not "it's fine".
    req = _requirements(dietary_needs=["halal"])
    generic = Leg(kind="meal", name="Lunch break", lat=0.0, lon=0.0, arrival_hhmm="12:00",
                  departure_hhmm="12:45", duration_minutes=45,
                  note="generic meal break -- no nearby venue data available")
    out = _by_need(needs.summarise(req, [Day(day_index=0, date="2026-07-01", legs=[generic])]))
    assert out["halal"]["status"] == "not_verified"


def test_no_long_walks_is_applied_on_a_walking_trip():
    req = _requirements(travel_mode="walking", mobility_needs=["no long walks"])
    out = _by_need(needs.summarise(req, [Day(day_index=0, date="2026-07-01")]))
    assert out["no long walks"]["status"] == "applied"


def test_no_long_walks_on_a_driving_trip_claims_nothing_it_did_not_do():
    # Nothing in a driving plan is changed for it, and the walk to a place to
    # eat is not measured -- so it is not "applied".
    req = _requirements(travel_mode="driving", mobility_needs=["no long walks"])
    out = _by_need(needs.summarise(req, [Day(day_index=0, date="2026-07-01")]))
    assert out["no long walks"]["status"] == "not_verified"


def test_no_long_walks_on_transit_is_not_verified():
    # The walk to and from a stop is not something GoYo measures.
    req = _requirements(travel_mode="transit", mobility_needs=["no long walks"])
    out = _by_need(needs.summarise(req, [Day(day_index=0, date="2026-07-01")]))
    assert out["no long walks"]["status"] == "not_verified"
