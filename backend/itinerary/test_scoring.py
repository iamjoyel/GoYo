"""Spec for itinerary/scoring.py -- how good is this place, for THIS
traveller, on THIS day (Task C5, RED).

This module does not implement anything; it is the executable spec that
itinerary/scoring.py must satisfy. It is written and run BEFORE scoring.py
exists, so collecting it currently fails on import -- that failure is the
expected "RED" state of this task.

--------------------------------------------------------------------------
Spec: itinerary/scoring.py must expose

    ScoreContext(date, weekday, window, origin, chosen=[])
        date: ISO date of the day being filled
        weekday: 0=Monday .. 6=Sunday
        window: (start_hhmm, end_hhmm) touring window for that day
        origin: (lat, lon) of where the day starts
        chosen: Candidates already picked for this day (may be empty)

    score(candidate, requirements, context) -> ScoredCandidate

    A pure function: no I/O, no global mutation, deterministic. Combines
    interest match, must-see, quality (confidence-damped rating),
    opening-hour fit, weather, cost fit, proximity and uniqueness into one
    0..1 score, plus short human-readable `reasons` for whichever factors
    actually drove it.

These tests assert ORDERING PROPERTIES ONLY -- never exact floats. The
weights inside scoring.py are tuned by feel and will keep moving; a
float-pinned test would break on every tweak while proving nothing about
whether the ranking is actually right. What must hold, regardless of how
the weights get retuned:

    - interest match outranks no match, all else equal
    - must-see outranks an otherwise-identical non-must-see, always
    - open for the whole window outranks barely open, all else equal
    - rain reorders an outdoor-favouring place below an indoor one
    - a 5.0 rating from very few voters does not beat a good rating from
      many
    - a near-duplicate of something already chosen scores below a fresh
      category
    - nearer outranks further
    - outside_area is penalised AND explained in `reasons`
    - the returned score always lies in 0..1
    - `reasons` is non-empty for a candidate that scores well on several
      factors, and stays empty/short for one with nothing notable going
      on (no factor dump)
--------------------------------------------------------------------------
"""

from __future__ import annotations

# This import is the RED failure: itinerary/scoring.py does not exist yet.
import pytest

from itinerary.hours import build_weekly_hours
from itinerary.scoring import ScoreContext, score
from itinerary.types import Area, Candidate, TripRequirements

MONDAY, TUESDAY, WEDNESDAY, THURSDAY, FRIDAY, SATURDAY, SUNDAY = range(7)

TRIP_DATE = "2026-07-06"  # a Monday, confirmed against the stdlib
DAY_WINDOW = ("09:00", "18:00")  # 540 minutes


def _area():
    return Area(name="Testville", osm_type="relation", osm_id=1, bbox=(0.0, 1.0, 0.0, 1.0))


def _requirements(**overrides):
    base = dict(
        area=_area(),
        start_date=TRIP_DATE,
        end_date=TRIP_DATE,
        day_windows=[DAY_WINDOW],
        budget_level="medium",
        interests=[],
        must_see_ids=[],
        avoid_ids=[],
    )
    base.update(overrides)
    return TripRequirements(**base)


def _context(**overrides):
    base = dict(
        date=TRIP_DATE,
        weekday=MONDAY,
        window=DAY_WINDOW,
        origin=(0.0, 0.0),
        chosen=[],
    )
    base.update(overrides)
    return ScoreContext(**base)


def _candidate(place_id=1, category_names=None, **overrides):
    base = dict(
        place_id=place_id,
        name=f"Place {place_id}",
        lat=0.0,
        lon=0.0,
        category_names=category_names or [],
        rating=None,
        num_ratings=0,
        is_paid=False,
        visit_minutes=60,
        hours=None,
        weather_by_date={},
        outside_area=False,
    )
    base.update(overrides)
    return Candidate(**base)


def _hours_open_for(start_hhmm, end_hhmm):
    """A WeeklyHours open [start_hhmm, end_hhmm) every day of the week."""
    return build_weekly_hours(
        weekday_rows=[
            {"weekday": d, "opens": start_hhmm, "closes": end_hhmm, "closed": False}
            for d in range(7)
        ],
        opening_time=None,
        closing_time=None,
        is_24_hours=False,
        last_admission_minutes=None,
    )


# --------------------------------------------------------------------------
# interest match
# --------------------------------------------------------------------------

def test_interest_match_outranks_no_match_all_else_equal():
    requirements = _requirements(interests=["art"])
    matching = _candidate(place_id=1, category_names=["art"])
    non_matching = _candidate(place_id=2, category_names=["shopping"])
    context = _context()

    matching_score = score(matching, requirements, context).score
    non_matching_score = score(non_matching, requirements, context).score

    assert matching_score > non_matching_score


# --------------------------------------------------------------------------
# must-see
# --------------------------------------------------------------------------

def test_must_see_outranks_an_otherwise_identical_non_must_see():
    requirements = _requirements(must_see_ids=[1])
    must_see = _candidate(place_id=1, category_names=["landmark"])
    not_must_see = _candidate(place_id=2, category_names=["landmark"])
    context = _context()

    must_see_result = score(must_see, requirements, context)
    not_must_see_result = score(not_must_see, requirements, context)

    assert must_see_result.score > not_must_see_result.score
    assert any("must-see" in r.lower() for r in must_see_result.reasons)


def test_must_see_still_wins_even_with_a_worse_rating_than_the_alternative():
    # "Always" per the spec -- not just when every other factor ties.
    requirements = _requirements(must_see_ids=[1])
    must_see = _candidate(place_id=1, category_names=["landmark"], rating=3.0, num_ratings=50)
    better_rated = _candidate(place_id=2, category_names=["landmark"], rating=4.9, num_ratings=50)
    context = _context()

    must_see_result = score(must_see, requirements, context)
    better_rated_result = score(better_rated, requirements, context)

    assert must_see_result.score > better_rated_result.score


# --------------------------------------------------------------------------
# opening-hour fit
# --------------------------------------------------------------------------

def test_open_for_the_whole_window_outranks_barely_open():
    requirements = _requirements()
    context = _context()
    open_all_window = _candidate(place_id=1, hours=_hours_open_for("09:00", "18:00"))
    barely_open = _candidate(place_id=2, hours=_hours_open_for("09:00", "09:30"))

    all_window_score = score(open_all_window, requirements, context).score
    barely_open_score = score(barely_open, requirements, context).score

    assert all_window_score > barely_open_score


# --------------------------------------------------------------------------
# weather
# --------------------------------------------------------------------------

def test_rain_reorders_an_outdoor_favouring_place_below_an_indoor_one():
    requirements = _requirements()
    context = _context()
    # Same category, same everything else -- only the weather suitability
    # for this trip date differs (as enrichment.py would compute it: low
    # for an outdoor-leaning place on a wet day, high for an indoor one).
    rained_out = _candidate(place_id=1, weather_by_date={TRIP_DATE: 0.1})
    sheltered = _candidate(place_id=2, weather_by_date={TRIP_DATE: 0.9})

    rained_out_result = score(rained_out, requirements, context)
    sheltered_result = score(sheltered, requirements, context)

    assert rained_out_result.score < sheltered_result.score
    assert any("weather" in r.lower() for r in sheltered_result.reasons)


def test_missing_weather_for_the_date_is_not_a_penalty():
    requirements = _requirements()
    context = _context()
    no_forecast = _candidate(place_id=1, weather_by_date={})
    good_forecast = _candidate(place_id=2, weather_by_date={TRIP_DATE: 0.9})
    bad_forecast = _candidate(place_id=3, weather_by_date={TRIP_DATE: 0.1})

    no_forecast_score = score(no_forecast, requirements, context).score
    good_forecast_score = score(good_forecast, requirements, context).score
    bad_forecast_score = score(bad_forecast, requirements, context).score

    # Missing reads as neutral -- between a good and a bad forecast, not
    # dragged down to the bad end.
    assert bad_forecast_score < no_forecast_score < good_forecast_score


# --------------------------------------------------------------------------
# quality (confidence-damped rating)
# --------------------------------------------------------------------------

def test_high_rating_from_very_few_voters_does_not_beat_a_good_rating_from_many():
    requirements = _requirements()
    context = _context()
    perfect_but_barely_voted = _candidate(place_id=1, rating=5.0, num_ratings=2)
    good_and_well_voted = _candidate(place_id=2, rating=4.6, num_ratings=400)

    barely_voted_score = score(perfect_but_barely_voted, requirements, context).score
    well_voted_score = score(good_and_well_voted, requirements, context).score

    assert barely_voted_score < well_voted_score


def test_more_votes_at_the_same_rating_scores_higher():
    # Confidence itself should matter, not just the raw number.
    requirements = _requirements()
    context = _context()
    few_votes = _candidate(place_id=1, rating=4.5, num_ratings=5)
    many_votes = _candidate(place_id=2, rating=4.5, num_ratings=500)

    few_votes_score = score(few_votes, requirements, context).score
    many_votes_score = score(many_votes, requirements, context).score

    assert few_votes_score < many_votes_score


# --------------------------------------------------------------------------
# uniqueness
# --------------------------------------------------------------------------

def test_near_duplicate_of_something_already_chosen_scores_below_a_fresh_category():
    requirements = _requirements()
    already_chosen = _candidate(place_id=99, category_names=["museum"])
    context = _context(chosen=[already_chosen])

    duplicate = _candidate(place_id=1, category_names=["museum"])
    fresh = _candidate(place_id=2, category_names=["park"])

    duplicate_score = score(duplicate, requirements, context).score
    fresh_score = score(fresh, requirements, context).score

    assert duplicate_score < fresh_score


def test_uniqueness_does_not_apply_when_nothing_has_been_chosen_yet():
    requirements = _requirements()
    context = _context(chosen=[])
    candidate = _candidate(place_id=1, category_names=["museum"])

    result = score(candidate, requirements, context)

    assert 0.0 <= result.score <= 1.0


# --------------------------------------------------------------------------
# proximity
# --------------------------------------------------------------------------

def test_nearer_outranks_further():
    requirements = _requirements()
    context = _context(origin=(0.0, 0.0))
    near = _candidate(place_id=1, lat=0.01, lon=0.0)
    far = _candidate(place_id=2, lat=5.0, lon=0.0)

    near_score = score(near, requirements, context).score
    far_score = score(far, requirements, context).score

    assert near_score > far_score


# --------------------------------------------------------------------------
# cost fit
# --------------------------------------------------------------------------

def test_paid_place_fits_a_high_budget_better_than_a_low_budget_one():
    context = _context()
    candidate = _candidate(place_id=1, is_paid=True)

    low_budget_score = score(candidate, _requirements(budget_level="low"), context).score
    high_budget_score = score(candidate, _requirements(budget_level="high"), context).score

    assert low_budget_score < high_budget_score


def test_free_place_is_unaffected_by_budget_level():
    context = _context()
    candidate = _candidate(place_id=1, is_paid=False)

    low_budget_score = score(candidate, _requirements(budget_level="low"), context).score
    high_budget_score = score(candidate, _requirements(budget_level="high"), context).score

    assert low_budget_score == high_budget_score


# --------------------------------------------------------------------------
# outside-area
# --------------------------------------------------------------------------

def test_outside_area_is_penalised_and_the_reason_mentions_the_detour():
    requirements = _requirements()
    context = _context(origin=(0.0, 0.0))
    # Same location for both, so the penalty is isolated -- only
    # outside_area differs.
    inside = _candidate(place_id=1, lat=0.02, lon=0.0, outside_area=False)
    outside = _candidate(place_id=2, lat=0.02, lon=0.0, outside_area=True)

    inside_result = score(inside, requirements, context)
    outside_result = score(outside, requirements, context)

    assert outside_result.score < inside_result.score
    assert any("detour" in r.lower() for r in outside_result.reasons)


# --------------------------------------------------------------------------
# score range + reasons
# --------------------------------------------------------------------------

def test_score_always_lies_in_zero_to_one():
    requirements = _requirements(must_see_ids=[1], budget_level="low")
    context = _context(chosen=[_candidate(place_id=50, category_names=["museum"])])

    extreme_candidates = [
        _candidate(place_id=1, rating=5.0, num_ratings=1, is_paid=True,
                   outside_area=True, category_names=["museum"],
                   weather_by_date={TRIP_DATE: 1.0}, lat=10.0, lon=10.0,
                   hours=_hours_open_for("09:00", "09:01")),
        _candidate(place_id=2, rating=1.0, num_ratings=10000, is_paid=True,
                   outside_area=True, category_names=["museum"],
                   weather_by_date={TRIP_DATE: 0.0}, lat=-10.0, lon=-10.0,
                   hours=_hours_open_for("00:00", "23:59")),
        _candidate(place_id=3),  # every field neutral/default
    ]

    for candidate in extreme_candidates:
        result = score(candidate, requirements, context)
        assert 0.0 <= result.score <= 1.0


def test_reasons_non_empty_for_a_candidate_that_scores_well():
    requirements = _requirements(interests=["art"], must_see_ids=[1])
    context = _context()
    strong_candidate = _candidate(
        place_id=1,
        category_names=["art"],
        rating=4.8,
        num_ratings=500,
        hours=_hours_open_for("09:00", "18:00"),
        weather_by_date={TRIP_DATE: 0.95},
        lat=0.001,
        lon=0.0,
    )

    result = score(strong_candidate, requirements, context)

    assert result.reasons


def test_reasons_stay_short_and_empty_when_nothing_is_notable():
    # A candidate with no rating, no hours, no weather data, no interest
    # match, not a must-see, no chosen-yet duplicates, not outside_area,
    # and far enough away that proximity has nothing to say either --
    # scoring must not invent reasons just to fill the list.
    requirements = _requirements(interests=[])
    context = _context(origin=(0.0, 0.0), chosen=[])
    plain_candidate = _candidate(place_id=1, lat=5.0, lon=0.0)

    result = score(plain_candidate, requirements, context)

    assert result.reasons == []


# --------------------------------------------------------------------------
# quick mode -- ranking when the traveller has told us nothing
# --------------------------------------------------------------------------

def test_quick_mode_moves_the_inert_weight_onto_prominence_not_onto_raw_rating():
    """One-tap build: no interests, no must-sees.

    Those two factors carry 43% of the weight between them, and with nothing
    to match they contribute the same flat amount to every candidate -- so
    ranking collapsed onto whatever was left, chiefly the star rating. That
    is "what is popular", not "what is worth this traveller's day".

    In quick mode that freed weight goes to prominence: how established and
    distinctive a place is, which is a different question from how high its
    average is. A landmark hundreds of people have rated must beat a place
    with a perfect score from a handful.
    """
    requirements = _requirements(mode="quick", interests=[], must_see_ids=[])
    context = _context()

    established = _candidate(place_id=1, rating=4.4, num_ratings=800)
    thinly_rated = _candidate(place_id=2, rating=5.0, num_ratings=3)

    assert (score(established, requirements, context).score
            > score(thinly_rated, requirements, context).score)


def test_quick_mode_does_not_change_a_guided_trip_that_stated_its_interests():
    """The guided questionnaire keeps the weights it was tuned with -- quick
    mode exists because those weights have nothing to bite on, not because
    they are wrong."""
    guided = _requirements(mode="guided", interests=["museum"], must_see_ids=[])
    context = _context()
    matching = _candidate(place_id=1, category_names=["museum"], rating=4.0, num_ratings=50)
    other = _candidate(place_id=2, category_names=["cafe"], rating=4.0, num_ratings=50)

    assert (score(matching, guided, context).score
            > score(other, guided, context).score)


# --------------------------------------------------------------------------
# preference fit -- what the traveller has actually been saving
# --------------------------------------------------------------------------

def test_a_learned_taste_lifts_the_places_that_match_it():
    """The loop only closes if the profile changes the plan. A traveller who
    keeps saving museums should start seeing museums first."""
    requirements = _requirements(
        interests=[], must_see_ids=[],
        preference_scores={"museum": 0.95, "beach": 0.05})
    context = _context()

    museum = _candidate(place_id=1, category_names=["museum"],
                        rating=4.0, num_ratings=50)
    beach = _candidate(place_id=2, category_names=["beach"],
                       rating=4.0, num_ratings=50)

    assert (score(museum, requirements, context).score
            > score(beach, requirements, context).score)


def test_a_traveller_with_no_history_is_ranked_exactly_as_before():
    """An empty profile must be neutral, not a penalty -- otherwise every new
    traveller gets a worse trip than they used to."""
    blank = _requirements(interests=[], must_see_ids=[], preference_scores={})
    context = _context()
    a = _candidate(place_id=1, category_names=["museum"], rating=4.2, num_ratings=80)
    b = _candidate(place_id=2, category_names=["beach"], rating=4.2, num_ratings=80)

    assert (score(a, blank, context).score
            == pytest.approx(score(b, blank, context).score))


def test_a_place_in_no_known_category_is_not_punished_for_it():
    requirements = _requirements(
        interests=[], must_see_ids=[], preference_scores={"museum": 0.95})
    context = _context()

    uncategorised = _candidate(place_id=1, category_names=[],
                               rating=4.0, num_ratings=50)
    disliked = _candidate(place_id=2, category_names=["beach"],
                          rating=4.0, num_ratings=50)
    requirements_disliked = _requirements(
        interests=[], must_see_ids=[],
        preference_scores={"museum": 0.95, "beach": 0.05})

    assert (score(uncategorised, requirements, context).score
            > score(disliked, requirements_disliked, context).score)


def test_a_strong_match_says_so_in_its_reasons():
    """A personalised choice the traveller cannot see the reason for is
    indistinguishable from a random one."""
    requirements = _requirements(
        interests=[], must_see_ids=[], preference_scores={"museum": 0.95})
    scored = score(
        _candidate(place_id=1, category_names=["museum"], rating=4.0, num_ratings=50),
        requirements, _context())

    assert any("you" in r.lower() or "your" in r.lower() for r in scored.reasons), \
        scored.reasons


def test_a_measured_popularity_is_preferred_to_guessing_from_vote_count():
    """Rating volume was only ever a proxy. Once the sweep has measured how
    much attention a place actually gets -- saves, completed visits and
    ratings, relative to its own area -- that is the better answer."""
    requirements = _requirements(mode="quick", interests=[], must_see_ids=[])
    context = _context()

    # Identical vote counts; only the measurement differs.
    busy = _candidate(place_id=1, rating=4.2, num_ratings=50)
    busy.popularity = 0.95
    quiet = _candidate(place_id=2, rating=4.2, num_ratings=50)
    quiet.popularity = 0.05

    assert (score(busy, requirements, context).score
            > score(quiet, requirements, context).score)


def test_an_unmeasured_place_is_not_treated_as_unpopular():
    """None means "the sweep has not run", not "nobody goes there" -- a fresh
    deployment must not rank every place as obscure."""
    requirements = _requirements(mode="quick", interests=[], must_see_ids=[])
    context = _context()

    unmeasured = _candidate(place_id=1, rating=4.2, num_ratings=400)
    measured_low = _candidate(place_id=2, rating=4.2, num_ratings=400)
    measured_low.popularity = 0.0

    assert (score(unmeasured, requirements, context).score
            > score(measured_low, requirements, context).score)


# --------------------------------------------------------------------------
# variety within a day -- not two of the same thing
# --------------------------------------------------------------------------

def test_a_second_place_of_the_same_kind_loses_to_a_different_one():
    """Reported from a real trip: Salisbury Crags and Arthur's Seat, both
    "Mountain peak", on the same day. A day of two of the same thing is a
    worse day than one of each, even when the duplicate is the better place.
    """
    requirements = _requirements(interests=[], must_see_ids=[])
    already = _candidate(place_id=1, category_names=["Mountain peak"])
    context = _context(chosen=[already])

    # The duplicate is genuinely the stronger place on every other measure.
    another_peak = _candidate(place_id=2, category_names=["Mountain peak"],
                              rating=4.8, num_ratings=900)
    something_else = _candidate(place_id=3, category_names=["Museum"],
                                rating=4.2, num_ratings=120)

    assert (score(something_else, requirements, context).score
            > score(another_peak, requirements, context).score)


def test_the_first_place_of_a_kind_is_not_penalised():
    """Variety is about repetition, not about the category itself."""
    requirements = _requirements(interests=[], must_see_ids=[])
    fresh = _context(chosen=[])
    used = _context(chosen=[_candidate(place_id=1, category_names=["Mountain peak"])])

    peak = _candidate(place_id=2, category_names=["Mountain peak"])

    assert (score(peak, requirements, fresh).score
            > score(peak, requirements, used).score)


def test_a_repeat_is_discouraged_not_forbidden():
    """An area of nothing but mountain peaks must still produce a trip. The
    penalty reorders candidates; it does not disqualify them."""
    requirements = _requirements(interests=[], must_see_ids=[])
    context = _context(chosen=[_candidate(place_id=1, category_names=["Mountain peak"])])

    duplicate = _candidate(place_id=2, category_names=["Mountain peak"],
                           rating=4.8, num_ratings=900)

    assert score(duplicate, requirements, context).score > 0.0


def test_a_partial_overlap_costs_less_than_a_complete_one():
    """A photo spot that is also a mountain peak still brings something the
    day does not already have."""
    requirements = _requirements(interests=[], must_see_ids=[])
    context = _context(chosen=[_candidate(place_id=1, category_names=["Mountain peak"])])

    partial = _candidate(place_id=2, category_names=["Mountain peak", "Museum"])
    complete = _candidate(place_id=3, category_names=["Mountain peak"])

    assert (score(partial, requirements, context).score
            > score(complete, requirements, context).score)


def test_a_repeat_says_why_it_was_ranked_down():
    requirements = _requirements(interests=[], must_see_ids=[])
    context = _context(chosen=[_candidate(place_id=1, category_names=["Mountain peak"])])

    scored = score(_candidate(place_id=2, category_names=["Mountain peak"]),
                   requirements, context)

    assert any("already" in r.lower() for r in scored.reasons), scored.reasons


def test_variety_never_outranks_a_place_the_traveller_asked_for():
    """Three saved "Photo spot" places produced a trip with ONE of them on it
    and a tourist attraction nobody asked for in their place.

    In quick mode the must_see weight is 0.04 and the repeat-category penalty
    is 0.20, so a second same-category must-see was outranked five to one.
    Variety is a tie-breaker among the places the engine chose; it is never a
    reason to discard a request.
    """
    from itinerary import scoring
    from itinerary.types import Candidate, TripRequirements, Area

    def candidate(place_id):
        return Candidate(place_id=place_id, name=f"P{place_id}", lat=0.0, lon=0.0,
                         category_names=["Photo spot"], rating=4.0, num_ratings=50)

    requirements = TripRequirements(
        area=Area(name="T", osm_type="relation", osm_id=1, bbox=(0.0, 1.0, 0.0, 1.0)),
        start_date="2026-07-01", end_date="2026-07-01",
        day_windows=[("09:00", "18:00")],
        must_see_ids=[1], mode="quick",
    )
    # A day that already holds a "Photo spot".
    context = scoring.ScoreContext(
        date="2026-07-01", weekday=2, window=("09:00", "18:00"),
        origin=(0.0, 0.0), chosen=[candidate(99)])

    asked_for = scoring.score(candidate(1), requirements, context).score
    not_asked_for = scoring.score(candidate(2), requirements, context).score

    assert asked_for > not_asked_for, (
        f"a must-see ({asked_for}) must outrank an identical place nobody "
        f"asked for ({not_asked_for})")


def test_a_discovered_place_can_actually_be_chosen():
    """A place found in open data has no saves, no visits and no ratings by
    definition. Without reading its online importance it scored at the floor,
    could never be picked, and merely dragged the day clustering it took part
    in -- 160 Edinburgh candidates joined the pool and not one was scheduled.
    """
    from itinerary import scoring
    from itinerary.types import Candidate, TripRequirements, Area

    requirements = TripRequirements(
        area=Area(name="T", osm_type="relation", osm_id=1, bbox=(0.0, 1.0, 0.0, 1.0)),
        start_date="2026-07-01", end_date="2026-07-01",
        day_windows=[("09:00", "18:00")], mode="quick",
    )
    context = scoring.ScoreContext(
        date="2026-07-01", weekday=2, window=("09:00", "18:00"),
        origin=(0.0, 0.0), chosen=[])

    def discovered(importance):
        return Candidate(place_id=-1, name="Famous Castle", lat=0.0, lon=0.0,
                         category_names=["Castle"], rating=None, num_ratings=0,
                         online_importance=importance)

    well_known = scoring.score(discovered(0.9), requirements, context).score
    obscure = scoring.score(discovered(0.4), requirements, context).score
    unknown = scoring.score(discovered(None), requirements, context).score

    assert well_known > obscure
    assert well_known > unknown


def test_goyos_own_measurement_still_outranks_the_online_view():
    """The online view only ever answers where GoYo has measured nothing. It
    must never override a real popularity score."""
    from itinerary import scoring
    from itinerary.types import Candidate

    measured = Candidate(place_id=1, name="X", lat=0.0, lon=0.0,
                         category_names=["Castle"], popularity=0.9,
                         online_importance=0.1)
    factor, _ = scoring._prominence_factor(measured)
    assert factor == 0.9


def test_a_curated_place_outranks_a_discovered_one_on_prominence():
    """Taken at face value, a well-documented castle scored 0.9 against the
    0.4 a GoYo place with no popularity measurement gets, so discovered places
    outranked curated ones wholesale: a three-day Edinburgh trip came back as
    Deep Sea World, Roslin and Bonnyrigg -- 146 km of driving with Edinburgh
    Castle and Holyrood nowhere on it.

    GoYo's own data is authoritative; the online view moves the needle by its
    configured weight and no more.
    """
    from itinerary import scoring
    from itinerary.types import Candidate

    discovered = Candidate(place_id=-1, name="Far Castle", lat=0.0, lon=0.0,
                           category_names=["Castle"], num_ratings=0,
                           online_importance=0.95)
    curated = Candidate(place_id=1, name="City Museum", lat=0.0, lon=0.0,
                        category_names=["Museum"], num_ratings=50)

    discovered_factor, _ = scoring._prominence_factor(discovered)
    curated_factor, _ = scoring._prominence_factor(curated)

    assert discovered_factor < curated_factor
    # ...but still above a place nothing at all is known about, so being
    # discovered is an advantage over being unknown.
    unknown = Candidate(place_id=2, name="Nowhere", lat=0.0, lon=0.0,
                        category_names=["Museum"], num_ratings=0)
    assert discovered_factor > scoring._prominence_factor(unknown)[0]
