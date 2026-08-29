"""Spec for itinerary/enrichment.py -- attach per-candidate facts (Task C3, RED).

This module does not implement anything; it is the executable spec that
itinerary/enrichment.py must satisfy. It is written and run BEFORE
enrichment.py exists, so collecting it currently fails on import -- that
failure is the expected "RED" state of this task.

--------------------------------------------------------------------------
Spec: itinerary/enrichment.py must expose

    enrich(candidates, requirements, hours_by_place_id, category_minutes,
           weather_by_date) -> list[Candidate]

    candidates: list of itinerary.types.Candidate (from discovery). Every
        candidate must survive enrichment -- same count, same order.

    requirements: a TripRequirements (itinerary/types.py). Supplies the
        trip's [start_date, end_date] (inclusive) and extra_buffer_minutes.

    hours_by_place_id: {place_id: raw hours record}, where a record is
        {"weekday_rows": [...], "opening_time": str | None,
         "closing_time": str | None, "is_24_hours": bool,
         "last_admission_minutes": int | None}. A place_id absent from this
        dict has NO hours on record at all -- not an empty record, an
        absent one -- and must still come out of enrich() with a usable
        WeeklyHours (hours.py's own "nothing on record" behaviour: open,
        but unknown).

    category_minutes: {category name: default visit minutes}. A candidate's
        visit_minutes is the LONGEST minutes value among its own
        category_names that appear in this mapping, plus
        requirements.extra_buffer_minutes. A category name absent from the
        mapping contributes nothing (it does not crash and does not drag
        the max down); if NONE of a candidate's categories are known (or it
        has none at all), the base falls back to 60 before the buffer is
        added. This mirrors main.py's legacy
        `max(c.default_spending_minutes for c in pl.categories, default=60)`.

    weather_by_date: {ISO date: DayWeather | None}. For every date in the
        trip (derived from requirements.start_date/end_date), enrich()
        calls weather.suitability(candidate.category_names, day_weather)
        -- using whatever weather_by_date.get(date) returns, including None
        for a date that's absent from the mapping entirely -- and stores
        the result in candidate.weather_by_date[date]. Every trip date gets
        an entry; none are ever left unset.

    Candidates are enriched in place and the same objects/list come back
    (see enrichment.py's own docstring for why) -- these tests check the
    resulting values via the returned list, and separately check identity
    is preserved, rather than assuming either mutation or copying.
--------------------------------------------------------------------------
"""

import pytest

# This import is the RED failure: itinerary/enrichment.py does not exist yet.
from itinerary.enrichment import enrich
from itinerary.types import Area, Candidate, TripRequirements
from itinerary.weather import DayWeather

MONDAY, TUESDAY, WEDNESDAY, THURSDAY, FRIDAY, SATURDAY, SUNDAY = range(7)


def _area():
    return Area(name="Testland", osm_type="relation", osm_id=1, bbox=(0.0, 1.0, 0.0, 1.0))


def _requirements(**overrides):
    defaults = dict(
        area=_area(),
        start_date="2026-07-01",
        end_date="2026-07-03",  # 3 trip dates: 07-01, 07-02, 07-03
        extra_buffer_minutes=0,
    )
    defaults.update(overrides)
    return TripRequirements(**defaults)


def _candidate(place_id=1, category_names=None, **overrides):
    defaults = dict(
        place_id=place_id,
        name=f"Place {place_id}",
        lat=1.0,
        lon=1.0,
        category_names=list(category_names or []),
    )
    defaults.update(overrides)
    return Candidate(**defaults)


# ── visit_minutes ─────────────────────────────────────────────────────────

def test_longest_category_duration_wins():
    # A place that is both a Museum (120) and a Cafe (45) needs the
    # museum's time -- the longer of the two, not the first, last, or sum.
    candidate = _candidate(category_names=["Museum", "Cafe"])
    category_minutes = {"Museum": 120, "Cafe": 45}

    [result] = enrich([candidate], _requirements(), {}, category_minutes, {})

    assert result.visit_minutes == 120


def test_unknown_category_falls_back_to_default_of_60():
    candidate = _candidate(category_names=["Escape Room"])  # not in the mapping
    category_minutes = {"Museum": 120}

    [result] = enrich([candidate], _requirements(), {}, category_minutes, {})

    assert result.visit_minutes == 60


def test_no_categories_falls_back_to_default_of_60():
    candidate = _candidate(category_names=[])
    category_minutes = {"Museum": 120}

    [result] = enrich([candidate], _requirements(), {}, category_minutes, {})

    assert result.visit_minutes == 60


def test_unknown_category_does_not_drag_down_the_max():
    # One known, one unknown category -- the unknown one must be ignored,
    # not treated as a 0 or otherwise pull the max below the known value.
    candidate = _candidate(category_names=["Museum", "Made Up Category"])
    category_minutes = {"Museum": 90}

    [result] = enrich([candidate], _requirements(), {}, category_minutes, {})

    assert result.visit_minutes == 90


def test_extra_buffer_minutes_applied_on_top_of_known_duration():
    candidate = _candidate(category_names=["Museum"])
    category_minutes = {"Museum": 90}
    requirements = _requirements(extra_buffer_minutes=15)

    [result] = enrich([candidate], requirements, {}, category_minutes, {})

    assert result.visit_minutes == 105


def test_extra_buffer_minutes_applied_on_top_of_fallback_default():
    candidate = _candidate(category_names=[])
    requirements = _requirements(extra_buffer_minutes=20)

    [result] = enrich([candidate], requirements, {}, {}, {})

    assert result.visit_minutes == 80


# ── hours ────────────────────────────────────────────────────────────────

def test_place_with_no_hours_record_still_gets_a_usable_hours_object():
    candidate = _candidate(place_id=99)

    [result] = enrich([candidate], _requirements(), {}, {}, {})

    # hours.py's own contract: nothing on record -> hours_known False, and
    # is_open_at ALWAYS True (open, but unknown) -- enrichment must rely on
    # that rather than leaving candidate.hours as None.
    assert result.hours is not None
    assert result.hours.hours_known is False
    assert result.hours.is_open_at(MONDAY, 0) is True
    assert result.hours.is_open_at(SUNDAY, 23 * 60) is True


def test_weekly_rows_preferred_over_legacy_single_window_fields():
    # weekday_rows says "closed every day except Monday 09:00-17:00".
    # opening_time/closing_time says "open almost all day, every day". If
    # weekday_rows is genuinely preferred, Tuesday must read as CLOSED
    # despite the legacy fields claiming an open window.
    weekday_rows = [
        {"weekday": MONDAY, "opens": "09:00", "closes": "17:00", "closed": False},
    ] + [
        {"weekday": d, "opens": None, "closes": None, "closed": True}
        for d in (TUESDAY, WEDNESDAY, THURSDAY, FRIDAY, SATURDAY, SUNDAY)
    ]
    hours_by_place_id = {
        7: {
            "weekday_rows": weekday_rows,
            "opening_time": "00:00",
            "closing_time": "23:59",
            "is_24_hours": False,
            "last_admission_minutes": None,
        }
    }
    candidate = _candidate(place_id=7)

    [result] = enrich([candidate], _requirements(), hours_by_place_id, {}, {})

    assert result.hours.is_open_at(MONDAY, 10 * 60) is True
    assert result.hours.is_open_at(TUESDAY, 10 * 60) is False


# ── weather_by_date ──────────────────────────────────────────────────────

def test_every_trip_date_present_in_weather_by_date():
    candidate = _candidate(category_names=[])  # neutral category -> 0.5 either way
    requirements = _requirements(start_date="2026-07-01", end_date="2026-07-03")

    [result] = enrich([candidate], requirements, {}, {}, {})

    assert set(result.weather_by_date) == {"2026-07-01", "2026-07-02", "2026-07-03"}


def test_date_with_forecast_uses_it():
    candidate = _candidate(category_names=["Park"])  # outdoor
    rainy = DayWeather(date="2026-07-02", precipitation_mm=20.0, temp_max_c=15.0,
                        temp_min_c=10.0, wind_max_kmh=5.0)
    requirements = _requirements(start_date="2026-07-02", end_date="2026-07-02")

    [result] = enrich([candidate], requirements, {}, {}, {"2026-07-02": rainy})

    # Must match weather.suitability's own computation exactly -- enrichment
    # is a pass-through to that pure function, not a re-implementation of it.
    from itinerary import weather as weather_module
    expected = weather_module.suitability(["Park"], rainy)
    assert result.weather_by_date["2026-07-02"] == expected
    assert result.weather_by_date["2026-07-02"] < 0.5  # a washed-out park day


def test_date_missing_from_forecast_still_gets_an_entry():
    candidate = _candidate(category_names=["Park"])
    requirements = _requirements(start_date="2026-07-05", end_date="2026-07-05")

    # weather_by_date has no key at all for 2026-07-05 -- must not KeyError,
    # and must still produce an entry (using suitability's own None-forecast
    # behaviour) rather than leaving the date unset.
    [result] = enrich([candidate], requirements, {}, {}, {})

    from itinerary import weather as weather_module
    expected = weather_module.suitability(["Park"], None)
    assert "2026-07-05" in result.weather_by_date
    assert result.weather_by_date["2026-07-05"] == expected


# ── list integrity ───────────────────────────────────────────────────────

def test_enrichment_does_not_drop_or_reorder_candidates():
    candidates = [_candidate(place_id=pid) for pid in (3, 1, 2)]

    result = enrich(candidates, _requirements(), {}, {}, {})

    assert [c.place_id for c in result] == [3, 1, 2]
    assert len(result) == 3


def test_enrichment_mutates_and_returns_the_same_candidate_objects():
    # enrichment.py's docstring commits to mutate-in-place; pin that down so
    # a future refactor to copying is a deliberate, visible decision.
    candidates = [_candidate(place_id=1)]

    result = enrich(candidates, _requirements(), {}, {}, {})

    assert result[0] is candidates[0]


def test_visit_length_comes_from_the_longest_category_a_place_belongs_to():
    """A place in several categories gets the longest of them, not the first.

    `places.avg_visit_minutes` is deliberately NOT consulted here. It is
    derived as the category default with `observed=[]` -- place_visits
    records only a completion timestamp, with no arrival/departure pair, so
    real dwell time cannot be measured yet. Until it can, that column holds
    no information this does not, and reading it only risks disagreeing with
    it. See place_signals.derive_visit_minutes.
    """
    from itinerary.enrichment import _visit_minutes
    from itinerary.types import TripRequirements, Area

    req = TripRequirements(
        area=Area(name="T", osm_type="relation", osm_id=1, bbox=(0.0, 1.0, 0.0, 1.0)),
        start_date="2026-07-01", end_date="2026-07-01",
        day_windows=[("09:00", "18:00")], extra_buffer_minutes=0,
    )

    class Multi:
        category_names = ["Cafe", "Museum"]

    assert _visit_minutes(Multi(), {"Cafe": 25, "Museum": 90}, req) == 90
