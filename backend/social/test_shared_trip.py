"""What a shared trip carries, and what it must never carry.

The allowed keys are written out here in full, not read back from the module,
so a new field cannot start being shared without a test saying so.
"""

import ast
import contextlib
import copy
import dataclasses
import json
import time
from pathlib import Path

import pytest

from itinerary import requirements
from itinerary.plan import plan_trip
from social import shared_trip
from social.shared_trip import TripError, build_copy, reveals_stay

PLAN_KEYS = {"schema_version", "days", "summary"}
DAY_KEYS = {"day_index", "date", "theme", "legs"}
LEG_KEYS = {"kind", "name", "lat", "lon", "arrival_hhmm", "departure_hhmm",
            "duration_minutes", "place_id", "distance_km", "mode", "meal"}
REQUEST_KEYS = {"area", "start_date", "end_date", "day_windows", "pace",
                "travel_mode", "include_meals"}
AREA_KEYS = {"name", "osm_type", "osm_id", "bbox", "lat", "lon"}

STAY = {"name": "The Balmoral, 1 Princes Street", "lat": 55.9527681, "lon": -3.1896412}
CASTLE = {"name": "Edinburgh Castle", "lat": 55.9485947, "lon": -3.1999135}
MUSEUM = {"name": "National Museum of Scotland", "lat": 55.9469812, "lon": -3.1905763}
# Anything that would give the stay away, however it got into the output.
GIVEAWAYS = ("Balmoral", "Princes", "55.95276", "3.18964")


def _leg(kind, where=None, start="10:00", end="11:00", minutes=60, **more):
    where = where or {}
    return {"kind": kind, "name": where.get("name", ""), "lat": where.get("lat"),
            "lon": where.get("lon"), "arrival_hhmm": start, "departure_hhmm": end,
            "duration_minutes": minutes, "place_id": None, "reasons": [], "buffers": {},
            "note": None, "distance_km": None, "mode": None, "verified_needs": [],
            "unverified_needs": [], **more}


def _hop(to, start, end, minutes, km, mode="driving"):
    return _leg("travel", {**to, "name": f"Travel to {to['name']}"}, start, end, minutes,
                distance_km=km, mode=mode, note=f"~{km} km by {mode}")


def _v2_plan():
    """As POST /api/app/itinerary/plan answers."""
    return {
        "schema_version": 2,
        "days": [{
            "day_index": 0, "date": "2026-07-01", "theme": "Old Town",
            "weather": {"condition": "rain"}, "warnings": ["Museum shuts at five"],
            "legs": [
                _leg("stay", STAY, "09:00", "09:00", 0),
                _hop(CASTLE, "09:00", "09:17", 17, 2.31),
                _leg("spot", CASTLE, "09:30", "11:30", 120, place_id=202,
                     reasons=["matches interest: history"], buffers={"parking": 13},
                     unverified_needs=["Wheelchair accessible"]),
                _hop(MUSEUM, "11:30", "11:38", 8, 1.12),
                _leg("spot", MUSEUM, "11:45", "13:00", 75, place_id=203),
                _leg("meal", {**MUSEUM, "name": "Cafe Hub"}, "13:00", "14:00", 60,
                     note="listed as vegan on OpenStreetMap", verified_needs=["vegan"]),
                _hop(STAY, "14:00", "14:19", 19, 2.47),
                _leg("stay", STAY, "14:19", "14:19", 0),
            ]}],
        "unscheduled": [{"place_id": 404, "reason": "ran out of daylight"}],
        "repairs": ["Dropped an overlapping stop"],
        "summary": {"num_days": 1, "spots_scheduled": 2, "total_distance_km": 5.9,
                    "total_travel_minutes": 44, "travel_mode": "driving",
                    "needs": [{"need": "vegan", "status": "ok"}],
                    "capacity_note": "room for more"},
        "generated_itinerary_id": 778899,
    }


def _v2_request():
    """As the wizard sends it, and the app stores it beside the plan."""
    return {
        "area": {"name": "City of Edinburgh, Alba / Scotland, United Kingdom",
                 "osm_type": "relation", "osm_id": 1920901,
                 "bbox": [55.8187, 55.9919, -3.4495, -3.0777],
                 "lat": 55.9533456, "lon": -3.1883749},
        "start_date": "2026-07-01", "end_date": "2026-07-01",
        "day_windows": [["09:00", "18:00"]],
        "day_locations": [{"start": dict(STAY), "end": dict(STAY)}],
        "start_location": dict(STAY), "end_location": dict(STAY),
        "pace": "relaxed", "travel_mode": "driving", "budget_level": "high",
        "interests": ["history"], "party": {"type": "couple"},
        "mobility_needs": ["Wheelchair accessible"], "dietary_needs": ["Halal"],
        "must_see_ids": [202], "avoid_ids": [909], "include_meals": True,
        "free_time_ratio": 0.3, "extra_buffer_minutes": 15,
    }


def _v1_plan():
    """As the first engine answered and as the app still re-saves such a trip:
    `type`, `latitude`, `arrival_time`; days counted from 1; travel legs with
    no place in them; dinner at the stay, after the way back to it."""
    at = lambda p: {"name": p["name"], "latitude": p["lat"], "longitude": p["lon"]}
    return {
        "days": [{
            "day_index": 1, "date": "2026-07-01",
            "legs": [
                {"type": "stay", **at(STAY), "arrival_time": "09:00",
                 "departure_time": "09:00", "place_id": 101, "image_url": "/uploads/h.jpg"},
                {"type": "travel", "distance_km": 2.31, "duration_minutes": 17,
                 "mode": "driving"},
                {"type": "spot", **at(CASTLE), "arrival_time": "09:17",
                 "departure_time": "11:32", "visit_duration_minutes": 135, "place_id": 202,
                 "categories": [{"id": 1, "name": "Castle"}], "image_url": "/uploads/c.jpg"},
                {"type": "travel", "distance_km": 0.4, "duration_minutes": 6,
                 "mode": "walking", "note": "Short hop — walkable"},
                {"type": "spot", **at(MUSEUM), "arrival_time": "11:38",
                 "departure_time": "17:40", "visit_duration_minutes": 362, "place_id": 203},
                {"type": "travel", "distance_km": 2.47, "duration_minutes": 23, "mode": "bus"},
                {"type": "meal", "meal": "dinner", "name": f"Dinner near {STAY['name']}",
                 "latitude": STAY["lat"], "longitude": STAY["lon"], "arrival_time": "18:03",
                 "departure_time": "19:03", "duration_minutes": 60},
                {"type": "stay", **at(STAY), "arrival_time": "19:03", "departure_time": "19:03"},
            ]}],
        "unscheduled": [{"place_id": 404, "name": "Zoo", "reason": "No time"}],
        "warning": "1 spot couldn't fit",
        "summary": {"days": 1, "total_distance_km": 5.2, "total_travel_minutes": 46,
                    "estimated_cost": {"total": 90, "currency": "GBP"}},
    }


def _v1_request():
    loc = dict(STAY)
    return {
        "place_ids": [{"id": 202, "is_must_see": True}],
        "start_datetime": "2026-07-01T00:00:00", "end_datetime": "2026-07-01T00:00:00",
        "touring_window_start": "09:00", "touring_window_end": "21:00",
        "stay_location": loc, "end_location": loc,
        "day_plans": [{"window_start": "09:00", "window_end": "21:00", "start": loc, "end": loc}],
        "trip_type": "round_trip", "pace_preference": "relaxed", "travel_mode": "bus",
        "interests": ["history"], "budget_level": "low",
        "preferences": {"party": "couple", "needs": ["Halal"], "accommodation": "hotel"},
    }


SHAPES = {"v2": (_v2_plan, _v2_request), "v1": (_v1_plan, _v1_request)}


@pytest.fixture(params=SHAPES)
def shape(request):
    plan, payload = SHAPES[request.param]
    return plan(), payload()


def _legs(trip, day=0):
    return trip.plan["days"][day]["legs"]


def _one(leg, **kw):
    """The copy of a single leg, in a trip with nothing else in it."""
    return _legs(build_copy({"days": [{"legs": [leg]}]}, None, include_stay=True, **kw))[0]


def _check_keys(trip):
    assert set(trip.plan) <= PLAN_KEYS
    assert set(trip.plan.get("summary", {})) <= {"travel_mode"}
    for day in trip.plan["days"]:
        assert set(day) <= DAY_KEYS
        for leg in day["legs"]:
            assert set(leg) <= LEG_KEYS
            assert not any(isinstance(v, (dict, list)) for v in leg.values())
    if trip.payload is not None:
        assert set(trip.payload) <= REQUEST_KEYS
        assert set(trip.payload["area"]) <= AREA_KEYS


def _assert_stay_hidden(trip):
    for giveaway in GIVEAWAYS:
        assert giveaway.lower() not in trip.text.lower()


# --------------------------------------------------------------------------
# only what is on the list
# --------------------------------------------------------------------------

def test_the_limits_are_the_approved_ones():
    assert shared_trip.MAX_DAYS == 30
    assert shared_trip.MAX_LEGS == 60
    assert shared_trip.MAX_BYTES == 256 * 1024


def _stuffed(value, depth=0):
    """The same trip with an unknown key, and every private one, in every
    object at every depth."""
    private = {k: f"SECRET-{k}" for k in (
        "mobility_needs", "dietary_needs", "needs", "party", "budget_level", "interests",
        "avoid_ids", "must_see_ids", "completed_days", "warnings", "warning", "reasons",
        "reason", "note", "verified_needs", "unverified_needs", "repairs", "weather",
        "image_url", "categories", "email", "something_new")}
    if isinstance(value, dict):
        out = {k: _stuffed(v, depth + 1) for k, v in value.items()}
        return {**private, **out, "nested": {"deeper": [{"x": "SECRET-deep"}]}}
    if isinstance(value, list):
        return [_stuffed(v, depth + 1) for v in value]
    return value


@pytest.mark.parametrize("include_stay", [True, False])
def test_an_unknown_field_never_passes_at_any_depth(shape, include_stay):
    plan, payload = shape
    trip = build_copy(_stuffed(plan), _stuffed(payload), include_stay=include_stay)
    _check_keys(trip)
    assert "SECRET" not in trip.text


@pytest.mark.parametrize("include_stay", [True, False])
def test_the_private_answers_are_gone(shape, include_stay):
    plan, payload = shape
    trip = build_copy(plan, payload, include_stay=include_stay)
    _check_keys(trip)
    for private in ("Wheelchair", "Halal", "vegan", "couple", "budget", "interest",
                    "history", "909", "404", "daylight", "Dropped", "rain", "five",
                    "uploads", "GBP", "walkable", "OpenStreetMap", "778899", "categories"):
        assert private not in trip.text, private


def test_the_input_is_left_as_it_was(shape):
    before = copy.deepcopy(shape)
    build_copy(*shape, include_stay=False)
    assert shape == before


def test_both_shapes_come_out_as_one(shape):
    trip = build_copy(*shape, include_stay=True)
    assert trip.plan["schema_version"] == 2
    day = trip.plan["days"][0]
    # The first engine counted days from 1.
    assert (day["day_index"], day["date"]) == (0, "2026-07-01")
    stay, hop, castle = day["legs"][:3]
    assert stay == {"kind": "stay", "name": STAY["name"], "lat": STAY["lat"],
                    "lon": STAY["lon"], "arrival_hhmm": "09:00", "departure_hhmm": "09:00",
                    **({"duration_minutes": 0} if "duration_minutes" in stay else {"place_id": 101})}
    assert (hop["kind"], hop["distance_km"], hop["duration_minutes"], hop["mode"]) == (
        "travel", 2.31, 17, "driving")
    assert (castle["kind"], castle["name"], castle["lat"], castle["lon"], castle["place_id"]) == (
        "spot", CASTLE["name"], CASTLE["lat"], CASTLE["lon"], 202)
    assert castle["duration_minutes"] in (120, 135)
    assert (trip.start_date, trip.end_date) == ("2026-07-01", "2026-07-01")
    assert trip.place_ids == (202, 203)


def test_themes_and_meals_come_across():
    assert build_copy(_v2_plan(), None, include_stay=True).plan["days"][0]["theme"] == "Old Town"
    dinner = _legs(build_copy(_v1_plan(), None, include_stay=True))[6]
    assert dinner["meal"] == "dinner"
    assert "meal" not in _one({"kind": "meal", "meal": "halal lunch"})
    assert "meal" not in _one({"kind": "spot", "meal": "lunch"})


def test_the_text_is_the_copy():
    trip = build_copy(_v2_plan(), _v2_request(), include_stay=True)
    assert json.loads(trip.text) == {"plan": trip.plan, "payload": trip.payload}


def test_the_rebuild_request():
    trip = build_copy(_v2_plan(), _v2_request(), include_stay=True)
    given = _v2_request()
    assert trip.payload == {k: given[k] for k in REQUEST_KEYS}


def test_an_old_request_cannot_be_rebuilt():
    """It names no area, only the stay it was planned around."""
    assert build_copy(_v1_plan(), _v1_request(), include_stay=True).payload is None
    assert build_copy(_v2_plan(), None, include_stay=True).payload is None
    assert build_copy(_v2_plan(), {}, include_stay=True).payload is None


def test_the_travel_mode_comes_from_the_plan_then_the_request():
    mode = lambda plan, payload: build_copy(
        plan, payload, include_stay=True).plan.get("summary")
    assert mode(_v2_plan(), {"travel_mode": "walking"}) == {"travel_mode": "driving"}
    assert mode(_v1_plan(), _v1_request()) == {"travel_mode": "transit"}
    assert mode(_v1_plan(), None) is None


def test_the_words_match_the_planner():
    """Copies, because this package imports nothing outside itself."""
    assert set(shared_trip.TRAVEL_MODES) == set(requirements.TRAVEL_MODES)
    assert set(shared_trip.PACES) == set(requirements._PACE_VALUES)
    assert shared_trip.MAX_DAYS == requirements.MAX_TRIP_DAYS


def test_every_kind_of_leg_the_planner_writes_can_be_shared():
    """A leg of an unknown kind is refused, so a new one has to be added here
    before trips that use it can be shared."""
    source = Path(shared_trip.__file__).parents[1] / "itinerary" / "scheduling.py"
    written = {kw.value.value for node in ast.walk(ast.parse(source.read_text(encoding="utf-8")))
               if isinstance(node, ast.Call) and getattr(node.func, "id", "") == "Leg"
               for kw in node.keywords if kw.arg == "kind"}
    assert written and written <= set(shared_trip.KINDS)


# --------------------------------------------------------------------------
# the hidden stay
# --------------------------------------------------------------------------

def test_a_hidden_stay_is_nowhere_in_the_text(shape):
    trip = build_copy(*shape, include_stay=False)
    _assert_stay_hidden(trip)
    legs = _legs(trip)
    assert legs[0] == {"kind": "stay"}
    assert legs[-1] == {"kind": "stay"}
    # The rest of the trip is still there.
    assert [leg["name"] for leg in legs if leg["kind"] == "spot"] == [
        CASTLE["name"], MUSEUM["name"]]


@pytest.mark.parametrize("answer", [None, 0, 1, "true", "false", [], {"a": 1}])
def test_anything_but_true_hides_the_stay(shape, answer):
    _assert_stay_hidden(build_copy(*shape, include_stay=answer))


def test_the_legs_that_touch_it_lose_their_figures(shape):
    first, middle, last = [leg for leg in _legs(build_copy(*shape, include_stay=False))
                           if leg["kind"] == "travel"]
    for leg in (first, last):
        # The mode too: a short hop is switched to walking, which says how near.
        assert not {"distance_km", "duration_minutes", "arrival_hhmm",
                    "departure_hhmm", "mode"} & set(leg)
    assert middle["distance_km"] and middle["duration_minutes"] and middle["mode"]


def test_the_hours_of_a_day_are_left_out_with_the_stay(shape):
    """The first arrival less the start of the day is the journey nobody may
    see, and every later time is only that plus what the copy does show."""
    trip = build_copy(*shape, include_stay=False)
    assert "_hhmm" not in trip.text and "day_windows" not in trip.text
    assert "_hhmm" in build_copy(*shape, include_stay=True).text


def test_lengths_are_rounded_with_the_stay_hidden():
    """A day is filled up to its last hour, so exact lengths would add up to
    the length of the hidden journeys."""
    plan = _v2_plan()
    legs = plan["days"][0]["legs"]
    legs[2]["duration_minutes"], legs[4]["duration_minutes"] = 127, 5
    legs[5]["duration_minutes"] = 0
    legs.insert(6, _leg("break", {**MUSEUM, "name": "Break at the museum"}, minutes=22))
    legs.insert(7, _leg("free", {**MUSEUM, "name": "Free time"}, minutes=47))
    out = _legs(build_copy(plan, _v2_request(), include_stay=False))
    assert [leg.get("duration_minutes") for leg in out[2:8]] == [120, 8, 15, 0, 15, None]
    shown = _legs(build_copy(plan, _v2_request(), include_stay=True))
    assert [leg["duration_minutes"] for leg in shown[2:8]] == [127, 8, 5, 0, 22, 47]


@pytest.mark.parametrize("include_stay", [True, False])
def test_a_walker_who_needs_short_walks_is_not_given_away(include_stay):
    """The planner puts a long hop of a walking trip on transit for nobody
    but them."""
    plan, payload = _v2_plan(), {**_v2_request(), "travel_mode": "walking"}
    plan["summary"]["travel_mode"] = "walking"
    hops = [leg for leg in plan["days"][0]["legs"] if leg["kind"] == "travel"]
    for hop in hops:
        hop["mode"] = "walking"
    assert "transit" not in build_copy(plan, payload, include_stay=include_stay).text
    hops[1]["mode"] = "transit"
    trip = build_copy(plan, payload, include_stay=include_stay)
    assert "walking" not in trip.text
    assert trip.plan["summary"] == {"travel_mode": "transit"}
    assert trip.payload["travel_mode"] == "transit"


def test_dinner_at_the_stay_says_only_that_it_is_dinner():
    """The first engine ate where the traveller sleeps."""
    assert _legs(build_copy(_v1_plan(), _v1_request(), include_stay=False))[6] == {
        "kind": "meal", "meal": "dinner", "duration_minutes": 60}


def test_a_meal_before_setting_out_is_beside_the_stay():
    """The planner takes the nearest place to eat to wherever the traveller
    is, so before the first journey that is the one nearest the stay."""
    plan = _v2_plan()
    plan["days"][0]["legs"][1:1] = [
        _leg("meal", {"name": "Cafe Next Door", "lat": 55.9531, "lon": -3.1901}, "12:00", "13:00"),
        _leg("free", {"name": "Free time", "lat": 55.9531, "lon": -3.1901}, "13:00", "13:30", 30)]
    trip = build_copy(plan, _v2_request(), include_stay=False)
    assert _legs(trip)[1:3] == [{"kind": "meal", "duration_minutes": 60},
                                {"kind": "free"}]
    assert "distance_km" not in _legs(trip)[3]


def test_totals_that_include_the_hidden_legs_are_left_out(shape):
    trip = build_copy(*shape, include_stay=False)
    assert "total" not in trip.text


def test_a_spot_moved_in_beside_the_stay():
    """Moving a spot to another day puts it after the way back, until the trip
    is rebuilt. The journey that ends at the stay is still the one before."""
    plan = _v1_plan()
    legs = plan["days"][0]["legs"]
    del legs[6]
    legs.insert(6, {"type": "spot", "name": "Zoo", "latitude": 55.942, "longitude": -3.269,
                    "place_id": 7})
    out = _legs(build_copy(plan, _v1_request(), include_stay=False))
    assert out[5] == {"kind": "travel"}
    assert (out[6]["name"], out[6]["place_id"]) == ("Zoo", 7)


def test_a_spot_that_is_the_stay_is_not_named():
    plan = _v2_plan()
    legs = plan["days"][0]["legs"]
    # Two stops at the stay itself: by position, then by its place id.
    legs[4].update(name="Palm Court", lat=STAY["lat"] + 0.00001, lon=STAY["lon"], place_id=55)
    trip = build_copy(plan, _v2_request(), include_stay=False)
    out = _legs(trip)[4]
    assert out == {"kind": "spot", "duration_minutes": 75}
    assert _legs(trip)[3] == {"kind": "travel"}     # the way there
    assert 55 not in trip.place_ids

    old = _v1_plan()
    old["days"][0]["legs"][4]["place_id"] = 101
    trip = build_copy(old, _v1_request(), include_stay=False)
    assert "place_id" not in _legs(trip)[4]
    assert trip.place_ids == (202,)


@pytest.mark.parametrize("theme", [
    "Breakfast at The Balmoral", "THE  BALMORAL morning", "the bal\u200dmoral",
    "Near 1 Princes Street", "The Bálmoral", "Around 55.95277, -3.18964",
    "Breakfast at Balmoral", "Balmoral Hotel", "TheBalmoral",
])
def test_the_stay_in_a_theme(theme):
    plan = _v2_plan()
    plan["days"][0]["theme"] = theme
    trip = build_copy(plan, _v2_request(), include_stay=False)
    assert "theme" not in trip.plan["days"][0]
    assert "theme" in build_copy(plan, _v2_request(), include_stay=True).plan["days"][0]


def test_every_stay_of_a_trip_that_moves_is_hidden():
    plan, payload = _v2_plan(), _v2_request()
    second = {"name": "Skye Bothy, Uig", "lat": 57.5871234, "lon": -6.3569876}
    other = _v2_plan()["days"][0]
    other.update(day_index=1, date="2026-07-02", theme="Skye Bothy evening")
    other["legs"][-1].update(second)
    other["legs"][-2].update(second, name=f"Travel to {second['name']}")
    plan["days"].append(other)
    trip = build_copy(plan, payload, include_stay=False)
    _assert_stay_hidden(trip)
    for giveaway in ("Bothy", "Uig", "57.58", "6.356"):
        assert giveaway not in trip.text


def test_a_stay_known_only_from_the_request():
    """A day without its stay legs still has journeys to and from it."""
    plan = _v2_plan()
    legs = plan["days"][0]["legs"]
    legs[:] = legs[2:-1]
    trip = build_copy(plan, _v2_request(), include_stay=False)
    _assert_stay_hidden(trip)
    assert _legs(trip)[-1] == {"kind": "travel"}


def test_a_journey_to_somewhere_named_like_the_stay():
    """Leith is where they sleep; Leith Walk and the Water of Leith are not.
    The names go, the journeys between them stay."""
    plan, payload = _v2_plan(), _v2_request()
    leith = {"name": "Leith, City of Edinburgh", "lat": 55.9755, "lon": -3.1665}
    payload.update(start_location=leith, end_location=leith, day_locations=[None])
    legs = plan["days"][0]["legs"]
    legs[0].update(leith)
    legs[6].update(leith, name=f"Travel to {leith['name']}")
    legs[7].update(leith)
    for i, name in ((3, "Travel to Water of Leith"), (4, "Water of Leith")):
        legs[i]["name"] = name
    trip = build_copy(plan, payload, include_stay=False)
    assert "Leith" not in trip.text
    assert _legs(trip)[3]["distance_km"] == 1.12
    # Nor where the unnamed one is: "Balmoral Spa" would be next door.
    assert _legs(trip)[4] == {"kind": "spot", "duration_minutes": 75}
    assert "lat" not in _legs(trip)[3]


def test_a_place_id_goes_with_a_name_that_names_the_stay():
    """Anybody can look a place up by its id, and read there the very name that
    was left out. Without a name there is none to judge, so the id goes too."""
    for name in ("Balmoral Clock Tower", "", None):
        plan = _v2_plan()
        plan["days"][0]["legs"][4]["name"] = name
        trip = build_copy(plan, _v2_request(), include_stay=False)
        assert set(_legs(trip)[4]) == {"kind", "duration_minutes"}
        assert trip.place_ids == (202,)
        shown = build_copy(plan, _v2_request(), include_stay=True)
        assert shown.place_ids == (202, 203)
    # One that was left out for reading as rude says nothing of the stay.
    trip = build_copy(_v2_plan(), _v2_request(), include_stay=False,
                      unfit=lambda name: name == MUSEUM["name"])
    assert "name" not in _legs(trip)[4]
    assert trip.place_ids == (202, 203)


def test_a_journey_to_the_stay_with_no_position():
    plan = _v2_plan()
    legs = plan["days"][0]["legs"]
    del legs[7]
    for key in ("lat", "lon"):
        del legs[6][key]
    legs.append(_leg("spot", CASTLE, "15:00", "16:00", place_id=202))
    assert _legs(build_copy(plan, _v2_request(), include_stay=False))[6] == {"kind": "travel"}


def test_a_stop_at_the_stay_with_no_stay_leg():
    """Back to the room at midday and out again: only the journeys say so."""
    plan = _v2_plan()
    plan["days"][0]["legs"] = [
        _leg("spot", CASTLE, place_id=202), _hop(STAY, "11:00", "11:20", 20, 2.4),
        _leg("meal", {"name": "Cafe Next Door", "lat": 55.9531, "lon": -3.1901}),
        _hop(MUSEUM, "12:00", "12:15", 15, 1.9), _leg("spot", MUSEUM, place_id=203)]
    assert _legs(build_copy(plan, _v2_request(), include_stay=False))[1:4] == [
        {"kind": "travel"}, {"kind": "meal", "duration_minutes": 60},
        {"kind": "travel", "name": f"Travel to {MUSEUM['name']}",
         "lat": MUSEUM["lat"], "lon": MUSEUM["lon"]}]


def test_a_day_that_opens_or_closes_with_a_journey():
    """The older engine's journeys do not say where they lead, so one at the
    edge of a day is taken to be from or to the stay."""
    plan = _v1_plan()
    plan["days"][0]["legs"] = plan["days"][0]["legs"][1:6]
    legs = _legs(build_copy(plan, None, include_stay=False))
    assert (legs[0], legs[-1]) == ({"kind": "travel"}, {"kind": "travel"})
    assert legs[2]["distance_km"] == 0.4


@pytest.mark.parametrize("key", ["day_locations", "day_plans"])
@pytest.mark.parametrize("side", ["start", "end"])
def test_a_stay_of_one_day_known_only_from_the_request(key, side):
    plan = {"days": [{"theme": "Bothy by the sea", "legs": []}]}
    payload = {key: [None, {side: {"name": "Bothy", "lat": 57.5, "lon": -6.3}}]}
    assert "theme" not in build_copy(plan, payload, include_stay=False).plan["days"][0]


def test_a_short_name_is_not_found_inside_a_word():
    plan, payload = _v2_plan(), _v2_request()
    ritz = {"name": "Ritz", "lat": STAY["lat"], "lon": STAY["lon"]}
    for leg in (0, 6, 7):
        plan["days"][0]["legs"][leg].update(ritz)
    payload.update(start_location=ritz, end_location=ritz, day_locations=[None])
    plan["days"][0]["theme"] = "St Moritz"
    assert build_copy(plan, payload, include_stay=False).plan["days"][0]["theme"] == "St Moritz"
    plan["days"][0]["theme"] = "Tea at the Ritz"
    assert "theme" not in build_copy(plan, payload, include_stay=False).plan["days"][0]


@pytest.mark.parametrize("name, theme, shown", [
    ("12, Rose Street", "Lunch on 12 Rose Street", False),
    ("12, Rose Street", "12 bridges", True),
    # The app keeps two parts of an address, often the name and the number.
    ("Skye Lodge, 1", "Day 1 in town", True),
    ("Skye Lodge, 1", "Skye Lodge garden", False),
    ("Lodge, Uig, IV51 9XX", "Near iv51 9xx", False),
    ("Lodge, Uig, IV51 9XX", "Uig bay", True),
    ("(55.95, -3.19)", "3 19 5", True),
    ("東京ホテル", "朝の東京ホテル前", False),
    ("Balmoral Hotel", "Tea at The Balmoral", False),
    ("Hotel Balmoral", "Tea at The Balmoral", False),
    ("The Savoy", "Savoy breakfast", False),
    # Too ordinary a word to hide wherever it occurs.
    ("Royal Hotel", "Royal Mile", True),
    ("The Hotel", "Hotel row", True),
    ("Rosa Flat - 14 Rose St", "Rosa Flat", False),
    ("Rosa Flat / 14 Rose St", "Around 14 Rose St", False),
    ("Marks-Spencer House", "Marks and more", True),
    ("McDonald's Inn", "McDonalds Inn", False),
    ("McDonalds Inn", "McDonald\u2019s Inn", False),
    ("4 Rose Street", "14 Rose Street", True),
    ("4 Rose Street", "To 4 Rose Street", False),
])
def test_the_parts_of_an_address(name, theme, shown):
    plan = {"days": [{"theme": theme, "legs": [{"kind": "stay", "name": name}]}]}
    day = build_copy(plan, None, include_stay=False).plan["days"][0]
    assert ("theme" in day) is shown


def test_placeholder_names_hide_nothing_else():
    plan, payload = _v2_plan(), _v2_request()
    base = {"name": "Base", "lat": STAY["lat"], "lon": STAY["lon"]}
    payload.update(start_location=base, end_location=base, day_locations=[None])
    for leg in (0, 7):
        plan["days"][0]["legs"][leg].update(base)
    plan["days"][0]["legs"][6]["name"] = "Travel to Base"
    plan["days"][0]["theme"] = "Base of Arthur's Seat"
    trip = build_copy(plan, payload, include_stay=False)
    assert trip.plan["days"][0]["theme"] == "Base of Arthur's Seat"
    assert "55.95276" not in trip.text


# --------------------------------------------------------------------------
# the area, when the stay is hidden
# --------------------------------------------------------------------------

def _based_on_the_area(name, area):
    """A trip nobody gave a stay for: it starts from the area's own point."""
    plan, payload = _v2_plan(), _v2_request()
    payload["area"] = area
    for key in ("start_location", "end_location", "day_locations"):
        del payload[key]
    here = {"lat": area["lat"], "lon": area["lon"]}
    legs = plan["days"][0]["legs"]
    legs[0].update(here, name=f"{name} (start)")
    legs[6].update(here, name=f"Travel to {name} (end)")
    legs[7].update(here, name=f"{name} (end)")
    return plan, payload


def test_a_city_is_passed_on_without_the_point_the_trip_starts_from():
    area = _v2_request()["area"]
    trip = build_copy(*_based_on_the_area("Edinburgh", area), include_stay=False)
    assert trip.payload["area"] == {k: area[k] for k in ("name", "osm_type", "osm_id", "bbox")}
    assert "55.95334" not in trip.text
    # The city's name is no secret, so what is called after it keeps its name.
    assert _legs(trip)[2]["name"] == "Edinburgh Castle"


@pytest.mark.parametrize("osm_type, bbox", [
    ("way", [55.95265, 55.95288, -3.18990, -3.18938]),       # the building
    ("node", [55.9527681, 55.9527681, -3.1896412, -3.1896412]),
    ("relation", [55.95265, 55.95288, -3.18990, -3.18938]),
])
def test_an_address_searched_as_the_area_is_not_passed_on(osm_type, bbox):
    area = {"name": "The Balmoral, 1 Princes Street, Edinburgh", "osm_type": osm_type,
            "osm_id": 5, "bbox": bbox, "lat": STAY["lat"], "lon": STAY["lon"]}
    plan, payload = _based_on_the_area("The Balmoral", area)
    trip = build_copy(plan, payload, include_stay=False)
    assert trip.payload is None
    _assert_stay_hidden(trip)
    assert build_copy(plan, payload, include_stay=True).payload["area"] == area


@pytest.mark.parametrize("osm_type, passed", [("way", True), ("node", False)])
def test_a_small_town_is_a_region_when_its_outline_says_so(osm_type, passed):
    """A node has no outline: the box the search gives it is made up."""
    area = {"name": "Portree, Isle of Skye", "osm_type": osm_type, "osm_id": 5,
            "bbox": [57.40, 57.43, -6.22, -6.17], "lat": 57.4125, "lon": -6.1964}
    plan, payload = _based_on_the_area("Portree", area)
    plan["days"][0]["theme"] = "Portree"
    trip = build_copy(plan, payload, include_stay=False)
    assert (trip.payload is not None) is passed
    assert ("theme" in trip.plan["days"][0]) is passed


def test_an_area_named_after_the_stay():
    """An edited old trip was sent with the stay's name as its area, and no
    map id. That is no area at all."""
    payload = _v2_request()
    payload["area"] = {"name": STAY["name"], "osm_type": None, "osm_id": None, "bbox": None}
    trip = build_copy(_v2_plan(), payload, include_stay=False)
    assert trip.payload is None
    _assert_stay_hidden(trip)


def test_a_title_can_be_checked_too():
    """The app's own title for a trip is "Trip · <the stay>"."""
    plan, payload = _v2_plan(), _v2_request()
    assert reveals_stay("Trip · The Balmoral", plan, payload)
    assert reveals_stay("Trip · Balmoral", plan, payload)
    assert not reveals_stay("Trip · City of Edinburgh", plan, payload)
    assert not reveals_stay(None, plan, payload)


def test_a_plan_the_planner_really_built():
    payload = _v2_request()
    payload["day_windows"] = [["12:00", "21:00"], ["09:00", "21:00"]]
    payload["end_date"] = "2026-07-02"
    del payload["day_locations"], payload["avoid_ids"]
    rows = [{"id": 200 + i, "name": p["name"], "lat": p["lat"], "lon": p["lon"],
             "categories": ["Castle"], "rating": 4.5, "num_ratings": 10, "status": "approved"}
            for i, p in enumerate((CASTLE, MUSEUM))]
    venue = {"name": "Cafe Next Door", "lat": 55.9531, "lon": -3.1901}
    plan = dataclasses.asdict(plan_trip(
        requirements.build_requirements(payload), rows, {}, {},
        venue_fn=lambda lat, lon: [venue]))
    assert "Balmoral" in json.dumps(plan)
    trip = build_copy(plan, payload, include_stay=False)
    _check_keys(trip)
    _assert_stay_hidden(trip)
    assert set(trip.place_ids) == {200, 201}
    assert len(trip.plan["days"]) == 2


# --------------------------------------------------------------------------
# hostile input
# --------------------------------------------------------------------------

NOT_NUMBERS = [None, True, False, "NaN", "1.5", float("nan"), float("inf"), float("-inf"),
               10 ** 400, -(10 ** 400), [], {}, [1.0], {"a": float("nan")}]


@pytest.mark.parametrize("bad", NOT_NUMBERS)
def test_a_figure_that_is_not_one_is_missing_not_zero(bad):
    leg = _one({"kind": "travel", "name": "Hop", "lat": bad, "lon": 1.0, "distance_km": bad,
                "duration_minutes": bad, "place_id": bad})
    assert leg == {"kind": "travel", "name": "Hop"}


def test_a_real_zero_is_kept():
    leg = _one({"kind": "travel", "distance_km": 0, "duration_minutes": 0})
    assert leg == {"kind": "travel", "distance_km": 0, "duration_minutes": 0}


@pytest.mark.parametrize("key, bad", [
    ("distance_km", -1), ("duration_minutes", -5), ("duration_minutes", 10 ** 9),
    ("lat", 90.1), ("lon", -180.5), ("place_id", 0), ("place_id", -12), ("place_id", 2 ** 31),
    ("arrival_hhmm", "25:00"), ("arrival_hhmm", "9 am"), ("arrival_hhmm", 900),
    ("arrival_hhmm", "09:00\n"), ("arrival_hhmm", "٠٩:٠٠"), ("mode", "rocket"), ("mode", ["bus"]),
])
def test_a_value_out_of_range_is_dropped(key, bad):
    good = {"kind": "travel", "lat": 1.0, "lon": 2.0, "distance_km": 3.0, "duration_minutes": 4,
            "place_id": 5, "arrival_hhmm": "09:00", "mode": "walking"}
    out = _one({**good, key: bad})
    expected = {k: v for k, v in good.items() if k != key}
    if key in ("lat", "lon"):       # half a position is none
        expected = {k: v for k, v in expected.items() if k not in ("lat", "lon")}
    assert out == expected


@pytest.mark.parametrize("plan", [
    None, [], "plan", 3, {}, {"days": None}, {"days": {}}, {"days": []}, {"days": [None]},
    {"days": ["x"]}, {"days": [{"legs": {}}]}, {"days": [{"legs": "x"}]},
    {"days": [{"legs": [None]}]}, {"days": [{"legs": [[]]}]}, {"days": [{"legs": [{}]}]},
    {"days": [{"legs": [{"kind": "teleport"}]}]}, {"days": [{"legs": [{"kind": ["spot"]}]}]},
    {"days": [{"legs": [{"kind": "spot", "type": "stay"}]}]},
    {"days": [{"legs": []}] * 31},
    {"days": [{"legs": [{"kind": "spot"}] * 61}]},
])
@pytest.mark.parametrize("include_stay", [True, False])
def test_a_plan_that_is_not_one_is_refused(plan, include_stay):
    with pytest.raises(TripError):
        build_copy(plan, None, include_stay=include_stay)


def test_a_refusal_is_a_value_error():
    assert issubclass(TripError, ValueError)


@pytest.mark.parametrize("payload", ["x", 3, [], True])
def test_a_request_that_is_not_one_is_refused(payload):
    with pytest.raises(TripError):
        build_copy(_v2_plan(), payload, include_stay=False)


def test_the_largest_trip_allowed():
    plan = {"days": [{"legs": [{"kind": "spot"}] * 60}] * 30}
    assert len(build_copy(plan, None, include_stay=True).plan["days"]) == 30


def test_a_month_packed_with_long_names_fits():
    """Thirty days of what the planner calls packed, in a script that takes
    three bytes a letter."""
    here = {"lat": 9.9312328, "lon": 76.2673041, "duration_minutes": 95,
            "arrival_hhmm": "09:07", "departure_hhmm": "10:42"}
    name = "\u0d15\u0d4a\u0d1a\u0d4d\u0d1a\u0d3f " * 5
    hop = {**here, "kind": "travel", "name": name, "mode": "walking",
           "distance_km": 1.37}
    spot = {**here, "kind": "spot", "name": name, "place_id": 123456}
    plan = {"days": [{"legs": [hop, spot] * 10}] * 30}
    copy = build_copy(plan, None, include_stay=True)
    assert len(copy.text.encode()) < shared_trip.MAX_BYTES


def test_a_copy_over_the_limit_is_refused():
    leg = {"kind": "spot", "name": "\U0001f3f0" * 500}
    with pytest.raises(TripError):
        build_copy({"days": [{"legs": [leg] * 60}] * 30}, None, include_stay=True)


def test_text_is_clipped_and_cleaned():
    assert len(_one({"kind": "spot", "name": "x" * 100_000})["name"]) == shared_trip.TEXT_MAX
    assert _one({"kind": "spot", "name": "Skye\nMay\x00\ud800\u202e!"})["name"] == "Skye May!"
    # A Malayalam spelling and a family emoji need their joiners.
    for kept in ("\u0d28\u0d4d\u200d", "\U0001f468\u200d\U0001f469"):
        assert _one({"kind": "spot", "name": f"{kept}!"})["name"] == f"{kept}!"
    for nothing in ("", "  \n", "\u200b\u200d", "\ud800", 5, None, ["x"], {"en": "x"}):
        assert "name" not in _one({"kind": "spot", "name": nothing})


def test_the_stay_is_found_before_the_text_is_clipped():
    plan = _v2_plan()
    plan["days"][0]["theme"] = "x" * (shared_trip.TEXT_MAX - 8) + " The Balmoral"
    assert "theme" not in build_copy(plan, _v2_request(), include_stay=False).plan["days"][0]


@pytest.mark.parametrize("bad", ["2026-02-30", "20260701", "2026-07-01T00:00", "", None, 5,
                                 "2026-W27-3", "٢٠٢٦-٠٧-٠١"])
def test_a_date_that_is_not_one_is_missing(bad):
    trip = build_copy({"days": [{"date": bad, "legs": []}]}, None, include_stay=True)
    assert "date" not in trip.plan["days"][0]
    assert trip.start_date is None and trip.end_date is None


@pytest.mark.parametrize("dates", [
    ["2026-07-02", "2026-07-01"], ["2026-07-01", "2026-07-01"]])
def test_dates_out_of_order_or_repeated_are_not_believed(dates):
    trip = build_copy({"days": [{"date": d} for d in dates]}, None, include_stay=True)
    assert trip.plan["days"] == [{"day_index": 0, "legs": []}, {"day_index": 1, "legs": []}]
    assert trip.start_date is None


def test_repeated_day_numbers_are_counted_again():
    trip = build_copy({"days": [{"day_index": 4}, {"day_index": 4}, {"day_index": "x"}]},
                      None, include_stay=True)
    assert [d["day_index"] for d in trip.plan["days"]] == [0, 1, 2]


@pytest.mark.parametrize("change", [
    {"area": None}, {"area": "Edinburgh"}, {"area": {}}, {"start_date": "soon"},
    {"end_date": None}, {"end_date": "2026-06-30"}, {"end_date": "2026-07-31"},
])
def test_a_request_that_could_not_be_planned_is_left_out(change):
    trip = build_copy(_v2_plan(), {**_v2_request(), **change}, include_stay=True)
    assert trip.payload is None


@pytest.mark.parametrize("key, bad", [
    ("name", ""), ("name", 5), ("osm_type", "planet"), ("osm_type", None), ("osm_id", True),
    ("osm_id", "1"), ("osm_id", -1), ("osm_id", 10 ** 30), ("bbox", None), ("bbox", [1, 2, 3]),
    ("bbox", [1, 2, 3, float("nan")]), ("bbox", [2, 1, 3, 4]), ("bbox", [1, 2, 3, True]),
    ("bbox", [1, 2, 3, 400]), ("bbox", "1234"),
])
def test_an_area_the_planner_would_refuse(key, bad):
    payload = _v2_request()
    payload["area"][key] = bad
    assert build_copy(_v2_plan(), payload, include_stay=True).payload is None


@pytest.mark.parametrize("key, bad", [
    ("day_windows", [["18:00", "09:00"]]), ("day_windows", [["9", "10"]]),
    ("day_windows", "09:00"), ("day_windows", [["09:00", "18:00", "x"]]), ("day_windows", []),
    ("day_windows", [None]), ("day_windows", ["ab"]),
    ("pace", "frantic"), ("pace", 1), ("travel_mode", "rocket"), ("include_meals", "yes"),
    ("include_meals", 1),
])
def test_an_answer_that_is_not_one_is_left_out(key, bad):
    trip = build_copy(_v2_plan(), {**_v2_request(), key: bad}, include_stay=True)
    assert key not in trip.payload


def test_one_wrong_window_drops_them_all():
    """Without it, the next day's hours would move onto its day."""
    payload = {**_v2_request(), "end_date": "2026-07-02",
               "day_windows": [["09:00", None], ["10:00", "18:00"]]}
    assert "day_windows" not in build_copy(_v2_plan(), payload, include_stay=True).payload


def test_more_windows_than_days():
    payload = {**_v2_request(), "day_windows": [["9:00", "18:00"]] * 5000}
    assert build_copy(_v2_plan(), payload, include_stay=True).payload["day_windows"] == [
        ["09:00", "18:00"]]


def _deep(n=100_000):
    value = {}
    for _ in range(n):
        value = {"legs": [value]}
    return value


def test_very_deep_nesting_is_never_followed():
    deep = _deep()
    plan = {"days": [{"date": deep, "theme": deep, "weather": deep, "legs": [
        {"kind": "spot", "name": deep, "lat": deep, "lon": deep, "reasons": deep}]}],
        "summary": {"travel_mode": deep}}
    payload = {"area": deep, "start_location": deep, "day_locations": [deep], "party": deep}
    trip = build_copy(plan, payload, include_stay=False)
    assert trip.plan["days"] == [{"day_index": 0, "legs": [{"kind": "spot"}]}]


WRONG = [None, True, 0, -1, 10 ** 400, 1.5, float("nan"), float("inf"), "", "NaN", "\ud800",
         [], [None], {}, {"name": 5}]


@pytest.mark.parametrize("include_stay", [True, False])
def test_a_wrong_type_anywhere_is_refused_or_dropped(shape, include_stay):
    """Every value in both inputs, at every depth, swapped for each of WRONG."""
    def places(value, path=()):
        if path:
            yield path
        items = value.items() if isinstance(value, dict) else (
            enumerate(value) if isinstance(value, list) else ())
        for key, inner in list(items):
            yield from places(inner, path + (key,))

    for which in (0, 1):
        for path in places(shape[which]):
            for wrong in WRONG:
                both = list(copy.deepcopy(shape))
                node = both[which]
                for key in path[:-1]:
                    node = node[key]
                node[path[-1]] = wrong
                try:
                    trip = build_copy(*both, include_stay=include_stay)
                except TripError:
                    continue
                _check_keys(trip)
                json.loads(trip.text.encode("utf-8"), parse_constant=pytest.fail)


@pytest.mark.parametrize("filler", [
    "x " * 200,
    "\ufdfa" * 400,         # one character that reads as eighteen
    "5.123 " * 66,          # numbers, each looked up among the positions
    "1a," * 130,            # parts, each a name of its own
])
@pytest.mark.parametrize("stays", [60, 199, 499])
def test_a_trip_made_to_be_slow(filler, stays):
    """The server has one process, so nobody else is served meanwhile."""
    days, left = [], stays
    for d in range(30):
        legs = []
        for i in range(60):
            left -= 1
            legs.append({"kind": "stay" if left >= 0 else "spot", "lat": 50 + left / 100,
                         "lon": d, "name": f"q{left}z zz" if left >= 0 else filler})
        days.append({"theme": filler, "legs": legs})
    started = time.process_time()
    # Refused at once for that many stays, and maybe at the end for its size.
    with contextlib.suppress(TripError):
        build_copy({"days": days}, None, include_stay=False)
        assert stays <= shared_trip._MOST_STAYS
    # Two and a half at worst, and nearly twice that on a computer that is busy
    # with something else. What this is here to find takes minutes.
    assert time.process_time() - started < 10
