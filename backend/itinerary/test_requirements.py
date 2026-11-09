"""Spec for itinerary/requirements.py -- raw trip ask -> TripRequirements (Task C1, RED).

This module does not implement anything; it is the executable spec that
itinerary/requirements.py must satisfy. It is written and run BEFORE
requirements.py exists, so collecting it currently fails on import -- that
failure is the expected "RED" state of this task.

--------------------------------------------------------------------------
Spec: itinerary/requirements.py must expose

    class RequirementsError(ValueError): ...

    build_requirements(payload: dict) -> TripRequirements

        payload is the raw dict the app sends. See the module docstring in
        requirements.py for the full field list; this file exercises every
        normalization rule and every raise condition called out in the task.

These tests are hermetic: pure dict-in/dataclass-out, no network, no DB, no
FastAPI/Pydantic. Assertions target behaviour and message content (e.g. "the
message names the offending id"), never incidental formatting.
--------------------------------------------------------------------------
"""

import pytest

# This import is the RED failure: itinerary/requirements.py does not exist yet.
from itinerary.requirements import RequirementsError, build_requirements
from itinerary.types import TripRequirements


VALID_AREA = {
    "name": "Kyoto, Japan",
    "osm_type": "relation",
    "osm_id": 123456,
    "bbox": (34.9, 35.1, 135.6, 135.9),
}


def _payload(**overrides):
    # Minimal valid payload plus whatever the caller wants to override/add.
    base = {
        "area": VALID_AREA,
        "start_date": "2026-09-01",
        "end_date": "2026-09-03",
    }
    base.update(overrides)
    return base


# --------------------------------------------------------------------------
# Minimal valid payload -> sensible defaults
# --------------------------------------------------------------------------

class TestMinimalPayload:
    def test_returns_trip_requirements(self):
        result = build_requirements(_payload())
        assert isinstance(result, TripRequirements)

    def test_area_round_trips(self):
        result = build_requirements(_payload())
        assert result.area.name == "Kyoto, Japan"
        assert result.area.osm_type == "relation"
        assert result.area.osm_id == 123456
        assert result.area.bbox == (34.9, 35.1, 135.6, 135.9)

    def test_dates_round_trip(self):
        result = build_requirements(_payload())
        assert result.start_date == "2026-09-01"
        assert result.end_date == "2026-09-03"

    def test_default_day_windows_cover_every_day_09_to_18(self):
        # 2026-09-01 .. 2026-09-03 inclusive is 3 days.
        result = build_requirements(_payload())
        assert result.day_windows == [("09:00", "18:00")] * 3

    def test_default_pace_travel_mode_budget(self):
        result = build_requirements(_payload())
        assert result.pace == "relaxed"
        assert result.travel_mode == "driving"
        assert result.budget_level == "medium"

    def test_default_lists_are_empty(self):
        result = build_requirements(_payload())
        assert result.interests == []
        assert result.mobility_needs == []
        assert result.dietary_needs == []
        assert result.must_see_ids == []
        assert result.avoid_ids == []

    def test_default_include_meals_true(self):
        result = build_requirements(_payload())
        assert result.include_meals is True

    def test_default_free_time_ratio_and_buffer(self):
        result = build_requirements(_payload())
        assert result.free_time_ratio == 0.0
        assert result.extra_buffer_minutes == 0

    def test_default_start_end_location_empty(self):
        result = build_requirements(_payload())
        assert result.start_location == {}
        assert result.end_location == {}


# --------------------------------------------------------------------------
# area validation
# --------------------------------------------------------------------------

class TestAreaValidation:
    def test_missing_area_raises(self):
        payload = _payload()
        del payload["area"]
        with pytest.raises(RequirementsError, match="area"):
            build_requirements(payload)

    def test_none_area_raises(self):
        with pytest.raises(RequirementsError, match="area"):
            build_requirements(_payload(area=None))

    def test_area_not_a_dict_raises(self):
        with pytest.raises(RequirementsError, match="area"):
            build_requirements(_payload(area="Kyoto"))

    @pytest.mark.parametrize("missing_key", ["name", "osm_type", "osm_id", "bbox"])
    def test_area_missing_required_key_raises(self, missing_key):
        area = dict(VALID_AREA)
        del area[missing_key]
        with pytest.raises(RequirementsError, match="area"):
            build_requirements(_payload(area=area))

    def test_area_bbox_wrong_length_raises(self):
        area = dict(VALID_AREA, bbox=(1.0, 2.0, 3.0))
        with pytest.raises(RequirementsError, match="area"):
            build_requirements(_payload(area=area))

    def test_area_bbox_becomes_tuple_of_floats(self):
        area = dict(VALID_AREA, bbox=[34.9, 35.1, 135.6, 135.9])
        result = build_requirements(_payload(area=area))
        assert result.area.bbox == (34.9, 35.1, 135.6, 135.9)
        assert isinstance(result.area.bbox, tuple)

    def test_area_centre_comes_from_lat_lon(self):
        # /api/app/areas/search hands the client the geocoder's own point for
        # the area next to its bbox. It is the only real centre the planner can
        # get: the bbox midpoint of "City of Edinburgh" is 5.75 km out of town.
        area = dict(VALID_AREA, lat=35.0116, lon=135.7681)
        result = build_requirements(_payload(area=area))
        assert result.area.centre == (35.0116, 135.7681)

    def test_area_without_lat_lon_has_no_centre(self):
        # Every client before this field existed -- still a valid area.
        result = build_requirements(_payload())
        assert result.area.centre is None

    @pytest.mark.parametrize("extra", [
        {"lat": 35.0116},                   # only one half
        {"lat": None, "lon": None},
        {"lat": "35.0", "lon": "135.7"},    # strings are not coordinates
        {"lat": True, "lon": 135.7681},     # bool is an int subclass
        {"lat": float("nan"), "lon": 135.7681},
        {"lat": 35.0116, "lon": float("inf")},
        {"lat": 91.0, "lon": 135.7681},
        {"lat": 35.0116, "lon": -181.0},
        {"lat": 10**400, "lon": 135.7681},  # too big for a float -- must not raise
    ])
    def test_an_unusable_centre_is_dropped_not_raised(self, extra):
        # A bad centre costs the centre, never the trip: the planner still has
        # the bbox to fall back on.
        area = dict(VALID_AREA, **extra)
        result = build_requirements(_payload(area=area))
        assert result.area.centre is None


# --------------------------------------------------------------------------
# date validation
# --------------------------------------------------------------------------

class TestDateValidation:
    def test_missing_start_date_raises(self):
        payload = _payload()
        del payload["start_date"]
        with pytest.raises(RequirementsError, match="start_date"):
            build_requirements(payload)

    def test_missing_end_date_raises(self):
        payload = _payload()
        del payload["end_date"]
        with pytest.raises(RequirementsError, match="end_date"):
            build_requirements(payload)

    def test_non_iso_start_date_raises(self):
        with pytest.raises(RequirementsError, match="start_date"):
            build_requirements(_payload(start_date="09/01/2026"))

    def test_non_iso_end_date_raises(self):
        with pytest.raises(RequirementsError, match="end_date"):
            build_requirements(_payload(end_date="not-a-date"))

    def test_end_before_start_raises(self):
        with pytest.raises(RequirementsError, match="before"):
            build_requirements(_payload(start_date="2026-09-05", end_date="2026-09-01"))

    def test_trip_longer_than_30_days_raises(self):
        # 31-day span (Sep 1 .. Oct 1 inclusive) exceeds the sanity bound.
        with pytest.raises(RequirementsError, match="30"):
            build_requirements(_payload(start_date="2026-09-01", end_date="2026-10-01"))

    def test_trip_of_exactly_30_days_is_allowed(self):
        # Sep 1 .. Sep 30 inclusive is a 30-day trip -- the boundary itself must pass.
        result = build_requirements(_payload(start_date="2026-09-01", end_date="2026-09-30"))
        assert len(result.day_windows) == 30

    def test_single_day_trip_is_allowed(self):
        result = build_requirements(_payload(start_date="2026-09-01", end_date="2026-09-01"))
        assert result.day_windows == [("09:00", "18:00")]


# --------------------------------------------------------------------------
# day_windows
# --------------------------------------------------------------------------

class TestDayWindows:
    def test_explicit_windows_are_used_verbatim(self):
        result = build_requirements(_payload(day_windows=[["08:00", "20:00"], ["10:00", "16:00"], ["09:00", "18:00"]]))
        assert result.day_windows == [("08:00", "20:00"), ("10:00", "16:00"), ("09:00", "18:00")]

    def test_short_list_is_padded_with_default(self):
        # Trip is 3 days; only 1 window supplied -> pad remaining 2 with the default.
        result = build_requirements(_payload(day_windows=[["10:00", "14:00"]]))
        assert result.day_windows == [("10:00", "14:00"), ("09:00", "18:00"), ("09:00", "18:00")]

    def test_empty_list_defaults_every_day(self):
        result = build_requirements(_payload(day_windows=[]))
        assert result.day_windows == [("09:00", "18:00")] * 3

    def test_malformed_hhmm_raises(self):
        with pytest.raises(RequirementsError, match="day_windows"):
            build_requirements(_payload(day_windows=[["9am", "18:00"]]))

    def test_end_not_after_start_raises(self):
        with pytest.raises(RequirementsError, match="day_windows"):
            build_requirements(_payload(day_windows=[["18:00", "09:00"]]))

    def test_end_equal_start_raises(self):
        with pytest.raises(RequirementsError, match="day_windows"):
            build_requirements(_payload(day_windows=[["09:00", "09:00"]]))

    def test_window_not_a_pair_raises(self):
        with pytest.raises(RequirementsError, match="day_windows"):
            build_requirements(_payload(day_windows=[["09:00"]]))


# --------------------------------------------------------------------------
# start/end location
# --------------------------------------------------------------------------

class TestLocations:
    def test_start_location_round_trips(self):
        loc = {"name": "Kansai Airport", "lat": 34.4347, "lon": 135.2441}
        result = build_requirements(_payload(start_location=loc))
        assert result.start_location == loc

    def test_end_location_round_trips(self):
        loc = {"name": "Kyoto Station", "lat": 34.9858, "lon": 135.7588}
        result = build_requirements(_payload(end_location=loc))
        assert result.end_location == loc


# --------------------------------------------------------------------------
# day_locations -- per-day start/end override
# --------------------------------------------------------------------------

class TestDayLocations:
    def test_absent_key_pads_every_day_with_none(self):
        # The trip in _payload() spans 3 days -- every existing caller
        # omits day_locations entirely, and must keep getting a same-length
        # "no override anywhere" list.
        result = build_requirements(_payload())
        assert result.day_locations == [None, None, None]

    def test_explicit_start_and_end_override_round_trips(self):
        loc = {
            "start": {"name": "Hotel B", "lat": 35.0, "lon": 135.7},
            "end": {"lat": 35.05, "lon": 135.75},
        }
        result = build_requirements(_payload(day_locations=[None, loc, None]))
        assert result.day_locations[0] is None
        assert result.day_locations[1]["start"] == {"name": "Hotel B", "lat": 35.0, "lon": 135.7}
        assert result.day_locations[1]["end"] == {"lat": 35.05, "lon": 135.75}
        assert result.day_locations[2] is None

    def test_entry_with_only_one_side_omits_the_other_key(self):
        loc = {"end": {"lat": 1.0, "lon": 2.0}}
        result = build_requirements(_payload(day_locations=[loc]))
        assert "start" not in result.day_locations[0]
        assert result.day_locations[0]["end"] == {"lat": 1.0, "lon": 2.0}

    def test_short_list_is_padded_with_none(self):
        loc = {"start": {"lat": 1.0, "lon": 2.0}}
        result = build_requirements(_payload(day_locations=[loc]))
        assert len(result.day_locations) == 3
        assert result.day_locations[1] is None
        assert result.day_locations[2] is None

    def test_empty_entry_dict_becomes_none(self):
        # No "start"/"end" key at all -- equivalent to no override.
        result = build_requirements(_payload(day_locations=[{}]))
        assert result.day_locations[0] is None

    def test_explicit_null_entry_stays_none(self):
        result = build_requirements(_payload(day_locations=[None, None, None]))
        assert result.day_locations == [None, None, None]

    def test_not_a_list_raises(self):
        with pytest.raises(RequirementsError, match="day_locations"):
            build_requirements(_payload(day_locations="nope"))

    def test_entry_not_object_or_null_raises(self):
        with pytest.raises(RequirementsError, match="day_locations"):
            build_requirements(_payload(day_locations=["not-a-dict"]))

    def test_side_not_an_object_raises(self):
        with pytest.raises(RequirementsError, match="day_locations"):
            build_requirements(_payload(day_locations=[{"start": "not-a-dict"}]))

    def test_missing_lat_lon_raises(self):
        with pytest.raises(RequirementsError, match="day_locations"):
            build_requirements(_payload(day_locations=[{"start": {"name": "Nowhere"}}]))

    def test_out_of_range_lat_raises(self):
        with pytest.raises(RequirementsError, match="day_locations"):
            build_requirements(_payload(day_locations=[{"start": {"lat": 999.0, "lon": 2.0}}]))

    def test_out_of_range_lon_raises(self):
        with pytest.raises(RequirementsError, match="day_locations"):
            build_requirements(_payload(day_locations=[{"end": {"lat": 1.0, "lon": -200.0}}]))

    def test_non_numeric_coordinate_raises(self):
        with pytest.raises(RequirementsError, match="day_locations"):
            build_requirements(_payload(day_locations=[{"start": {"lat": "north", "lon": 2.0}}]))

    def test_an_absurdly_large_integer_coordinate_is_a_400_not_a_crash(self):
        # JSON has no size limit on integers and Python parses them exactly, so
        # a 400-digit lat reached math.isfinite and raised OverflowError -- not
        # a RequirementsError, so the route answered 500.
        with pytest.raises(RequirementsError, match="day_locations"):
            build_requirements(_payload(day_locations=[{"start": {"lat": 10**400, "lon": 2.0}}]))


# --------------------------------------------------------------------------
# day_place_ids / day_themes -- an edited trip's own days, parallel to day_windows
# --------------------------------------------------------------------------

class TestDayPlaceIds:
    # _payload() is 2026-09-01 .. 2026-09-03: three days.

    def test_absent_means_no_day_assignment(self):
        result = build_requirements(_payload())
        assert result.day_place_ids == [[], [], []]
        assert result.day_themes == [None, None, None]

    def test_round_trips_each_days_ids_in_order(self):
        result = build_requirements(_payload(day_place_ids=[[7, 5], [23, 2], [1]]))
        assert result.day_place_ids == [[7, 5], [23, 2], [1]]

    def test_fewer_days_than_the_trip_are_padded(self):
        result = build_requirements(_payload(day_place_ids=[[7]]))
        assert result.day_place_ids == [[7], [], []]

    def test_not_a_list_raises(self):
        with pytest.raises(RequirementsError, match="day_place_ids"):
            build_requirements(_payload(day_place_ids="7,5"))

    def test_a_day_that_is_not_a_list_raises(self):
        with pytest.raises(RequirementsError, match="day_place_ids"):
            build_requirements(_payload(day_place_ids=[[7], 5]))

    def test_non_integer_ids_are_dropped(self):
        result = build_requirements(_payload(day_place_ids=[[7, True, "5", 2.5, None, -4]]))
        # Negative ids are real: a place the knowledge layer discovered.
        assert result.day_place_ids == [[7, -4], [], []]

    def test_an_id_on_two_days_keeps_its_first_day(self):
        result = build_requirements(_payload(day_place_ids=[[7, 5], [5, 2], []]))
        assert result.day_place_ids == [[7, 5], [2], []]

    def test_themes_round_trip_and_anything_else_is_no_theme(self):
        result = build_requirements(_payload(day_themes=["  Old Town ", 42, None]))
        assert result.day_themes == ["Old Town", None, None]

    def test_a_blank_theme_is_no_theme_but_a_long_one_survives(self):
        # The composer keeps any non-blank theme, however long, so an edit must
        # carry back exactly what the first build showed.
        long_theme = "Along the Water of Leith from Stockbridge to the Shore " * 2
        result = build_requirements(_payload(day_themes=["   ", long_theme, "West End"]))
        assert result.day_themes == [None, long_theme.strip(), "West End"]

    def test_themes_not_a_list_is_no_themes(self):
        # A caption is never worth refusing a trip over.
        result = build_requirements(_payload(day_themes="Old Town"))
        assert result.day_themes == [None, None, None]


# --------------------------------------------------------------------------
# respect_order
# --------------------------------------------------------------------------

class TestRespectOrder:
    def test_default_is_false(self):
        result = build_requirements(_payload())
        assert result.respect_order is False

    def test_true_is_respected(self):
        result = build_requirements(_payload(respect_order=True))
        assert result.respect_order is True

    def test_truthy_value_is_coerced_to_bool(self):
        result = build_requirements(_payload(respect_order=1))
        assert result.respect_order is True


# --------------------------------------------------------------------------
# pace / travel_mode / budget_level normalisation with fallback defaults
# --------------------------------------------------------------------------

class TestEnumFallbacks:
    def test_pace_is_lowercased(self):
        result = build_requirements(_payload(pace="RELAXED"))
        assert result.pace == "relaxed"

    def test_unknown_pace_falls_back_to_default(self):
        # A newer app version sending a pace this build doesn't know about
        # must not break planning -- it silently falls back.
        result = build_requirements(_payload(pace="hyper-speedrun"))
        assert result.pace == "relaxed"

    def test_travel_mode_is_lowercased(self):
        result = build_requirements(_payload(travel_mode="WALKING"))
        assert result.travel_mode == "walking"

    def test_a_missing_travel_mode_defaults_to_driving(self):
        # No choice made is not a choice lost: the default is fine here.
        assert build_requirements(_payload()).travel_mode == "driving"
        assert build_requirements(_payload(travel_mode=None)).travel_mode == "driving"


class TestTravelMode:
    """travel_mode is the one enum that may NOT fall back.

    A wrong pace still gives a plan the traveller can see is too busy. A wrong
    travel mode gives a plan whose every travel time is wrong, and nothing on
    screen says so -- which is how "Public transit" quietly became a driving
    itinerary: the app sent "bus", this module knew "transit", and the
    fallback turned the traveller's choice into "driving".
    """

    @pytest.mark.parametrize("mode", ["driving", "transit", "walking", "cycling"])
    def test_every_canonical_mode_comes_through(self, mode):
        assert build_requirements(_payload(travel_mode=mode)).travel_mode == mode

    def test_bus_from_builds_up_to_48_is_read_as_transit(self):
        assert build_requirements(_payload(travel_mode="bus")).travel_mode == "transit"
        assert build_requirements(_payload(travel_mode=" Bus ")).travel_mode == "transit"

    @pytest.mark.parametrize("mode", ["teleport", "", "   ", 7, ["transit"], True])
    def test_an_unrecognised_mode_is_refused_not_driven(self, mode):
        with pytest.raises(RequirementsError) as excinfo:
            build_requirements(_payload(travel_mode=mode))
        message = str(excinfo.value)
        assert "travel_mode" in message
        # The message names what IS accepted, so a caller can fix the request.
        for accepted in ("driving", "transit", "walking", "cycling"):
            assert accepted in message

    def test_the_refusal_does_not_echo_a_huge_value_back(self):
        with pytest.raises(RequirementsError) as excinfo:
            build_requirements(_payload(travel_mode="x" * 10_000))
        assert len(str(excinfo.value)) < 200

    def test_budget_level_is_lowercased(self):
        result = build_requirements(_payload(budget_level="HIGH"))
        assert result.budget_level == "high"

    def test_unknown_budget_level_falls_back_to_default(self):
        result = build_requirements(_payload(budget_level="platinum-plus"))
        assert result.budget_level == "medium"


# --------------------------------------------------------------------------
# interests / mobility_needs / dietary_needs normalisation
# --------------------------------------------------------------------------

class TestStringListNormalisation:
    def test_interests_trimmed_lowercased_deduped_order_preserved(self):
        result = build_requirements(_payload(interests=["  History ", "food", "HISTORY", "", "  ", "art"]))
        assert result.interests == ["history", "food", "art"]

    def test_mobility_needs_normalised(self):
        result = build_requirements(_payload(mobility_needs=["Wheelchair", "wheelchair", " stroller "]))
        assert result.mobility_needs == ["wheelchair", "stroller"]

    def test_dietary_needs_normalised(self):
        result = build_requirements(_payload(dietary_needs=["Vegan", "VEGAN", "gluten-free"]))
        assert result.dietary_needs == ["vegan", "gluten-free"]

    def test_non_string_entries_are_dropped_not_fatal(self):
        # A stray non-string in the list must not crash the whole build.
        result = build_requirements(_payload(interests=["food", None, 42]))
        assert result.interests == ["food"]


# --------------------------------------------------------------------------
# must_see_ids / avoid_ids
# --------------------------------------------------------------------------

class TestMustSeeAvoid:
    def test_must_see_ids_deduped(self):
        result = build_requirements(_payload(must_see_ids=[5, 5, 7, "9"]))
        assert result.must_see_ids == [5, 7, 9]

    def test_avoid_ids_deduped(self):
        result = build_requirements(_payload(avoid_ids=[2, 2, 3]))
        assert result.avoid_ids == [2, 3]

    def test_id_in_both_lists_raises_and_names_id(self):
        with pytest.raises(RequirementsError, match="42"):
            build_requirements(_payload(must_see_ids=[42], avoid_ids=[42]))

    def test_disjoint_lists_are_fine(self):
        result = build_requirements(_payload(must_see_ids=[1], avoid_ids=[2]))
        assert result.must_see_ids == [1]
        assert result.avoid_ids == [2]


# --------------------------------------------------------------------------
# free_time_ratio / extra_buffer_minutes clamping
# --------------------------------------------------------------------------

class TestClamping:
    def test_free_time_ratio_clamped_to_upper_bound(self):
        result = build_requirements(_payload(free_time_ratio=0.9))
        assert result.free_time_ratio == 0.5

    def test_free_time_ratio_clamped_to_lower_bound(self):
        result = build_requirements(_payload(free_time_ratio=-0.3))
        assert result.free_time_ratio == 0.0

    def test_free_time_ratio_within_bounds_unchanged(self):
        result = build_requirements(_payload(free_time_ratio=0.25))
        assert result.free_time_ratio == 0.25

    def test_extra_buffer_minutes_clamped_to_upper_bound(self):
        result = build_requirements(_payload(extra_buffer_minutes=500))
        assert result.extra_buffer_minutes == 120

    def test_extra_buffer_minutes_clamped_to_lower_bound(self):
        result = build_requirements(_payload(extra_buffer_minutes=-10))
        assert result.extra_buffer_minutes == 0

    def test_extra_buffer_minutes_within_bounds_unchanged(self):
        result = build_requirements(_payload(extra_buffer_minutes=45))
        assert result.extra_buffer_minutes == 45


# --------------------------------------------------------------------------
# party / include_meals passthrough
# --------------------------------------------------------------------------

class TestMiscPassthrough:
    def test_party_round_trips(self):
        party = {"adults": 2, "children": 1}
        result = build_requirements(_payload(party=party))
        assert result.party == party

    def test_include_meals_false_is_respected(self):
        result = build_requirements(_payload(include_meals=False))
        assert result.include_meals is False


# ── Contract with the client ────────────────────────────────────────────────

def test_the_values_the_app_actually_sends_all_survive():
    """These strings are what flutter_app/lib/models/itinerary_state.dart and
    main.py's ItineraryBuildRequest/PACE_LIMITS use. They are a contract, not
    a vocabulary this module may invent.

    Two of them were wrong when this module and filtering.py were written in
    parallel: pace allowed "moderate" instead of "balanced", and budget used
    an invented free/budget/mid/luxury scale. Both fell back to a default
    silently, so a traveller's stated pace and budget were quietly discarded
    while every unit test still passed. Hence this test.
    """
    for pace in ("relaxed", "balanced", "packed"):
        assert build_requirements(_payload(pace=pace)).pace == pace
    for budget in ("low", "medium", "high"):
        assert build_requirements(_payload(budget_level=budget)).budget_level == budget
    assert build_requirements(_payload(travel_mode="driving")).travel_mode == "driving"


def test_mode_and_fill_strategy_come_through_and_default_safely():
    """The one-tap build asks for quick ranking; everything else is guided.

    Both are enums, so both degrade rather than raise on a value this
    version does not know -- the module's standing rule for enum fields.
    """
    base = {
        "area": {"name": "Edinburgh", "osm_type": "relation", "osm_id": 1,
                 "bbox": [55.9, 55.98, -3.3, -3.1]},
        "start_date": "2026-07-01",
        "end_date": "2026-07-02",
    }

    default = build_requirements(base)
    assert default.mode == "guided"
    assert default.fill_strategy == "expand"

    quick = build_requirements({**base, "mode": "quick", "fill_strategy": "add_places"})
    assert quick.mode == "quick"
    assert quick.fill_strategy == "add_places"

    nonsense = build_requirements({**base, "mode": "telepathy", "fill_strategy": 7})
    assert nonsense.mode == "guided"
    assert nonsense.fill_strategy == "expand"
