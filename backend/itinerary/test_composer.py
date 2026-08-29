"""Spec for itinerary/composer.py -- who decides which places go on which day.

This is the seam where an LLM can take over composition. What it must NOT
take over is the clock: routing, opening hours, buffers, validation and repair
stay deterministic whichever composer ran, because hour arithmetic is exactly
what a language model is worst at and exactly what the 290-odd tests around it
are protecting.

The deterministic composer is the DEFAULT and the permanent fallback, not a
stopgap. With no model configured the planner behaves precisely as it did
before this seam existed -- so the AI is optional, and free, rather than a
dependency the product cannot run without.
"""

from itinerary.composer import (
    ComposedDay,
    ComposedPlan,
    DeterministicComposer,
    LLMComposer,
    choose_composer,
)
from itinerary.types import Area, Candidate, TripRequirements


def _candidate(place_id, lat=0.0, lon=0.0):
    return Candidate(
        place_id=place_id, name=f"P{place_id}", lat=lat, lon=lon,
        category_names=[], rating=4.0, num_ratings=10, is_paid=False,
        visit_minutes=60, hours=None, weather_by_date={}, outside_area=False,
    )


def _requirements(**overrides):
    base = dict(
        area=Area(name="Testland", osm_type="relation", osm_id=1,
                  bbox=(0.0, 0.5, 0.0, 0.5)),
        start_date="2026-07-06", end_date="2026-07-08",
        day_windows=[("09:00", "18:00")] * 3,
    )
    base.update(overrides)
    return TripRequirements(**base)


def _fake_cluster(candidates, num_days, pace_limit=None):
    """Stand-in for plan.py's own clustering, so this spec does not depend on
    how that happens to work today."""
    buckets = [[] for _ in range(num_days)]
    for index, candidate in enumerate(candidates):
        buckets[index % num_days].append(candidate)
    return buckets


# --------------------------------------------------------------------------
# the default
# --------------------------------------------------------------------------

def test_the_deterministic_composer_just_uses_the_clustering_it_is_given():
    composer = DeterministicComposer(cluster_fn=_fake_cluster)
    candidates = [_candidate(i) for i in range(1, 7)]

    composed = composer.compose(candidates, _requirements(), num_days=3, pace_limit=5)

    assert isinstance(composed, ComposedPlan)
    assert len(composed.days) == 3
    assert [c.place_id for c in composed.days[0].candidates] == [1, 4]


def test_the_deterministic_composer_offers_no_themes_rather_than_inventing_them():
    """A day theme is a piece of writing. Making one up from a cluster of
    coordinates would be a caption, not a description."""
    composer = DeterministicComposer(cluster_fn=_fake_cluster)

    composed = composer.compose([_candidate(1)], _requirements(), num_days=1, pace_limit=5)

    assert composed.days[0].theme is None


def test_composing_nothing_yields_the_right_number_of_empty_days():
    composer = DeterministicComposer(cluster_fn=_fake_cluster)

    composed = composer.compose([], _requirements(), num_days=3, pace_limit=5)

    assert len(composed.days) == 3
    assert all(day.candidates == [] for day in composed.days)


# --------------------------------------------------------------------------
# choosing one
# --------------------------------------------------------------------------

def test_with_no_model_configured_the_planner_gets_the_deterministic_one():
    """The AI is optional. Nothing about the product may depend on it."""
    chosen = choose_composer(cluster_fn=_fake_cluster, api_key=None)

    assert isinstance(chosen, DeterministicComposer)


def test_an_empty_key_is_not_a_key():
    assert isinstance(choose_composer(cluster_fn=_fake_cluster, api_key="  "),
                      DeterministicComposer)


def test_with_a_model_configured_the_llm_composer_is_used():
    chosen = choose_composer(cluster_fn=_fake_cluster, api_key="sk-test")

    assert isinstance(chosen, LLMComposer)


# --------------------------------------------------------------------------
# the fallback is what makes the seam safe
# --------------------------------------------------------------------------

def test_the_llm_composer_falls_back_rather_than_failing_the_trip():
    """Every external call in this package degrades rather than fails. A model
    that is unreachable, slow, or answering nonsense must produce a plain
    trip, never a broken one."""
    composer = LLMComposer(cluster_fn=_fake_cluster, api_key="sk-test")
    composer._ask = lambda *a, **k: (_ for _ in ()).throw(RuntimeError("no network"))

    composed = composer.compose([_candidate(1), _candidate(2)],
                                _requirements(), num_days=2, pace_limit=5)

    assert len(composed.days) == 2
    assert sorted(c.place_id for day in composed.days for c in day.candidates) == [1, 2]


def test_a_model_answer_naming_places_that_do_not_exist_is_not_trusted():
    """A composed plan may only contain candidates the ranker actually
    supplied -- otherwise a hallucinated id becomes a stop on a real trip."""
    composer = LLMComposer(cluster_fn=_fake_cluster, api_key="sk-test")
    composer._ask = lambda *a, **k: {"days": [{"place_ids": [1, 999]}]}

    composed = composer.compose([_candidate(1), _candidate(2)],
                                _requirements(), num_days=2, pace_limit=5)

    chosen = [c.place_id for day in composed.days for c in day.candidates]
    assert 999 not in chosen


def test_a_model_answer_cannot_smuggle_a_place_onto_two_days():
    composer = LLMComposer(cluster_fn=_fake_cluster, api_key="sk-test")
    composer._ask = lambda *a, **k: {
        "days": [{"place_ids": [1]}, {"place_ids": [1, 2]}]}

    composed = composer.compose([_candidate(1), _candidate(2)],
                                _requirements(), num_days=2, pace_limit=5)

    chosen = [c.place_id for day in composed.days for c in day.candidates]
    assert len(chosen) == len(set(chosen))


def test_a_model_answer_cannot_exceed_the_travellers_chosen_pace():
    composer = LLMComposer(cluster_fn=_fake_cluster, api_key="sk-test")
    composer._ask = lambda *a, **k: {"days": [{"place_ids": [1, 2, 3, 4, 5]}]}

    composed = composer.compose([_candidate(i) for i in range(1, 6)],
                                _requirements(), num_days=1, pace_limit=2)

    assert len(composed.days[0].candidates) <= 2


def test_a_usable_model_answer_is_honoured_including_its_themes():
    composer = LLMComposer(cluster_fn=_fake_cluster, api_key="sk-test")
    composer._ask = lambda *a, **k: {"days": [
        {"place_ids": [2], "theme": "Old town on foot"},
        {"place_ids": [1], "theme": "Out to the coast"},
    ]}

    composed = composer.compose([_candidate(1), _candidate(2)],
                                _requirements(), num_days=2, pace_limit=5)

    assert [c.place_id for c in composed.days[0].candidates] == [2]
    assert composed.days[0].theme == "Old town on foot"
    assert composed.days[1].theme == "Out to the coast"


def test_a_day_the_model_left_out_still_exists():
    """The trip has the days the traveller booked, whatever the model returns."""
    composer = LLMComposer(cluster_fn=_fake_cluster, api_key="sk-test")
    composer._ask = lambda *a, **k: {"days": [{"place_ids": [1]}]}

    composed = composer.compose([_candidate(1), _candidate(2)],
                                _requirements(), num_days=3, pace_limit=5)

    assert len(composed.days) == 3


def test_composed_days_carry_only_candidates_never_raw_ids():
    """Downstream is scheduling.py, which needs real Candidates -- an id would
    have to be looked up again somewhere, and that somewhere would be a second
    source of truth about what is in the trip."""
    composer = DeterministicComposer(cluster_fn=_fake_cluster)
    composed = composer.compose([_candidate(1)], _requirements(), num_days=1, pace_limit=5)

    assert isinstance(composed.days[0], ComposedDay)
    assert all(isinstance(c, Candidate) for c in composed.days[0].candidates)


def _named_bucket():
    from itinerary.types import Candidate
    return [
        Candidate(place_id=1, name="A", lat=55.95, lon=-3.19, category_names=["X"]),
        Candidate(place_id=2, name="B", lat=55.97, lon=-3.21, category_names=["X"]),
    ]


def test_a_day_is_titled_after_the_district_it_sits_in():
    """Days had no theme at all: DeterministicComposer always returned None,
    so `day_themes` was plumbed the whole way through plan.py and never
    carried anything. A day named "Old Town" tells a traveller more than
    "Day 2"."""
    from itinerary.composer import DeterministicComposer

    seen = []

    def namer(lat, lon):
        seen.append((round(lat, 3), round(lon, 3)))
        return "  Old Town  "

    composer = DeterministicComposer(
        cluster_fn=lambda c, n, p: [list(c)], name_fn=namer)
    plan = composer.compose(_named_bucket(), object(), 1, 5)

    assert plan.days[0].theme == "Old Town"       # trimmed
    assert seen == [(55.96, -3.2)]                # the bucket's centroid


def test_an_unnamed_or_broken_district_lookup_never_costs_a_trip():
    """Naming is a network call, so it can fail or return nothing. A day
    without a name is cosmetic; failing the plan over it would not be."""
    from itinerary.composer import DeterministicComposer

    def explodes(lat, lon):
        raise RuntimeError("nominatim down")

    for name_fn in (explodes, lambda lat, lon: None, lambda lat, lon: "   ", None):
        composer = DeterministicComposer(
            cluster_fn=lambda c, n, p: [list(c)], name_fn=name_fn)
        plan = composer.compose(_named_bucket(), object(), 1, 5)
        assert plan.days[0].theme is None

    # An empty day is never named either, and never divides by zero.
    composer = DeterministicComposer(
        cluster_fn=lambda c, n, p: [[]], name_fn=lambda lat, lon: "Somewhere")
    assert composer.compose([], object(), 1, 5).days[0].theme is None
